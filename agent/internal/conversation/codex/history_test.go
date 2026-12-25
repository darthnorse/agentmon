package codex

import (
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

func TestResumedConversationsLookAsTheyDidLive(t *testing.T) {
	for _, message := range []string{"hello", "steps", "helpers", "wakes", "limit", "signin", "long"} {
		t.Run(message, func(t *testing.T) {
			live := open(t, conversationtest.Codex, conversation.Start{Mode: "on-request/read-only", Model: "codex-small"})
			turns := uint64(1)
			if message == "wakes" {
				turns = 2
			}
			id := live.Say(message)
			live.Until("the end", func() bool { return live.State.Turns == turns })
			live.adapter.Close()

			resumed := open(t, conversationtest.Codex, conversation.Start{ID: live.Now().ID, Folder: live.Folder})
			if !reflect.DeepEqual(resumed.Items, live.Items) {
				t.Errorf("shows\n  %q\nwant\n  %q", resumed.Shown(), live.Shown())
			}
			folder, _ := filepath.EvalSymlinks(live.Folder)
			if now := resumed.Now(); now.Mode != "on-request/read-only" || now.Model != "codex-small" || now.Folder != folder || now.ID != live.Now().ID {
				t.Errorf("state %+v", now)
			}

			resumed.Tell(conversation.FromApp{T: "send", ID: id, Text: message})
			resumed.Say("hello")
			resumed.Until("the answer", func() bool { return resumed.State.Turns == 1 })
			if got := resumed.Shown(); len(got) != len(live.Items)+2 || got[len(got)-1] != "text You wrote: hello" {
				t.Errorf("shows %q", got)
			}
		})
	}
}

func TestAStopIsResumed(t *testing.T) {
	live := open(t, conversationtest.Codex, conversation.Start{})
	live.Say("long")
	live.Until("some text", func() bool { return len(live.Items) == 2 })
	live.Tell(conversation.FromApp{T: "stop"})
	live.UntilStatus("idle", "working", "idle")
	resumed := open(t, conversationtest.Codex, conversation.Start{ID: live.Now().ID, Folder: live.Folder})
	if last := resumed.Items[len(resumed.Items)-1]; !reflect.DeepEqual(last, live.Items[len(live.Items)-1]) || last.Text != "Stopped" {
		t.Errorf("shows %q", resumed.Shown())
	}
}

func TestAPlanModeIsResumed(t *testing.T) {
	live := standinWithLog(t, conversation.Start{Mode: "on-request/read-only"})
	live.Tell(conversation.FromApp{T: "mode", Value: "plan"})
	live.Say("hello")
	live.UntilStatus("idle", "working", "done")
	live.adapter.Close()

	resumed := open(t, conversationtest.Codex, conversation.Start{ID: live.Now().ID, Folder: live.Folder})
	if mode := resumed.Now().Mode; mode != "plan" {
		t.Errorf("mode %s", mode)
	}
	resumed.Say("plan")
	id, _ := resumed.Request()
	resumed.Answer(id, "yes")
	resumed.Until("the end", func() bool { return resumed.State.Status == "done" })
	if mode := resumed.Now().Mode; mode != "on-request/read-only" {
		t.Errorf("mode %s after the plan", mode)
	}
}

func TestAThreadThatIsNotKeptInPages(t *testing.T) {
	a := open(t, conversationtest.Script(t, `read a; echo '{"id":1,"result":{}}'; read b
read c; echo '{"id":2,"result":{"thread":{"id":"t9","historyMode":"legacy"},"model":"big","cwd":"/work","approvalPolicy":"never","sandbox":{"type":"readOnly"}}}'
read d; echo "$d" >log; echo '{"id":3,"result":{"thread":{"turns":[
 {"id":"u1","status":"completed","items":[{"type":"userMessage","id":"i1","clientId":"m1","content":[{"type":"text","text":"Hello"},{"type":"skill","name":"x"}]},{"type":"agentMessage","id":"i2","text":"Hi"}]},
 {"id":"u2","status":"interrupted","completedAt":1790297707,"items":[{"type":"userMessage","id":"i3","clientId":null,"content":[{"type":"text","text":"Typed in a terminal"}]},{"type":"commandExecution","id":"i4","command":"ls","status":"inProgress"}]},
 {"id":"u4","status":"interrupted","completedAt":null,"items":[]},
 {"id":"u3","status":"failed","error":{"message":"It broke"},"items":[]}]}}}' | tr -d '\n'; echo
exec cat >/dev/null`), conversation.Start{ID: "t9"})
	a.Check("user Hello", "text Hi", "user Typed in a terminal", "step run, failed: ls", "notice Stopped", "notice It broke (offers terminal)")
	var ids []string
	for _, item := range a.Items {
		ids = append(ids, item.ID)
	}
	if got := strings.Join(ids, " "); got != "m1 i2 i3 i4 turn/u2 turn/u3" {
		t.Errorf("ids %s", got)
	}
}

// In its history, Codex gives such a thread's replies other ids than they had.
func TestARestartKeepsTheRepliesOfAThreadThatIsNotKeptInPages(t *testing.T) {
	answer := func(turns ...string) string {
		return `{"id":3,"result":{"thread":{"turns":[` + strings.Join(turns, ",") + `]}}}`
	}
	for id, before := range map[string][]string{
		"": nil,
		"t1": {`{"id":"u0","status":"completed","items":[{"type":"userMessage","id":"item-1","content":[{"type":"text","text":"Hi"}]},` +
			`{"type":"agentMessage","id":"item-2","text":"Hi there"}]}`},
	} {
		after := append(before, `{"id":"u1","status":"completed","items":['"$user"',{"type":"agentMessage","id":"item-4","text":"Hello"}]}`)
		a := open(t, conversationtest.Script(t, `read a; echo '{"id":1,"result":{}}'; read b
read thread; echo '{"id":2,"result":{"thread":{"id":"t1","historyMode":"legacy"},"model":"big"}}'
[ -e history ] && read turns && cat history && exec cat >/dev/null
case "$thread" in *thread/resume*) read turns; echo '`+answer(before...)+`'; esac
read models; read skills; read limits; read message
id=$(echo "$message" | sed 's/.*"clientUserMessageId":"\([^"]*\)".*/\1/')
user='{"type":"userMessage","id":"item-3","clientId":"'$id'","content":[{"type":"text","text":"hello"}]}'
echo '`+answer(after...)+`' >history
echo '`+turnBegins+`'
echo '`+itemIs("completed", `'"$user"'`)+`'
echo '`+itemIs("completed", `{"type":"agentMessage","id":"msg_1","text":"Hello"}`)+`'
exec cat >/dev/null`), conversation.Start{ID: id})
		want := []string{"user hello", "text Hello"}
		if id != "" {
			want = append([]string{"user Hi", "text Hi there"}, want...)
		}
		a.Say("hello")
		a.Until("the reply", func() bool { return len(a.Items) == len(want) })
		a.adapter.run.process.Kill()
		a.Until("the end", func() bool { return a.State.Status == "ended" })
		a.Tell(conversation.FromApp{T: "restart"})
		a.Until("the restart", func() bool { return a.State.Status == "idle" })
		a.Check(append(want, "notice Codex ended: signal: killed (offers restart)")...)
	}
}
