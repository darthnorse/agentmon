package claude

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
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
	c := conversation.New("claude", time.Now)
	adapter := New(c, command).(*adapter)
	return app{conversationtest.Open(t, c, adapter, s), adapter}
}

func TestANewConversationHasItsIDBeforeAnyMessage(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{Model: "opus", Mode: "plan"})
	if s := a.Now(); len(s.ID) != 36 || s.Status != "idle" || s.Folder != a.Folder || s.Model != "opus" || s.Mode != "plan" {
		t.Errorf("state %+v", s)
	}
	a.Check()
}

func TestAReplyAfterAStoppedOneIsItsOwn(t *testing.T) {
	a := open(t, conversationtest.Script(t, `read initialize; read hello; cat <<'E'
{"type":"system","subtype":"init"}
{"type":"stream_event","event":{"type":"message_start","message":{"id":"r1"}}}
{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text"}}}
{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"half an answer"}}}
{"type":"result","subtype":"error_during_execution","is_error":true,"terminal_reason":"aborted_streaming","uuid":"e1"}
E
read again; cat <<'E'
{"type":"system","subtype":"init"}
{"type":"assistant","message":{"id":"r2","content":[{"type":"text","text":"a whole answer"}]}}
{"type":"result","subtype":"success"}
E
exec cat >/dev/null`), conversation.Start{})
	a.Say("hello")
	a.Until("the end of the first turn", func() bool { return len(a.Statuses) == 3 })
	a.Say("again")
	a.Until("the end of the second turn", func() bool { return len(a.Statuses) == 5 })
	a.Check("user (unread) hello", "text half an answer", "notice Stopped", "user (unread) again", "text a whole answer")
}

func TestAStopThatHitsTheNextTurn(t *testing.T) {
	a := open(t, conversationtest.Script(t, `read initialize; read hello; cat <<'E'
{"type":"system","subtype":"init"}
E
read interrupt; cat <<'E'
{"type":"result","subtype":"success"}
{"type":"system","subtype":"init"}
{"type":"result","subtype":"error_during_execution","is_error":true,"terminal_reason":"aborted_tools","uuid":"e1"}
E
exec cat >/dev/null`), conversation.Start{})
	a.Say("hello")
	a.UntilStatus("idle", "working")
	a.Tell(conversation.FromApp{T: "stop"})
	a.UntilStatus("idle", "working", "done", "working", "idle")
	a.CheckTurns(1)
	a.Check("user (unread) hello", "notice Stopped")
}

func TestAnErrorAfterAStopWhileIdleIsStillAnError(t *testing.T) {
	a := open(t, conversationtest.Script(t, `read initialize; read interrupt; read hello; cat <<'E'
{"type":"system","subtype":"init"}
{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["It broke"],"uuid":"e1"}
E
exec cat >/dev/null`), conversation.Start{})
	a.Tell(conversation.FromApp{T: "stop"})
	a.Say("hello")
	a.UntilStatus("idle", "working", "done")
	a.Check("user (unread) hello", "notice It broke (offers terminal)")
}

func TestACrashEndsTheRunningStep(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{})
	a.Say("command")
	a.Until("the request", func() bool { return a.State.Status == "waiting" })
	a.adapter.run.process.Kill()
	a.UntilStatus("idle", "working", "waiting", "ended")
	if got := a.Shown()[2:4]; got[0] != "step run, failed: npm view left-pad version" || got[1] != "request Claude wants to run a command [cancelled]" {
		t.Errorf("shows %q", got)
	}
}

func TestRestartBeforeAnyMessage(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{})
	id := a.Now().ID
	a.Tell(conversation.FromApp{T: "restart"})
	a.Say("hello")
	a.UntilStatus("idle", "working", "done")
	if a.Now().ID != id {
		t.Errorf("the id became %s", a.Now().ID)
	}
	a.Check("user hello", "text You wrote: hello")
}

func TestARestartGoesOnAfterAClear(t *testing.T) {
	a := open(t, conversationtest.Script(t, `echo "$@" >>args
[ -e again ] && exec cat >/dev/null
touch again
next() { read message; id=$(echo "$message" | sed 's/.*"uuid":"\([^"]*\)".*/\1/'); echo '{"type":"command_lifecycle","command_uuid":"'$id'","state":"started"}'; }
read initialize; next; cat <<'E'
{"type":"system","subtype":"init","session_id":"OLD"}
{"type":"assistant","session_id":"OLD","message":{"id":"r1","content":[{"type":"text","text":"hello"}]}}
{"type":"result","subtype":"success","session_id":"OLD"}
E
next; cat <<'E'
{"type":"conversation_reset","session_id":"OLD","new_conversation_id":"OTHER"}
{"type":"system","subtype":"background_tasks_changed","tasks":[],"session_id":"OLD"}
{"type":"system","subtype":"init","session_id":"NEW"}
{"type":"result","subtype":"success","session_id":"NEW"}
E
next; mkdir -p "$HOME/.claude/projects/p"; cat >"$HOME/.claude/projects/p/NEW.jsonl" <<E
{"type":"user","uuid":"$id","cwd":"$PWD","message":{"content":"after"}}
{"type":"assistant","uuid":"a2","parentUuid":"$id","message":{"id":"r2","content":[{"type":"text","text":"hello again"}]}}
E
cat <<'E'
{"type":"system","subtype":"init","session_id":"NEW"}
{"type":"assistant","session_id":"NEW","message":{"id":"r2","content":[{"type":"text","text":"hello again"}]}}
{"type":"result","subtype":"success","session_id":"NEW"}
E
exec cat >/dev/null`), conversation.Start{})
	for i, text := range []string{"before", "/clear", "after"} {
		a.Say(text)
		a.Until("the end of "+text, func() bool { return a.State.Turns == uint64(i+1) })
	}
	want := []string{"user before", "text hello", "user /clear", "user after", "text hello again"}
	a.Check(want...)
	if id := a.Now().ID; id != "NEW" {
		t.Errorf("the id is %s", id)
	}
	a.Tell(conversation.FromApp{T: "restart"})
	a.Until("the restart", func() bool { return a.State.Status == "idle" })
	a.Check(want...)
	conversationtest.Eventually(t, "--resume NEW", func() bool {
		return strings.HasSuffix(conversationtest.Contents(t, filepath.Join(a.Folder, "args")), " --resume NEW\n")
	})
	a.Tell(conversation.FromApp{T: "quit"})
	a.Until("the answer", func() bool { return strings.Contains(a.Received.String(), `{"t":"quit","id":"NEW"`) })
}

func TestATurnThatStartsByItself(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{})
	a.Say("wakes")
	a.UntilStatus("idle", "working", "done", "working", "done")
	a.CheckTurns(2)
	a.Check("user wakes", "step run, done: sleep 1 && echo built", "text The build is running.", "text The build has finished.")
}

func TestHelpersAreOneStep(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{})
	a.Say("helpers")
	a.Until("the first turn", func() bool { return a.State.Turns == 1 })
	a.Check("user helpers", "step helper, running: 2 helpers", "text Two helpers are reading the code.")
	a.Until("the second turn", func() bool { return a.State.Turns == 2 })
	a.Check("user helpers", "step helper, done: 2 helpers", "text Two helpers are reading the code.",
		"text The server keeps the sessions, and the app shows them.")
}

func TestAnErrorThatOnlyTheResultHas(t *testing.T) {
	for line, words := range map[string]string{
		`{"type":"result","subtype":"success","is_error":true,"result":"Try later","uuid":"r1"}`:                  "Try later",
		`{"type":"result","subtype":"error_max_turns","is_error":true,"errors":["Too many turns"],"uuid":"r1"}`:   "Too many turns",
		`{"type":"result","subtype":"error_during_execution","is_error":true,"errors":[],"result":7,"uuid":"r1"}`: "error_during_execution",
	} {
		a := open(t, conversationtest.Script(t, `read initialize; read message; echo '{"type":"system","subtype":"init"}'; echo '`+line+`'; exec cat >/dev/null`), conversation.Start{})
		a.Say("hello")
		a.UntilStatus("idle", "working", "done")
		a.Check("user (unread) hello", "notice "+words+" (offers terminal)")
	}
}

func TestHowClaudeIsStarted(t *testing.T) {
	for _, name := range []string{"TMUX", "TMUX_PANE", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"} {
		t.Setenv(name, "inherited")
	}
	t.Setenv("KEPT", "inherited")
	notes := conversationtest.Script(t, `echo "$@" >args; env | grep =inherited >env; ps -o pgid= -p $$ >group; echo $$ >pid; exec cat >/dev/null`)
	usual := "-p --input-format stream-json --output-format stream-json --verbose --include-partial-messages --permission-prompt-tool stdio --replay-user-messages --allow-dangerously-skip-permissions"

	a := open(t, notes, conversation.Start{})
	in := func(file string) string {
		return strings.TrimSpace(conversationtest.Contents(t, filepath.Join(a.Folder, file)))
	}
	pid := in("pid")
	if got, want := in("args"), usual+" --session-id "+a.Now().ID; got != want {
		t.Errorf("arguments\n%s\nwant\n%s", got, want)
	}
	if got := in("env"); got != "KEPT=inherited" {
		t.Errorf("environment has %q", got)
	}
	if a.adapter.root != (os.Geteuid() == 0) {
		t.Errorf("root: %v", a.adapter.root)
	}
	if group := in("group"); group != pid {
		t.Errorf("process %s is in group %s", pid, group)
	}

	folder := t.TempDir()
	store(t, filepath.Join(os.Getenv("HOME"), ".claude"), "abc", fmt.Sprintf(`{"type":"mode","cwd":%q}`, folder))
	a = open(t, notes, conversation.Start{ID: "abc", Folder: folder, Model: "opus", Mode: "plan"})
	if got, want := in("args"), usual+" --resume abc --permission-mode plan --model opus"; got != want {
		t.Errorf("arguments\n%s\nwant\n%s", got, want)
	}
}

func TestStartFailsInAFolderThatIsGone(t *testing.T) {
	c := conversation.New("claude", time.Now)
	a := New(c, conversationtest.Claude)
	if err := a.Start(t.Context(), conversation.Start{Folder: filepath.Join(t.TempDir(), "gone")}); err == nil {
		t.Error("it started")
	}
	a.Close()
}

func TestStartAgainAfterAStartThatFailed(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("CLAUDE_CONFIG_DIR", "")
	c := conversation.New("claude", time.Now)
	a := New(c, filepath.Join(t.TempDir(), "claude")).(*adapter)
	defer a.Close()

	resumed := conversation.Start{ID: "abc", Folder: t.TempDir(), Model: "opus", Mode: "plan"}
	store(t, filepath.Join(os.Getenv("HOME"), ".claude"), "abc", fmt.Sprintf(`{"type":"mode","cwd":%q}`, resumed.Folder))
	if err := a.Start(t.Context(), resumed); err == nil {
		t.Error("it started")
	}
	if s := c.State(); (conversation.Start{ID: s.ID, Folder: s.Folder, Model: s.Model, Mode: s.Mode}) != resumed {
		t.Errorf("state %+v", s)
	}

	if err := a.Start(t.Context(), conversation.Start{Folder: resumed.Folder}); err == nil {
		t.Error("it started")
	}
	before := c.State()
	a.command = conversationtest.Claude
	if err := a.Start(t.Context(), conversation.Start{ID: before.ID, Folder: before.Folder}); err != nil {
		t.Fatal(err)
	}
	if err := a.Send("m1", "hello"); err != nil {
		t.Fatal(err)
	}
	conversationtest.Eventually(t, "the answer", func() bool { return c.State().Status == "done" })
	if before.ID == "" || c.State().ID != before.ID {
		t.Errorf("the id went from %q to %q", before.ID, c.State().ID)
	}
}

func TestCloseSaysNothing(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{})
	a.Say("long")
	a.Until("some text", func() bool { return len(a.Items) == 2 })
	a.adapter.Close()
	a.adapter.Close()
	if s := a.adapter.c.State(); s.Status != "working" || s.Turns != 0 {
		t.Errorf("state %+v", s)
	}
	if n := len(a.Shown()); n != 2 {
		t.Errorf("%d items", n)
	}
}

func TestCloseEndsTheCommandClaudeRuns(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{})
	a.Say("runs")
	var command int
	conversationtest.Eventually(t, "the command", func() bool {
		out, _ := exec.Command("pgrep", "-P", strconv.Itoa(a.adapter.run.process.Pid)).Output()
		command, _ = strconv.Atoi(strings.TrimSpace(string(out)))
		return command != 0
	})
	if group, err := syscall.Getpgid(command); err != nil || group != command {
		t.Errorf("the command %d is in group %d: %v", command, group, err)
	}
	start := time.Now()
	a.adapter.Close()
	if took := time.Since(start); took > 3*time.Second {
		t.Errorf("it took %v", took)
	}
	conversationtest.Eventually(t, "the command to go", func() bool { return syscall.Kill(command, 0) == syscall.ESRCH })
	if s := a.adapter.c.State(); s.Status != "working" || s.EndedBecause != "" {
		t.Errorf("state %+v", s)
	}
	a.Until("the step to end", func() bool { return a.Items[len(a.Items)-1].Step.State == conversation.StepFailed })
}

func TestARestartEndsTheHelpersOfTheOldProcess(t *testing.T) {
	a := open(t, conversationtest.Script(t, `[ -e again ] && exec cat >/dev/null
touch again
cat <<'E'
{"type":"system","subtype":"init"}
{"type":"assistant","message":{"id":"r1","content":[{"type":"tool_use","id":"t1","name":"Agent","input":{}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1"}]},"tool_use_result":{"isAsync":true}}
{"type":"result","subtype":"success"}
E
exec cat >/dev/null`), conversation.Start{})
	a.Until("the end of the turn", func() bool { return a.State.Status == "done" })
	a.Check("step helper, running: 1 helper")
	a.Tell(conversation.FromApp{T: "restart"})
	a.Until("the restart", func() bool { return a.State.Status == "idle" })
	a.Check("step helper, failed: 1 helper")
	a.CheckTurns(1)
}

func TestCloseKillsWhatDoesNotEnd(t *testing.T) {
	a := open(t, conversationtest.Script(t, "trap '' TERM; sleep 60 & echo $! >child; wait"), conversation.Start{})
	child, err := strconv.Atoi(strings.TrimSpace(conversationtest.Contents(t, filepath.Join(a.Folder, "child"))))
	if err != nil {
		t.Fatal(err)
	}
	a.adapter.patience = 50 * time.Millisecond
	a.adapter.Close()
	conversationtest.Eventually(t, "the child to go", func() bool { return syscall.Kill(child, 0) == syscall.ESRCH })
}

func TestNothingIsLeftOfAProgramThatEnds(t *testing.T) {
	a := open(t, conversationtest.Script(t, "sleep 60 & echo $! >child; exit 3"), conversation.Start{})
	child, err := strconv.Atoi(strings.TrimSpace(conversationtest.Contents(t, filepath.Join(a.Folder, "child"))))
	if err != nil {
		t.Fatal(err)
	}
	a.Until("the end", func() bool { return a.State.Status == "ended" })
	a.Check("notice Claude ended: exit status 3 (offers restart)")
	conversationtest.Eventually(t, "the child to go", func() bool { return syscall.Kill(child, 0) == syscall.ESRCH })
}

func TestAProgramThatDoesNotReadIsEnded(t *testing.T) {
	a := open(t, conversationtest.Script(t, "exec sleep 60"), conversation.Start{})
	a.adapter.patience = 50 * time.Millisecond
	a.Say(strings.Repeat("long ", 50_000))
	a.UntilStatus("idle", "ended")
	a.Until("the refusal", func() bool { return slices.Equal(a.Refused, []string{"Claude did not take the message."}) })
	if got := a.Shown(); len(got) != 1 || !strings.HasPrefix(got[0], "notice Claude ended") {
		t.Errorf("shows %.200q", got)
	}
}
