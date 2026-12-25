package claude

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

func openWithLog(t *testing.T, s conversation.Start) app {
	t.Helper()
	t.Setenv("STANDIN_LOG", t.TempDir())
	return open(t, conversationtest.Claude, s)
}

// another is a second conversation on the same host.
func (a app) another() app {
	a.T.Helper()
	return open(a.T, conversationtest.Claude, conversation.Start{ID: conversation.NewID()})
}

func (a app) says(text string) {
	a.T.Helper()
	turns := a.Now().Turns
	a.Say(text)
	a.Until("the reply", func() bool { return a.State.Turns == turns+1 })
}

// asked is how often it asked for the usage, once it has asked for the effort so
// often, which comes before that.
func (a app) asked(efforts int) int {
	a.T.Helper()
	a.Told("get_settings", efforts)
	time.Sleep(100 * time.Millisecond)
	return len(a.Told("get_usage", 0))
}

// askedAgain is how often a script that keeps this in a file was asked for the usage,
// once it was asked for the effort after a turn.
func (a app) askedAgain() int {
	a.T.Helper()
	path := filepath.Join(a.Folder, "asked")
	conversationtest.Eventually(a.T, "the effort", func() bool { return strings.Contains(conversationtest.Contents(a.T, path), "get_settings") })
	time.Sleep(100 * time.Millisecond)
	return strings.Count(conversationtest.Contents(a.T, path), "get_usage")
}

func windows(limits []conversation.Limit) (out []string) {
	for _, l := range limits {
		out = append(out, l.Window)
	}
	return out
}

func TestTheConversationsOfAHostAskForTheUsageOnce(t *testing.T) {
	one := openWithLog(t, conversation.Start{})
	one.Until("the usage", func() bool { return len(one.State.Limits) > 0 })
	want := one.Now().Limits
	if !slices.Equal(windows(want), []string{"five_hour", "week"}) || want[0].Used != 12 || want[1].Used != 61 || want[1].Resets <= time.Now().Unix() {
		t.Errorf("limits %+v", want)
	}
	two := one.another()
	two.Until("the same usage", func() bool { return slices.Equal(two.State.Limits, want) })
	one.says("hello")
	two.says("hello")
	if a, b := one.asked(2), two.asked(2); a != 1 || b != 0 {
		t.Errorf("asked %d and %d times", a, b)
	}

	path, _ := usageFile()
	old := time.Now().Add(-usageAge)
	if err := os.Chtimes(path, old, old); err != nil {
		t.Fatal(err)
	}
	two.says("hello")
	one.says("hello")
	if a, b := one.asked(3), two.asked(3); a != 1 || b != 1 {
		t.Errorf("asked %d and %d times after a while", a, b)
	}
}

func TestAnotherAccountHasItsOwnUsage(t *testing.T) {
	one := openWithLog(t, conversation.Start{})
	one.Until("the usage", func() bool { return len(one.State.Limits) > 0 })
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	if two := one.another(); two.asked(1) != 1 {
		t.Error("it took the usage of the first")
	}
}

func TestAnAnswerAboutTheUsageThatIsOfNoUse(t *testing.T) {
	const before = `[{"window":"week","used":50,"resets":2000}]`
	for answer, want := range map[string]string{
		`"subtype":"error","error":"Too many requests"`:        before,
		`"subtype":"success","response":{"rate_limits":null}`:  "null",
		`"subtype":"success","response":{"rate_limits":"new"}`: "null",
		`"subtype":"success","response":{}`:                    "null",
		`"subtype":"success"`:                                  "null",
		`"subtype":"success","response":{"rate_limits":{"five_hour":null,"seven_day":{"utilization":null}}}`:                         "null",
		`"subtype":"success","response":{"rate_limits":{"seven_day":{"utilization":7.6,"resets_at":"1970-01-01T00:01:00.5+00:00"}}}`: `[{"window":"week","used":8,"resets":60}]`,
	} {
		conversationtest.NewHome(t)
		path, _ := usageFile()
		var limits []conversation.Limit
		json.Unmarshal([]byte(before), &limits)
		writeUsage(path, limits)
		old := time.Now().Add(-time.Hour)
		os.Chtimes(path, old, old)
		a := open(t, conversationtest.Script(t, `answer() { sed 's/.*"request_id":"\([^"]*\)".*/{"type":"control_response","response":{"request_id":"\1",'"$1"'}}/'; }
read initialize; echo "$initialize" | answer '"subtype":"success","response":{}'
command read settings; command read usage; echo "$usage" >>asked; echo "$usage" | answer '`+answer+`'
echo '{"type":"system","subtype":"init","model":"large-1"}'
read hello; echo '{"type":"result","subtype":"success"}'
exec cat >>asked`), conversation.Start{ID: conversation.NewID()})
		a.Until("the next message", func() bool { return a.State.Model == "large-1" })
		a.Say("hello")
		a.UntilStatus("idle", "working", "done")
		if n := a.askedAgain(); n != 1 {
			t.Errorf("%s: asked %d times", answer, n)
		}
		if got, _ := json.Marshal(a.Now().Limits); string(got) != want {
			t.Errorf("%s: limits %s, want %s", answer, got, want)
		}
		kept, _ := os.ReadFile(path)
		if string(kept) != want || len(a.Refused) != 0 || len(a.Items) != 1 {
			t.Errorf("%s: kept %s, refused %q, shows %q", answer, kept, a.Refused, a.Shown())
		}
	}
}
