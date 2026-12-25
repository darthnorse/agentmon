package codex

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

func TestMain(m *testing.M) { conversationtest.Main(m) }

type app struct {
	*conversationtest.App
	adapter *adapter
}

func open(t *testing.T, command string, s conversation.Start) app {
	t.Helper()
	c := conversation.New("codex", time.Now)
	adapter := New(c, command).(*adapter)
	return app{conversationtest.Open(t, c, adapter, s), adapter}
}

func standinWithLog(t *testing.T, s conversation.Start) app {
	t.Helper()
	t.Setenv("STANDIN_LOG", t.TempDir())
	return open(t, conversationtest.Codex, s)
}

// begins is a program up to where it waits for the user, with thread t1. Our
// requests are numbered, so the first turn/start has id 6.
var begins = `read initialize; echo '{"id":1,"result":{}}'; read initialized
read thread; echo '{"id":2,"result":{"thread":{"id":"t1"},"model":"big","cwd":"/work","approvalPolicy":"on-request","sandbox":{"type":"workspaceWrite"},"reasoningEffort":"high"}}'
read models; read skills; read limits
` + conversationtest.WhenConnected

const turnBegins = `{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}`

func turnEnds(status string) string {
	return `{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"` + status + `"}}}`
}

func itemIs(what, item string) string {
	return `{"method":"item/` + what + `","params":{"threadId":"t1","turnId":"u1","item":` + item + `}}`
}

func says(lines ...string) string { return "cat <<'E'\n" + strings.Join(lines, "\n") + "\nE\n" }

// asking starts a program that sends these lines in a turn, and then only
// listens.
func asking(t *testing.T, lines ...string) app {
	t.Helper()
	return open(t, conversationtest.Script(t, begins+says(append([]string{turnBegins}, lines...)...)+"exec cat >log"), conversation.Start{})
}

func (a app) checkTold(text string, want ...string) {
	a.T.Helper()
	if got := a.Told(text, len(want)); !slices.Equal(got, want) {
		a.T.Errorf("Codex got\n  %s\nwant\n  %s", strings.Join(got, "\n  "), strings.Join(want, "\n  "))
	}
}

func TestHowCodexIsStarted(t *testing.T) {
	t.Setenv("TMUX", "inherited")
	t.Setenv("KEPT", "inherited")
	script := conversationtest.Script(t, `echo "$@" >args; env | grep =inherited >env; ps -o pgid= -p $$ >group; echo $$ >pid
read a; echo "$a" >log; echo '{"id":1,"result":{}}'
read b; echo "$b" >>log
read c; echo "$c" >>log; echo '{"id":2,"result":{"thread":{"id":"t9"},"model":"big","cwd":"/elsewhere","approvalPolicy":"on-request","sandbox":{"type":"readOnly"}}}'
read d; echo "$d" >>log; echo '{"id":3,"result":{"thread":{"turns":[]}}}'
exec cat >/dev/null`)
	const begin = `{"id":1,"method":"initialize","params":{"capabilities":{"experimentalApi":true},"clientInfo":{"name":"agentmon","title":"AgentMon","version":"1"}}}` +
		"\n" + `{"method":"initialized"}` + "\n"
	for _, c := range []struct {
		start conversation.Start
		want  string
		state conversation.Start
	}{
		{conversation.Start{Folder: "FOLDER"},
			`{"id":2,"method":"thread/start","params":{"approvalsReviewer":"user","cwd":"FOLDER"}}`,
			conversation.Start{Folder: "FOLDER", Model: "big", Mode: "on-request/read-only"}},
		{conversation.Start{Folder: "FOLDER", Model: "small", Mode: "never/danger-full-access"},
			`{"id":2,"method":"thread/start","params":{"approvalPolicy":"never","approvalsReviewer":"user","cwd":"FOLDER","model":"small","sandbox":"danger-full-access"}}`,
			conversation.Start{Folder: "FOLDER", Model: "big", Mode: "on-request/read-only"}},
		{conversation.Start{Folder: "FOLDER", Model: "small", Effort: "high"},
			`{"id":2,"method":"thread/start","params":{"approvalsReviewer":"user","config":{"model_reasoning_effort":"high"},"cwd":"FOLDER","model":"small"}}`,
			conversation.Start{Folder: "FOLDER", Model: "big", Mode: "on-request/read-only"}},
		{conversation.Start{ID: "t9", Folder: "FOLDER", Model: "small", Effort: "high"},
			`{"id":2,"method":"thread/resume","params":{"approvalsReviewer":"user","config":{"model_reasoning_effort":"high"},"excludeTurns":true,"model":"small","threadId":"t9"}}` +
				"\n" + `{"id":3,"method":"thread/read","params":{"includeTurns":true,"threadId":"t9"}}`,
			conversation.Start{ID: "t9", Folder: "/elsewhere", Model: "big", Mode: "on-request/read-only"}},
		{conversation.Start{Folder: "FOLDER", Mode: "plan"},
			`{"id":2,"method":"thread/start","params":{"approvalsReviewer":"user","cwd":"FOLDER"}}`,
			conversation.Start{Folder: "FOLDER", Model: "big", Mode: "plan"}},
		{conversation.Start{ID: "t9", Folder: "FOLDER"},
			`{"id":2,"method":"thread/resume","params":{"approvalsReviewer":"user","excludeTurns":true,"threadId":"t9"}}` +
				"\n" + `{"id":3,"method":"thread/read","params":{"includeTurns":true,"threadId":"t9"}}`,
			conversation.Start{ID: "t9", Folder: "/elsewhere", Model: "big", Mode: "on-request/read-only"}},
		{conversation.Start{ID: "t9", Folder: "FOLDER", Mode: "granular/external-sandbox"},
			`{"id":2,"method":"thread/resume","params":{"approvalsReviewer":"user","excludeTurns":true,"threadId":"t9"}}` +
				"\n" + `{"id":3,"method":"thread/read","params":{"includeTurns":true,"threadId":"t9"}}`,
			conversation.Start{ID: "t9", Folder: "/elsewhere", Model: "big", Mode: "on-request/read-only"}},
	} {
		folder := t.TempDir()
		c.start.Folder, c.want = folder, strings.ReplaceAll(c.want, "FOLDER", folder)
		if c.state.Folder == "FOLDER" {
			c.state.Folder = folder
		}
		a := open(t, script, c.start)
		in := func(file string) string {
			return strings.TrimSpace(conversationtest.Contents(t, filepath.Join(folder, file)))
		}
		a.Told(`"id":`, strings.Count(c.want, `"id":`)+1)
		if got := in("log"); !strings.HasPrefix(got, begin+c.want) {
			t.Errorf("Codex got\n%s\nwant\n%s", got, begin+c.want)
		}
		if s := a.Now(); s.Status != "idle" || (s.Start) != c.state {
			t.Errorf("state %+v, want %+v", s, c.state)
		}
		if got := in("args"); got != "app-server" {
			t.Errorf("arguments %s", got)
		}
		if got := in("env"); got != "KEPT=inherited" {
			t.Errorf("environment has %q", got)
		}
		if group, pid := in("group"), in("pid"); group != pid {
			t.Errorf("process %s is in group %s", pid, group)
		}
	}
}

func TestAStartThatFails(t *testing.T) {
	for script, want := range map[string]string{
		`read a; echo '{"id":1,"result":{}}'; read b; read c; echo '{"id":2,"error":{"code":-32600,"message":"no rollout found"}}'; exec cat >/dev/null`: "no rollout found",
		`read a; echo Warning >&2; echo "Bad settings" >&2; exit 1`:                                                                                      "Bad settings",
		`exit 3`: "exit status 3",
		// Codex no longer reads when it gets the next message, and ends later.
		`read a; exec <&-; echo '{"id":1,"result":{}}'; sleep 0.1; echo "Bad settings" >&2; exit 1`: "Bad settings",
		`read a; echo '{"id":1,"error":{"code":-32600,"message":"too old"}}'; exit 1`:               "too old",
	} {
		c := conversation.New("codex", time.Now)
		a := New(c, conversationtest.Script(t, script))
		start := conversation.Start{ID: "t9", Folder: t.TempDir(), Model: "big", Mode: "plan"}
		if err := a.Start(t.Context(), start); err == nil || err.Error() != want {
			t.Errorf("error %v, want %s", err, want)
		}
		if s := c.State(); (conversation.Start{ID: s.ID, Folder: s.Folder, Model: s.Model, Mode: s.Mode}) != start {
			t.Errorf("state %+v", s)
		}
		a.Close()
	}
}

func TestStartAgainAfterAStartThatFailed(t *testing.T) {
	conversationtest.NewHome(t)
	c := conversation.New("codex", time.Now)
	a := New(c, filepath.Join(t.TempDir(), "codex")).(*adapter)
	defer a.Close()
	folder := t.TempDir()
	if err := a.Start(t.Context(), conversation.Start{Folder: folder, Mode: "on-request/read-only"}); err == nil {
		t.Error("it started")
	}
	a.command = conversationtest.Codex
	now := c.State()
	if err := a.Start(t.Context(), conversation.Start{ID: now.ID, Folder: now.Folder, Model: now.Model, Mode: now.Mode}); err != nil {
		t.Fatal(err)
	}
	if err := a.Send("m1", "hello"); err != nil {
		t.Fatal(err)
	}
	conversationtest.Eventually(t, "the answer", func() bool { return c.State().Status == "done" })
	if s := c.State(); s.ID == "" || s.Folder != folder || s.Mode != "on-request/read-only" {
		t.Errorf("state %+v", s)
	}
}

func TestAMessageWhileCodexWorksSteersTheTurn(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	first := a.Say("long")
	a.Until("some text", func() bool { return len(a.Items) == 2 })
	second := a.Say("second")
	var m struct {
		Params struct {
			ThreadID, ExpectedTurnID, ClientUserMessageID string
			Input                                         json.RawMessage
		}
	}
	json.Unmarshal([]byte(a.Told("turn/steer", 1)[0]), &m)
	if p := m.Params; p.ThreadID != a.Now().ID || p.ExpectedTurnID == "" || p.ClientUserMessageID != second || string(p.Input) != `[{"text":"second","text_elements":[],"type":"text"}]` {
		t.Errorf("steered with %+v", p)
	}
	if got := a.Told("turn/start", 1); len(got) != 1 || !strings.Contains(got[0], first) {
		t.Errorf("started %q", got)
	}
}

// steering has a turn, and answers turn/steer with this.
func steering(t *testing.T, answer string, after string) app {
	t.Helper()
	return open(t, conversationtest.Script(t, begins+says(turnBegins)+`read message; echo "$message" >log
echo '{"id":6,`+answer+`}'
`+after+`exec cat >>log`), conversation.Start{})
}

func TestAMessageForATurnThatHasJustEnded(t *testing.T) {
	for _, why := range []string{"no active turn to steer", "expected active turn id `u1` but found `u2`"} {
		a := steering(t, `"error":{"code":-32600,"message":"`+why+`"}`,
			`read message; echo "$message" >>log; echo '{"id":7,"result":{"turn":{"id":"u2"}}}'`+"\n")
		a.UntilStatus("idle", "working")
		id := a.Say("hello")
		message := `"clientUserMessageId":"` + id + `","input":[{"text":"hello","text_elements":[],"type":"text"}],"threadId":"t1"}}`
		a.checkTold("clientUserMessageId",
			`{"id":6,"method":"turn/steer","params":{"clientUserMessageId":"`+id+`","expectedTurnId":"u1","input":[{"text":"hello","text_elements":[],"type":"text"}],"threadId":"t1"}}`,
			`{"id":7,"method":"turn/start","params":{`+message)
		a.Check("user (unread) hello")
	}
}

func TestAMessageThatCodexRefuses(t *testing.T) {
	a := steering(t, `"error":{"code":-32600,"message":"cannot steer a review turn"}`, "")
	a.UntilStatus("idle", "working")
	a.Say("hello")
	a.UntilRefused("cannot steer a review turn")
	a.Check()
	a.adapter.patience = 100 * time.Millisecond
	a.Say("again")
	a.Told("turn/steer", 2)
	a.checkTold("turn/start")
}

func TestAMessageThatTheEndOfTheTurnCutOff(t *testing.T) {
	a := steering(t, `"result":{"turnId":"u1"}`, says(turnEnds("interrupted")))
	a.UntilStatus("idle", "working")
	id := a.Say("hello")
	if got := a.Told("turn/start", 1); len(got) != 1 || !strings.Contains(got[0], id) {
		t.Errorf("Codex got %q", got)
	}
	a.Check("user (unread) hello", "notice Stopped")

	a = open(t, conversationtest.Script(t, begins+`read message
echo '{"id":6,"result":{"turn":{"id":"u1"}}}'
`+says(turnBegins, turnEnds("interrupted"))+"exec cat >log"), conversation.Start{})
	a.Say("hello")
	a.UntilStatus("idle", "working", "idle")
	a.Check("user hello", "notice Stopped")
	a.adapter.patience = 100 * time.Millisecond
	a.Say("again")
	if got := a.Told("clientUserMessageId", 1); len(got) != 1 || !strings.Contains(got[0], `"again"`) {
		t.Errorf("Codex got %q", got)
	}
}

func TestAStoppedMessageCanBeRefusedLater(t *testing.T) {
	a := steering(t, `"result":{"turnId":"u1"}`, says(turnEnds("interrupted"))+
		`read message; echo '{"id":7,"error":{"code":-32600,"message":"The limit is reached"}}'`+"\n")
	a.UntilStatus("idle", "working")
	a.Say("hello")
	a.Until("the notice", func() bool {
		return len(a.Items) == 2 && a.Items[1].Text == "The limit is reached\n\nThis was not sent:\n\nhello"
	})
}

func serving(id, process string) string {
	return `{"type":"commandExecution","id":"` + id + `","command":"serve ` + id + `","processId":` + process + `,"status":"inProgress"}`
}

func TestStopEndsTheCommandsOfThisTurnOnly(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+says(
		turnBegins, itemIs("started", serving("c1", `"101"`)), itemIs("started", serving("c0", "null")), turnEnds("completed"),
		strings.ReplaceAll(turnBegins, "u1", "u2"),
		strings.ReplaceAll(itemIs("started", serving("c2", `"102"`)), "u1", "u2"),
		strings.ReplaceAll(itemIs("started", serving("c3", `"103"`)), "u1", "u2"),
		strings.ReplaceAll(itemIs("completed", strings.Replace(serving("c3", `"103"`), "inProgress", "completed", 1)), "u1", "u2"),
		strings.ReplaceAll(itemIs("started", serving("c4", "null")), "u1", "u2"),
	)+`read stop; echo "$stop" >log
read list; echo '{"id":7,"result":{"data":[{"itemId":"c0","processId":"100"},{"itemId":"c1","processId":"101"},{"itemId":"c4","processId":"104"}],"nextCursor":null}}'
`+says(
		strings.ReplaceAll(itemIs("started", serving("c5", `"105"`)), "u1", "u2"),
		strings.ReplaceAll(turnEnds("interrupted"), "u1", "u2"),
		strings.ReplaceAll(itemIs("completed", strings.Replace(serving("c2", `"102"`), "inProgress", "failed", 1)), "u1", "u2"),
		strings.ReplaceAll(itemIs("completed", strings.Replace(serving("c4", `"104"`), "inProgress", "failed", 1)), "u1", "u2"),
	)+"exec cat >>log"), conversation.Start{})
	a.Until("the commands", func() bool { return len(a.Items) == 5 })
	a.Tell(conversation.FromApp{T: "stop"})
	a.Until("the end", func() bool { return a.State.Status == "idle" && a.Items[4].Step.State == "failed" })
	got := a.Told(`"id":`, 4)
	slices.SortFunc(got[1:], func(a, b string) int { return strings.Compare(a[7:], b[7:]) })
	want := []string{`"method":"turn/interrupt","params":{"threadId":"t1","turnId":"u2"}}`,
		`"method":"thread/backgroundTerminals/terminate","params":{"processId":"102","threadId":"t1"}}`,
		`"method":"thread/backgroundTerminals/terminate","params":{"processId":"104","threadId":"t1"}}`,
		`"method":"thread/backgroundTerminals/terminate","params":{"processId":"105","threadId":"t1"}}`}
	if !slices.EqualFunc(got, want, strings.HasSuffix) {
		t.Errorf("Codex got\n  %s", strings.Join(got, "\n  "))
	}
	a.Check("step run, running: serve c1", "step run, running: serve c0", "step run, failed: serve c2", "step run, done: serve c3", "step run, failed: serve c4",
		"step run, running: serve c5", "notice Stopped")
	if tasks := a.Now().Tasks; len(tasks) != 2 || tasks[0].Title != "serve c1" || tasks[1].Title != "serve c0" || tasks[1].State != "running" {
		t.Errorf("tasks %+v", tasks)
	}
}

func (a app) runningCommand() (pid int) {
	a.T.Helper()
	conversationtest.Eventually(a.T, "the command", func() bool {
		out, _ := exec.Command("pgrep", "-P", strconv.Itoa(a.adapter.run.process.Pid)).Output()
		pid, _ = strconv.Atoi(strings.TrimSpace(string(out)))
		return pid != 0
	})
	return pid
}

func untilGone(t *testing.T, pid int) {
	t.Helper()
	conversationtest.Eventually(t, "the command to go", func() bool { return syscall.Kill(pid, 0) == syscall.ESRCH })
}

func TestStopAndCloseEndARunningCommand(t *testing.T) {
	a := open(t, conversationtest.Codex, conversation.Start{})
	a.Say("runs")
	pid := a.runningCommand()
	a.Tell(conversation.FromApp{T: "stop"})
	untilGone(t, pid)
	a.UntilStatus("idle", "working", "idle")
	a.Until("the step to end", func() bool { return a.Items[1].Step.State == "failed" })

	a.Say("runs")
	pid = a.runningCommand()
	start := time.Now()
	a.adapter.Close()
	a.adapter.Close()
	if took := time.Since(start); took > 3*time.Second {
		t.Errorf("it took %v", took)
	}
	untilGone(t, pid)
	if s := a.adapter.c.State(); s.Status != "working" || s.EndedBecause != "" {
		t.Errorf("state %+v", s)
	}
	a.Until("the second step to end", func() bool { return a.Items[len(a.Items)-1].Step.State == "failed" })
}

func TestARestartGetsEveryMessageToCodexOnce(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Say("long")
	a.Until("some text", func() bool { return len(a.Items) == 2 })
	a.Say("second")
	a.Told("turn/steer", 1)
	a.adapter.run.process.Kill()
	a.UntilStatus("idle", "working", "ended")
	a.Tell(conversation.FromApp{T: "restart"})
	a.UntilStatus("idle", "working", "ended", "idle", "working", "done")
	got := a.Told("turn/start", 2)
	if len(got) != 2 || !strings.Contains(got[0], `"long"`) || !strings.Contains(got[1], `"second"`) {
		t.Errorf("Codex got %q", got)
	}
	// The history has the first message only, so what it lacks follows that one.
	if shown := a.Shown(); shown[0] != "user long" || !slices.Contains(shown, "user second") || shown[len(shown)-1] != "text You wrote: second" {
		t.Errorf("shows %q", shown)
	}
}

func TestATurnThatStartsByItself(t *testing.T) {
	a := open(t, conversationtest.Codex, conversation.Start{})
	a.Say("wakes")
	a.UntilStatus("idle", "working", "done", "working", "done")
	a.CheckTurns(2)
	a.Check("user wakes", "step run, done: sleep 1 && echo built", "text The build is running.", "text The build has finished.")
}

func TestHelpersAreOneStep(t *testing.T) {
	a := open(t, conversationtest.Codex, conversation.Start{})
	a.Say("helpers")
	a.Until("the helpers", func() bool { return len(a.Items) == 3 })
	a.Check("user helpers", "step helper, running: 2 helpers", "text Two helpers are reading the code.")
	a.UntilStatus("idle", "working", "done")
	a.Check("user helpers", "step helper, done: 2 helpers", "text Two helpers are reading the code.",
		"text The server keeps the sessions, and the app shows them.")
}

func TestWarnings(t *testing.T) {
	a := asking(t,
		`{"method":"warning","params":{"threadId":null,"message":"The settings are old"}}`,
		`{"method":"warning","params":{"threadId":"t1","message":"The context is nearly full"}}`,
		`{"method":"warning","params":{"threadId":"t2","message":"A helper's own"}}`,
		`{"method":"guardianWarning","params":{"threadId":"t1","message":"That was risky"}}`,
		itemIs("completed", `{"type":"commandExecution","id":"c1","command":"rm -rf *","status":"declined","aggregatedOutput":"Blocked by policy"}`),
		turnEnds("completed"))
	a.UntilStatus("idle", "working", "done")
	a.Check("notice The settings are old", "notice The context is nearly full", "notice That was risky", "step run, failed: rm -rf *")
	if got := a.Items[3].Step.Output; got != "Blocked by policy" {
		t.Errorf("output %q", got)
	}
}

func TestAWarningBeforeTheThreadIsShownOnce(t *testing.T) {
	early := strings.Replace(begins, "read thread;", `read thread; echo '{"method":"warning","params":{"threadId":null,"message":"The settings are old"}}';`, 1)
	a := open(t, conversationtest.Script(t, early+says(turnBegins)+"exec cat >log"), conversation.Start{})
	a.UntilStatus("idle", "working")
	a.Check("notice The settings are old")
}

func TestNothingAboutTheAccountIsPassedOn(t *testing.T) {
	a := open(t, conversationtest.Codex, conversation.Start{})
	a.Say("limit")
	a.UntilStatus("idle", "working", "done")
	a.Lock()
	defer a.Unlock()
	for _, private := range []string{"standin-plan", "chatgpt", "codexHome", os.Getenv("HOME") + "/.codex"} {
		if strings.Contains(a.Received.String(), private) {
			t.Errorf("%s was passed on: %s", private, a.Received.String())
		}
	}
}

func TestAProgramThatDoesNotReadIsEnded(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+"exec sleep 60"), conversation.Start{})
	a.adapter.patience = 50 * time.Millisecond
	a.Say(strings.Repeat("long ", 50_000))
	a.UntilStatus("idle", "ended")
	a.UntilRefused("Codex did not take the message.")
	if got := a.Shown(); len(got) != 1 || !strings.HasPrefix(got[0], "notice Codex ended") {
		t.Errorf("shows %.200q", got)
	}
}

// answersLate is a program that answers the first message once there is a file
// named go. Unless that answer is an error, it then begins a turn with it.
func answersLate(t *testing.T, before, answer string) app {
	t.Helper()
	took := ""
	if !strings.HasPrefix(answer, `"error"`) {
		took = `id=$(echo "$message" | sed 's/.*"clientUserMessageId":"\([^"]*\)".*/\1/')
` + strings.ReplaceAll("echo '"+turnBegins, "u1", "u2") + `'
echo '{"method":"item/started","params":{"threadId":"t1","turnId":"u2","item":{"type":"userMessage","clientId":"'$id'","content":[{"type":"text","text":"hello"}]}}}'
`
	}
	a := open(t, conversationtest.Script(t, begins+before+`read message; echo "$message" >log
`+conversationtest.WaitFor("go")+`echo '{"id":6,`+answer+`}'
`+took+`exec cat >>log`), conversation.Start{Mode: "plan"})
	a.adapter.patience = 50 * time.Millisecond
	return a
}

func (a app) letGo() { a.create("go") }

func (a app) create(file string) {
	a.T.Helper()
	if err := os.WriteFile(filepath.Join(a.Folder, file), nil, 0o600); err != nil {
		a.T.Fatal(err)
	}
}

// afterThat waits until the adapter has done everything that it was told.
func (a app) afterThat() {
	a.T.Helper()
	a.Tell(conversation.FromApp{T: "model", Value: "last"})
	a.Until("the model", func() bool { return a.State.Model == "last" })
}

func TestAMessageThatCodexAnswersLate(t *testing.T) {
	a := answersLate(t, "", `"result":{"turn":{"id":"u2"}}`)
	id := a.Say("hello")
	a.afterThat()
	a.Check("user (unread) hello")
	a.Tell(conversation.FromApp{T: "send", ID: id, Text: "hello"})
	a.letGo()
	a.Until("the message to be read", func() bool { return !a.Items[0].Unread })
	a.Check("user hello")
	if got := a.Told("clientUserMessageId", 1); len(got) != 1 || len(a.Refused) != 0 {
		t.Errorf("Codex got %q, refused %q", got, a.Refused)
	}
}

func TestAMessageThatCodexRefusesLate(t *testing.T) {
	a := answersLate(t, "", `"error":{"code":-32600,"message":"not now"}`)
	a.Say("hello")
	a.afterThat()
	a.Check("user (unread) hello")
	a.letGo()
	a.Until("the notice", func() bool { return len(a.Items) == 1 && a.Items[0].Kind == "notice" })
	a.Check("notice not now\n\nThis was not sent:\n\nhello")
}

func TestAMessageThatCodexTookBeforeItEnded(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+`read message; echo "$message" >>log; exit 3`), conversation.Start{})
	id := a.Say("hello")
	a.UntilStatus("idle", "ended")
	a.Check("user (unread) hello", "notice Codex ended: exit status 3 (offers restart)")
	a.Tell(conversation.FromApp{T: "restart"})
	if got := a.Told(id, 2); len(got) != 2 || len(a.Refused) != 0 {
		t.Errorf("Codex got %q, refused %q", got, a.Refused)
	}
}

func TestASkill(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Until("the skills", func() bool { return len(a.State.Commands) > 1 })
	for i, message := range []string{"/review the last commit", "/review\nthe last commit", "/review"} {
		a.Say(message)
		a.Until("the answer", func() bool { return a.State.Turns == uint64(i+1) })
		if got := a.Shown(); got[2*i] != "user "+message || got[2*i+1] != "text You wrote: "+message {
			t.Errorf("shows %q", got)
		}
		text, _ := json.Marshal(message)
		want := `"input":[{"text":` + string(text) + `,"text_elements":[],"type":"text"},{"name":"review","path":"/skills/review/SKILL.md","type":"skill"}]`
		if got := a.Told("turn/start", i+1)[i]; !strings.Contains(got, want) {
			t.Errorf("Codex got %s", got)
		}
	}
}

func TestSkillsAreThoseOfTheThreadsFolder(t *testing.T) {
	a := open(t, conversationtest.Script(t, `read a; echo '{"id":1,"result":{}}'; read b
read c; echo '{"id":2,"result":{"thread":{"id":"t9"},"model":"big","cwd":"/elsewhere"}}'
read d; echo '{"id":3,"result":{"thread":{"turns":[]}}}'
exec cat >log`), conversation.Start{ID: "t9"})
	a.checkTold("skills/list", `{"id":5,"method":"skills/list","params":{"cwds":["/elsewhere"]}}`)
}

func TestWhatCanBeChosen(t *testing.T) {
	a := open(t, conversationtest.Codex, conversation.Start{})
	a.Until("both lists", func() bool { return len(a.State.Models) > 0 && len(a.State.Commands) > 0 })
	now := a.Now()
	if want := []conversation.Model{{ID: "codex-big", Name: "Big", Detail: "For hard work", Efforts: []string{"low", "medium", "high"}}, {ID: "codex-small", Name: "Small", Detail: "For quick answers", Efforts: []string{"low", "medium"}}}; !reflect.DeepEqual(now.Models, want) {
		t.Errorf("models %+v", now.Models)
	}
	if want := []conversation.Command{{Name: "clear", Detail: "Start over with an empty context"}, {Name: "review", Detail: "Review the changes"}, {Name: "deploy", Detail: "Deploy it"}}; !slices.Equal(now.Commands, want) {
		t.Errorf("commands %+v", now.Commands)
	}
	if want := []conversation.Mode{
		{ID: "on-request/workspace-write", Name: "Works in this folder"},
		{ID: "never/danger-full-access", Name: "Skips all checks", Unsafe: true},
		{ID: "plan", Name: "Plans only"},
	}; !slices.Equal(now.Modes, want) || now.Mode != "on-request/workspace-write" || now.Model != "codex-standin" {
		t.Errorf("mode %s of %+v, model %s", now.Mode, now.Modes, now.Model)
	}
}

// overrides are the settings that each turn was started with.
func (a app) overrides(turns int) (out []string) {
	a.T.Helper()
	for _, line := range a.Told("turn/start", turns) {
		var m struct{ Params map[string]json.RawMessage }
		json.Unmarshal([]byte(line), &m)
		for _, name := range []string{"threadId", "clientUserMessageId", "input"} {
			delete(m.Params, name)
		}
		text, _ := json.Marshal(m.Params)
		out = append(out, string(text))
	}
	return out
}

func TestAChangeAppliesFromTheNextTurn(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	turns := uint64(0)
	hello := func() {
		a.Say("hello")
		turns++
		a.Until("the answer", func() bool { return a.State.Turns == turns })
	}
	change := func(kind, value string) {
		a.Tell(conversation.FromApp{T: kind, Value: value})
		a.Until("the change", func() bool { return a.State.Mode == value || a.State.Model == value })
	}
	hello()
	change("model", "codex-small")
	change("mode", "never/danger-full-access")
	change("mode", "on-request/workspace-write")
	hello()
	hello()
	change("mode", "plan")
	hello()
	change("model", "codex-big")
	hello()
	change("mode", "never/danger-full-access")
	change("mode", "on-request/workspace-write")
	hello()
	hello()
	plan := func(mode, model, effort string) string {
		return fmt.Sprintf(`"collaborationMode":{"mode":%q,"settings":{"developer_instructions":null,"model":%q,"reasoning_effort":%s}}`, mode, model, effort)
	}
	want := []string{
		`{}`,
		`{"approvalPolicy":"on-request","model":"codex-small","sandboxPolicy":{"networkAccess":false,"type":"workspaceWrite"}}`,
		`{}`,
		`{` + plan("plan", "codex-small", `"medium"`) + `}`,
		`{` + plan("plan", "codex-big", `null`) + `,"model":"codex-big"}`,
		// The sandbox is as the host set it up, not as the mode's id says.
		`{"approvalPolicy":"on-request",` + plan("default", "codex-big", `null`) + `,"sandboxPolicy":{"networkAccess":false,"type":"workspaceWrite"}}`,
		`{}`,
	}
	if got := a.overrides(len(want)); !slices.Equal(got, want) {
		t.Errorf("turns started with\n  %s\nwant\n  %s", strings.Join(got, "\n  "), strings.Join(want, "\n  "))
	}
	if now := a.Now(); now.Mode != "on-request/workspace-write" || now.Model != "codex-big" {
		t.Errorf("state %+v", now)
	}
	a.Tell(conversation.FromApp{T: "mode", Value: "untrusted/read-only"})
	a.UntilRefused(conversation.ErrNoChoice.Error())
}

func TestAChosenEffortAppliesFromTheNextTurn(t *testing.T) {
	a := standinWithLog(t, conversation.Start{Model: "codex-big"})
	a.Until("the models", func() bool { return len(a.State.Models) > 0 })
	if effort := a.Now().Effort; effort != "medium" {
		t.Errorf("effort %q at the start", effort)
	}
	turns := uint64(0)
	hello := func(effort string) {
		t.Helper()
		a.Say("hello")
		turns++
		a.Until("the answer", func() bool { return a.State.Turns == turns })
		if now := a.Now().Effort; now != effort {
			t.Errorf("effort %q after turn %d, want %q", now, turns, effort)
		}
	}
	change := func(kind, value string) {
		a.Tell(conversation.FromApp{T: kind, Value: value})
		a.Until("the change", func() bool { return a.State.Mode == value || a.State.Model == value || a.State.Effort == value })
	}
	change("effort", "high")
	hello("high")
	hello("high")
	change("mode", "plan")
	hello("high")
	change("effort", "low")
	hello("low")
	change("model", "codex-small")
	change("effort", "medium")
	hello("medium")
	change("mode", "on-request/workspace-write")
	change("effort", "low")
	hello("low")
	plan := func(mode, model, effort string) string {
		return fmt.Sprintf(`"collaborationMode":{"mode":%q,"settings":{"developer_instructions":null,"model":%q,"reasoning_effort":%q}}`, mode, model, effort)
	}
	want := []string{
		`{"effort":"high"}`,
		`{}`,
		`{` + plan("plan", "codex-big", "high") + `}`,
		`{` + plan("plan", "codex-big", "low") + `,"effort":"low"}`,
		`{` + plan("plan", "codex-small", "medium") + `,"effort":"medium","model":"codex-small"}`,
		`{"approvalPolicy":"on-request",` + plan("default", "codex-small", "low") + `,"effort":"low","sandboxPolicy":{"networkAccess":false,"type":"workspaceWrite"}}`,
	}
	if got := a.overrides(len(want)); !slices.Equal(got, want) {
		t.Errorf("turns started with\n  %s\nwant\n  %s", strings.Join(got, "\n  "), strings.Join(want, "\n  "))
	}
	for _, value := range []string{"high", "ultra", ""} { // codex-small has none of these
		a.Tell(conversation.FromApp{T: "effort", Value: value})
	}
	a.UntilRefused(conversation.ErrNoChoice.Error(), conversation.ErrNoChoice.Error(), conversation.ErrNoChoice.Error())
	a.Tell(conversation.FromApp{T: "restart"})
	a.Until("the restart", func() bool { return a.State.Status == "idle" && len(a.State.Models) > 0 })
	if got := a.Told("thread/resume", 1)[0]; !strings.Contains(got, `"config":{"model_reasoning_effort":"low"}`) || a.Now().Effort != "low" {
		t.Errorf("effort %q, resumed with %s", a.Now().Effort, got)
	}
}

func TestAnEffortThatTheNewModelLacksIsDropped(t *testing.T) {
	a := standinWithLog(t, conversation.Start{Model: "codex-big"})
	a.Until("the models", func() bool { return len(a.State.Models) > 0 })
	choose := func(effort, model, left string) {
		t.Helper()
		a.Tell(conversation.FromApp{T: "effort", Value: effort})
		a.Tell(conversation.FromApp{T: "model", Value: model})
		a.Until("the model", func() bool { return a.State.Model == model })
		if got := a.Now().Effort; got != left {
			t.Errorf("effort %q with %s, want %q", got, model, left)
		}
		a.Said("hello")
	}
	choose("high", "codex-small", "")
	choose("low", "codex-big", "low")
	want := []string{`{"model":"codex-small"}`, `{"effort":"low","model":"codex-big"}`}
	if got := a.overrides(2); !slices.Equal(got, want) {
		t.Errorf("turns started with %q, want %q", got, want)
	}
}

func TestTheHostsOwnModeCanBeChosenAgain(t *testing.T) {
	own := strings.Replace(begins, `"approvalPolicy":"on-request","sandbox":{"type":"workspaceWrite"}`, `"approvalPolicy":"untrusted","sandbox":{"type":"readOnly","networkAccess":true}`, 1)
	a := open(t, conversationtest.Script(t, own+"exec cat >log"), conversation.Start{})
	for _, mode := range []string{SkipsChecks, "untrusted/read-only"} {
		a.Tell(conversation.FromApp{T: "mode", Value: mode})
		a.Until(mode, func() bool { return a.State.Mode == mode })
	}
	a.adapter.patience = 100 * time.Millisecond
	a.Say("hello")
	if got, want := a.overrides(1)[0], `{"approvalPolicy":"untrusted","sandboxPolicy":{"type":"readOnly","networkAccess":true}}`; got != want {
		t.Errorf("started with %s, want %s", got, want)
	}
}

func TestPlanningKeepsThePermissionsChosenLast(t *testing.T) {
	const chosen = "on-request/workspace-write"
	for _, earlier := range []bool{false, true} {
		for _, restart := range []bool{false, true} {
			a := standinWithLog(t, conversation.Start{Mode: SkipsChecks})
			turns := 0
			if earlier {
				a.Say("hello")
				a.UntilStatus("idle", "working", "done")
				turns = 1
			}
			a.Tell(conversation.FromApp{T: "mode", Value: chosen})
			a.Tell(conversation.FromApp{T: "mode", Value: "plan"})
			a.Until("the change", func() bool { return a.State.Mode == "plan" })
			if restart {
				a.adapter.run.process.Kill()
				a.Until("the end", func() bool { return a.State.Status == "ended" })
				a.Tell(conversation.FromApp{T: "restart"})
				a.Until("the restart", func() bool { return a.State.Status == "idle" })
			}
			a.Say("plan")
			id, _ := a.Request()
			a.Answer(id, "yes")
			a.UntilOutcome(id, "yes")
			a.Until("the end", func() bool { return a.State.Status == "done" })
			for i, mode := range []string{"plan", "default"} {
				got := a.overrides(turns + 2)[turns+i]
				if !strings.Contains(got, `"approvalPolicy":"on-request"`) || !strings.Contains(got, `"type":"workspaceWrite"`) || !strings.Contains(got, `"mode":"`+mode+`"`) {
					t.Errorf("earlier turn %v, restart %v: %s turn started with %s", earlier, restart, mode, got)
				}
			}
			if mode := a.Now().Mode; mode != chosen {
				t.Errorf("earlier turn %v, restart %v: mode %s after the plan", earlier, restart, mode)
			}
		}
	}
}

func TestPlanningDoesNotSkipTheChecks(t *testing.T) {
	const careful, careless = `"approvalPolicy":"on-request"`, `"approvalPolicy":"never"`
	for _, earlier := range []bool{false, true} {
		for _, restart := range []bool{false, true} {
			t.Run(fmt.Sprintf("earlier turn %v, restart %v", earlier, restart), func(t *testing.T) {
				a := standinWithLog(t, conversation.Start{Mode: SkipsChecks})
				turns := 0
				if earlier {
					a.Said("hello")
					turns++
				}
				a.Tell(conversation.FromApp{T: "mode", Value: "plan"})
				a.Said("hello")
				if restart {
					a.Tell(conversation.FromApp{T: "restart"})
					a.Until("the restart", func() bool { return a.State.Status == "idle" })
				}
				a.Say("plan")
				id, _ := a.Request()
				if now := a.Now(); now.Mode != "plan" || len(now.Modes) != 3 {
					t.Errorf("mode %s of %+v", now.Mode, now.Modes)
				}
				a.Answer(id, "yes")
				a.UntilOutcome(id, "yes")
				a.Until("the end", func() bool { return a.State.Status == "done" })
				for i, want := range [][]string{{careful, `"type":"workspaceWrite"`}, {careful, `"type":"workspaceWrite"`}, {careless, `"type":"dangerFullAccess"`}} {
					if got := a.overrides(turns + 3)[turns+i]; !strings.Contains(got, want[0]) || !strings.Contains(got, want[1]) {
						t.Errorf("turn %d started with %s", i, got)
					}
				}
				if mode := a.Now().Mode; mode != SkipsChecks {
					t.Errorf("mode %s after the plan", mode)
				}
			})
		}
	}
}

func TestPlanningGoesOnSafelyInAThreadThatSkippedTheChecks(t *testing.T) {
	live := standinWithLog(t, conversation.Start{Mode: SkipsChecks})
	live.Said("hello")
	live.adapter.Close()

	resumed := open(t, conversationtest.Codex, conversation.Start{ID: live.Now().ID, Folder: live.Folder, Mode: plansOnly})
	resumed.Said("hello")
	if got := resumed.overrides(2)[1]; !strings.Contains(got, `"approvalPolicy":"on-request"`) || !strings.Contains(got, `"type":"workspaceWrite"`) || resumed.Now().Mode != plansOnly {
		t.Errorf("in %s the turn started with %s", resumed.Now().Mode, got)
	}
}

func TestWhatIsChosenInATurnAppliesLater(t *testing.T) {
	for kind, value := range map[string]string{"mode": SkipsChecks, "model": "codex-small", "effort": "high", "mode ": "plan"} {
		t.Run(kind+" "+value, func(t *testing.T) {
			a := standinWithLog(t, conversation.Start{Model: "codex-big"})
			a.Until("the models", func() bool { return len(a.State.Models) > 0 })
			a.Say("runs")
			a.UntilStatus("idle", "working")
			if a.Now().AppliesLater {
				t.Error("something applies later already")
			}
			a.Tell(conversation.FromApp{T: strings.TrimSpace(kind), Value: value})
			a.Until("the choice", func() bool {
				chosen := a.State.Mode == value || a.State.Model == value || a.State.Effort == value
				if chosen && !a.State.AppliesLater {
					t.Error("it is said to apply at once")
				}
				return chosen
			})
			a.Tell(conversation.FromApp{T: "stop"})
			a.UntilStatus("idle", "working", "idle")
			if a.Now().AppliesLater {
				t.Error("it still applies later")
			}
			a.Said("hello")
			a.Lock()
			defer a.Unlock()
			if got := a.Received.String(); strings.Contains(got[strings.LastIndex(got, "Stopped"):], `"appliesLater":true`) {
				t.Error("it applies later in the turn that began with it")
			}
		})
	}
}

func TestALeftPlanModeStaysLeftAfterARestart(t *testing.T) {
	const chosen = "on-request/read-only"
	a := standinWithLog(t, conversation.Start{Mode: chosen})
	a.Tell(conversation.FromApp{T: "mode", Value: "plan"})
	a.Say("hello")
	a.UntilStatus("idle", "working", "done")
	a.Tell(conversation.FromApp{T: "mode", Value: chosen})
	a.Tell(conversation.FromApp{T: "restart"})
	a.UntilStatus("idle", "working", "done", "idle")
	if mode := a.Now().Mode; mode != chosen {
		t.Errorf("mode %s after the restart", mode)
	}
	a.Say("hello")
	if got := a.overrides(2)[1]; !strings.Contains(got, `"collaborationMode":{"mode":"default"`) {
		t.Errorf("started with %s", got)
	}
}

func TestAChangeWhileCodexWorks(t *testing.T) {
	a := asking(t, `{"method":"thread/settings/updated","params":{"threadId":"t1","threadSettings":{"model":"small","approvalPolicy":"never","sandboxPolicy":{"type":"readOnly"}}}}`)
	a.Until("the first settings", func() bool { return a.State.Mode == "never/read-only" && a.State.Model == "small" })
	a.Tell(conversation.FromApp{T: "mode", Value: "plan"})
	a.Until("the change", func() bool { return a.State.Mode == "plan" })
	if got := a.Now().Modes; got[len(got)-1] != (conversation.Mode{ID: "never/read-only", Name: "never/read-only"}) {
		t.Errorf("modes %+v", got)
	}
}

func TestARefusedTurnKeepsTheChange(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+`read message; echo '{"id":6,"error":{"code":-32600,"message":"not now"}}'; exec cat >log`), conversation.Start{})
	a.adapter.c.Update(func(s *conversation.State) { s.Models = []conversation.Model{{ID: "big", Efforts: []string{"low"}}} })
	a.Tell(conversation.FromApp{T: "effort", Value: "low"})
	a.Tell(conversation.FromApp{T: "mode", Value: "never/danger-full-access"})
	a.Say("hello")
	a.UntilRefused("not now")
	a.adapter.patience = 100 * time.Millisecond
	a.Say("hello")
	if got := a.overrides(1); got[0] != `{"approvalPolicy":"never","effort":"low","sandboxPolicy":{"type":"dangerFullAccess"}}` {
		t.Errorf("started with %s", got)
	}
}

func TestTheHostsOwnSettings(t *testing.T) {
	for _, c := range []struct{ policy, sandbox, id string }{
		{`"untrusted"`, `{"type":"workspaceWrite"}`, "untrusted/workspace-write"},
		{`{"granular":{"rules":true}}`, `{"type":"externalSandbox"}`, "granular/external-sandbox"},
		{`"never"`, `{"type":"newKind"}`, "never/newKind"},
		{`null`, `{"type":"readOnly"}`, ""},
	} {
		if got := (permissions{json.RawMessage(c.policy), json.RawMessage(c.sandbox)}).mode(); got != c.id {
			t.Errorf("%s and %s are %q, want %q", c.policy, c.sandbox, got, c.id)
		}
	}
	if modes := offered("on-request/danger-full-access", "plan", ""); len(modes) != 4 || modes[3] != (conversation.Mode{ID: "on-request/danger-full-access", Name: "on-request/danger-full-access", Unsafe: true}) {
		t.Errorf("offers %+v", modes)
	}
}
