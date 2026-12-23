package claude

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"agentmon/agent/internal/conversation"
)

var standin string

func TestMain(m *testing.M) {
	os.Exit(func() int {
		dir, err := os.MkdirTemp("", "standin")
		if err != nil {
			panic(err)
		}
		defer os.RemoveAll(dir)
		standin = filepath.Join(dir, "claude")
		if out, err := exec.Command("go", "build", "-o", standin, "agentmon/agent/cmd/agentmon-standin").CombinedOutput(); err != nil {
			fmt.Fprintf(os.Stderr, "go build: %v\n%s", err, out)
			return 1
		}
		return m.Run()
	}())
}

func eventually(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for deadline := time.Now().Add(15 * time.Second); !ok(); time.Sleep(2 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
	}
}

// app is connected to a conversation and keeps what it is told, as the real
// one does.
type app struct {
	t       *testing.T
	adapter *adapter
	folder  string
	conn    *websocket.Conn

	mu       sync.Mutex
	state    conversation.State
	statuses []string
	items    []conversation.Item
	refused  []string
	received strings.Builder // all messages
}

// open starts a conversation in a new home, or resumes one in the current home.
func open(t *testing.T, command string, s conversation.Start) *app {
	t.Helper()
	if s.ID == "" {
		t.Setenv("HOME", t.TempDir())
		t.Setenv("CLAUDE_CONFIG_DIR", "")
	}
	if s.Folder == "" {
		s.Folder = t.TempDir()
	}
	c := conversation.New("claude", time.Now)
	adapter := New(c, command).(*adapter)
	if err := adapter.Start(s); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(adapter.Close)
	a := serve(t, c, adapter)
	a.adapter, a.folder = adapter, s.Folder
	return a
}

func serve(t *testing.T, c *conversation.Conversation, adapter conversation.Adapter) *app {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "agentmon-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	socket := filepath.Join(dir, "sockets", "1.sock")
	ctx, cancel := context.WithCancel(context.Background())
	served := make(chan error, 1)
	go func() { served <- conversation.Serve(ctx, socket, c, adapter) }()
	t.Cleanup(func() {
		cancel()
		if err := <-served; err != nil {
			t.Errorf("Serve: %v", err)
		}
	})
	a := &app{t: t}
	eventually(t, "a connection", func() bool {
		a.conn, err = conversation.Dial(ctx, socket)
		return err == nil
	})
	t.Cleanup(func() { a.conn.Close() })
	go a.listen()
	a.until("the first state", func() bool { return a.state.Version != 0 })
	return a
}

func (a *app) listen() {
	for {
		_, data, err := a.conn.ReadMessage()
		if err != nil {
			return
		}
		var m struct {
			T      string `json:"t"`
			ID     string `json:"id"`
			Text   string `json:"text"`
			Reason string `json:"reason"`
			Item   conversation.Item
			Items  []conversation.Item
		}
		json.Unmarshal(data, &m)
		a.mu.Lock()
		a.received.Write(data)
		at := func(id string) int {
			return slices.IndexFunc(a.items, func(item conversation.Item) bool { return item.ID == id })
		}
		switch m.T {
		case "state":
			a.state = conversation.State{}
			json.Unmarshal(data, &a.state)
			if n := len(a.statuses); n == 0 || a.statuses[n-1] != a.state.Status {
				a.statuses = append(a.statuses, a.state.Status)
			}
			if m.Items != nil {
				a.items = m.Items
			}
		case "item":
			if i := at(m.Item.ID); i >= 0 {
				a.items[i] = m.Item
			} else {
				a.items = append(a.items, m.Item)
			}
		case "text":
			a.items[at(m.ID)].Text += m.Text
		case "refused":
			a.refused = append(a.refused, m.Reason)
		}
		a.mu.Unlock()
	}
}

func (a *app) until(what string, ok func() bool) {
	a.t.Helper()
	eventually(a.t, what, func() bool {
		a.mu.Lock()
		defer a.mu.Unlock()
		return ok()
	})
}

func (a *app) untilStatus(statuses ...string) {
	a.t.Helper()
	a.until(strings.Join(statuses, ", "), func() bool { return slices.Equal(a.statuses, statuses) })
}

func (a *app) tell(m conversation.FromApp) {
	a.t.Helper()
	if err := a.conn.WriteJSON(m); err != nil {
		a.t.Fatal(err)
	}
}

func (a *app) say(text string) (id string) {
	a.t.Helper()
	id = conversation.NewID()
	a.tell(conversation.FromApp{T: "send", ID: id, Text: text})
	return id
}

func (a *app) shown() []string {
	a.mu.Lock()
	defer a.mu.Unlock()
	var out []string
	for _, item := range a.items {
		out = append(out, words(item))
	}
	return out
}

// words puts an item in one line.
func words(item conversation.Item) string {
	line := item.Kind
	if item.Unread {
		line += " (unread)"
	}
	if s := item.Step; s != nil {
		line += fmt.Sprintf(" %s, %s: %s", s.Verb, s.State, s.Title)
	}
	if r := item.Request; r != nil {
		line += " " + r.Title + " [" + r.Outcome + "]"
	}
	if item.Text != "" {
		line += " " + item.Text
	}
	if item.Offer != "" {
		line += " (offers " + item.Offer + ")"
	}
	return line
}

// now is the state that the app was last told.
func (a *app) now() conversation.State {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.state
}

func (a *app) check(want ...string) {
	a.t.Helper()
	if got := a.shown(); !slices.Equal(got, want) {
		a.t.Errorf("shows\n  %s\nwant\n  %s", strings.Join(got, "\n  "), strings.Join(want, "\n  "))
	}
}

func (a *app) checkTurns(want uint64) {
	a.t.Helper()
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.state.Turns != want {
		a.t.Errorf("%d turns, want %d", a.state.Turns, want)
	}
}

func TestANewConversationHasItsIDBeforeAnyMessage(t *testing.T) {
	a := open(t, standin, conversation.Start{Model: "opus", Mode: "plan"})
	if s := a.now(); len(s.ID) != 36 || s.Status != "idle" || s.Folder != a.folder || s.Model != "opus" || s.Mode != "plan" {
		t.Errorf("state %+v", s)
	}
	a.check()
}

func TestHello(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	id := a.say("hello")
	a.untilStatus("idle", "working", "done")
	a.check("user hello", "text You wrote: hello")
	a.checkTurns(1)
	if a.items[0].ID != id {
		t.Errorf("the message has id %s, want %s", a.items[0].ID, id)
	}
}

func TestAMessageWhileClaudeWorksIsUnreadUntilClaudeStartsOnIt(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("long")
	a.until("some text", func() bool { return len(a.items) == 2 })
	a.say("second")
	a.until("the second message", func() bool { return len(a.items) == 3 })
	if got := a.shown()[2]; got != "user (unread) second" {
		t.Errorf("shows %q", got)
	}
	a.mu.Lock()
	if a.state.Turns != 0 {
		t.Error("sending waited for the turn to end")
	}
	a.mu.Unlock()
	a.until("the second answer", func() bool { return a.state.Turns == 2 })
	if got := a.shown(); got[2] != "user second" || got[3] != "text You wrote: second" {
		t.Errorf("shows %q", got[2:])
	}
	if text := a.items[1].Text; strings.Count(text, "\n") != 100 || !strings.HasSuffix(text, "Line 100 of a long reply.\n") {
		t.Errorf("the long reply is %q", text)
	}
}

func TestSteps(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("steps")
	a.untilStatus("idle", "working", "done")
	a.check(
		"user steps",
		"text I'll read the brief, then make the change.",
		"step read, done: brief.md",
		"step edit, done: brief.md",
		"step run, done: go test ./...",
		"step run, failed: ls missing.txt",
		"step search, done: two columns",
		"text The brief now says **three columns**. `docs/layout.md` still says two.",
	)
	edit := a.items[3].Step
	want := conversation.Change{
		Path: "/work/docs/brief.md",
		Diff: "@@ -1,3 +1,4 @@\n # Brief\n \n-The grid has two columns.\n+The grid has three columns.\n+Each is at least 320 points wide.\n",
	}
	if len(edit.Changes) != 1 || edit.Changes[0] != want {
		t.Errorf("changes %+v", edit.Changes)
	}
	if out := a.items[5].Step.Output; out != "Exit code 1\nls: missing.txt: No such file or directory" {
		t.Errorf("output %q", out)
	}
}

func TestStopKeepsTheTextSoFar(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("long")
	a.until("some text", func() bool { return len(a.items) == 2 && strings.Count(a.items[1].Text, "\n") > 3 })
	a.tell(conversation.FromApp{T: "stop"})
	a.untilStatus("idle", "working", "idle")
	a.checkTurns(0)
	got := a.shown()
	if len(got) != 3 || !strings.HasPrefix(got[1], "text Line 1 of a long reply.\nLine 2") || got[2] != "notice Stopped" {
		t.Errorf("shows %q", got)
	}
	a.say("hello")
	a.untilStatus("idle", "working", "idle", "working", "done")
}

func TestAReplyAfterAStoppedOneIsItsOwn(t *testing.T) {
	a := open(t, script(t, `read initialize; read hello; cat <<'E'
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
	a.say("hello")
	a.until("the end of the first turn", func() bool { return len(a.statuses) == 3 })
	a.say("again")
	a.until("the end of the second turn", func() bool { return len(a.statuses) == 5 })
	a.check("user (unread) hello", "text half an answer", "notice Stopped", "user (unread) again", "text a whole answer")
}

func TestAStopThatHitsTheNextTurn(t *testing.T) {
	a := open(t, script(t, `read initialize; read hello; cat <<'E'
{"type":"system","subtype":"init"}
E
read interrupt; cat <<'E'
{"type":"result","subtype":"success"}
{"type":"system","subtype":"init"}
{"type":"result","subtype":"error_during_execution","is_error":true,"terminal_reason":"aborted_tools","uuid":"e1"}
E
exec cat >/dev/null`), conversation.Start{})
	a.say("hello")
	a.untilStatus("idle", "working")
	a.tell(conversation.FromApp{T: "stop"})
	a.untilStatus("idle", "working", "done", "working", "idle")
	a.checkTurns(1)
	a.check("user (unread) hello", "notice Stopped")
}

func TestAnErrorAfterAStopWhileIdleIsStillAnError(t *testing.T) {
	a := open(t, script(t, `read initialize; read interrupt; read hello; cat <<'E'
{"type":"system","subtype":"init"}
{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["It broke"],"uuid":"e1"}
E
exec cat >/dev/null`), conversation.Start{})
	a.tell(conversation.FromApp{T: "stop"})
	a.say("hello")
	a.untilStatus("idle", "working", "done")
	a.check("user (unread) hello", "notice It broke (offers terminal)")
}

func TestStopEndsTheRunningStep(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("command")
	a.until("the request", func() bool { return a.state.Status == "waiting" })
	a.tell(conversation.FromApp{T: "stop"})
	a.untilStatus("idle", "working", "waiting", "working", "idle")
	a.check("user command", "text I'll look up the newest version.", "step run, failed: npm view left-pad version",
		"request Claude wants to run a command [cancelled]", "notice Stopped")
}

func TestCrashAndStartAgain(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("crash")
	a.untilStatus("idle", "working", "ended")
	a.checkTurns(1)
	before := []string{"user crash", "text The build needs a moment, ", "notice Claude ended: Fatal error: out of memory (offers restart)"}
	a.check(before...)
	id := a.now().ID
	if a.now().EndedBecause != "Fatal error: out of memory" {
		t.Errorf("ended because %q", a.now().EndedBecause)
	}

	a.tell(conversation.FromApp{T: "restart"})
	a.untilStatus("idle", "working", "ended", "idle")
	a.say("hello")
	a.untilStatus("idle", "working", "ended", "idle", "working", "done")
	a.check(append(before, "user hello", "text You wrote: hello")...)
	if a.now().ID != id || a.now().EndedBecause != "" {
		t.Errorf("state %+v", a.now())
	}
}

func TestACrashEndsTheRunningStep(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("command")
	a.until("the request", func() bool { return a.state.Status == "waiting" })
	a.adapter.run.cmd.Process.Kill()
	a.untilStatus("idle", "working", "waiting", "ended")
	if got := a.shown()[2:4]; got[0] != "step run, failed: npm view left-pad version" || got[1] != "request Claude wants to run a command [cancelled]" {
		t.Errorf("shows %q", got)
	}
}

func TestRestartBeforeAnyMessage(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	id := a.now().ID
	a.tell(conversation.FromApp{T: "restart"})
	a.say("hello")
	a.untilStatus("idle", "working", "done")
	if a.now().ID != id {
		t.Errorf("the id became %s", a.now().ID)
	}
	a.check("user hello", "text You wrote: hello")
}

func TestATurnThatStartsByItself(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("wakes")
	a.untilStatus("idle", "working", "done", "working", "done")
	a.checkTurns(2)
	a.check("user wakes", "step run, done: sleep 1 && echo built", "text The build is running.", "text The build has finished.")
}

func TestHelpersAreOneStep(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("helpers")
	a.until("the first turn", func() bool { return a.state.Turns == 1 })
	a.check("user helpers", "step helper, running: 2 helpers", "text Two helpers are reading the code.")
	a.until("the second turn", func() bool { return a.state.Turns == 2 })
	a.check("user helpers", "step helper, done: 2 helpers", "text Two helpers are reading the code.",
		"text The server keeps the sessions, and the app shows them.")
}

func TestClaudesOwnErrors(t *testing.T) {
	for message, words := range map[string]string{
		"limit":  "You've hit your session limit · resets 3pm",
		"signin": "Not logged in · Please run /login",
	} {
		t.Run(message, func(t *testing.T) {
			a := open(t, standin, conversation.Start{})
			a.say(message)
			a.untilStatus("idle", "working", "done")
			a.check("user "+message, "notice "+words+" (offers terminal)")
		})
	}
}

func TestAnErrorThatOnlyTheResultHas(t *testing.T) {
	for line, words := range map[string]string{
		`{"type":"result","subtype":"success","is_error":true,"result":"Try later","uuid":"r1"}`:                  "Try later",
		`{"type":"result","subtype":"error_max_turns","is_error":true,"errors":["Too many turns"],"uuid":"r1"}`:   "Too many turns",
		`{"type":"result","subtype":"error_during_execution","is_error":true,"errors":[],"result":7,"uuid":"r1"}`: "error_during_execution",
	} {
		a := open(t, script(t, `read initialize; read message; echo '{"type":"system","subtype":"init"}'; echo '`+line+`'; exec cat >/dev/null`), conversation.Start{})
		a.say("hello")
		a.untilStatus("idle", "working", "done")
		a.check("user (unread) hello", "notice "+words+" (offers terminal)")
	}
}

// script writes a program that takes the place of Claude.
func script(t *testing.T, body string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "claude")
	if err := os.WriteFile(path, []byte("#!/bin/sh\n"+body), 0o755); err != nil {
		t.Fatal(err)
	}
	return path
}

func contents(t *testing.T, path string) string {
	t.Helper()
	var data []byte
	eventually(t, path, func() bool {
		data, _ = os.ReadFile(path)
		return strings.HasSuffix(string(data), "\n")
	})
	return string(data)
}

func TestHowClaudeIsStarted(t *testing.T) {
	for _, name := range []string{"TMUX", "TMUX_PANE", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"} {
		t.Setenv(name, "inherited")
	}
	t.Setenv("KEPT", "inherited")
	notes := script(t, `echo "$@" >args; env | grep =inherited >env; ps -o pgid= -p $$ >group; echo $$ >pid; exec cat >/dev/null`)
	usual := "-p --input-format stream-json --output-format stream-json --verbose --include-partial-messages --permission-prompt-tool stdio --replay-user-messages --allow-dangerously-skip-permissions"

	a := open(t, notes, conversation.Start{})
	in := func(file string) string { return strings.TrimSpace(contents(t, filepath.Join(a.folder, file))) }
	pid := in("pid")
	if got, want := in("args"), usual+" --session-id "+a.now().ID; got != want {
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
	a := New(c, standin)
	if err := a.Start(conversation.Start{Folder: filepath.Join(t.TempDir(), "gone")}); err == nil {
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
	if err := a.Start(resumed); err == nil {
		t.Error("it started")
	}
	if s := c.State(); (conversation.Start{ID: s.ID, Folder: s.Folder, Model: s.Model, Mode: s.Mode}) != resumed {
		t.Errorf("state %+v", s)
	}

	if err := a.Start(conversation.Start{Folder: resumed.Folder}); err == nil {
		t.Error("it started")
	}
	before := c.State()
	a.command = standin
	if err := a.Start(conversation.Start{ID: before.ID, Folder: before.Folder}); err != nil {
		t.Fatal(err)
	}
	if err := a.Send("m1", "hello"); err != nil {
		t.Fatal(err)
	}
	eventually(t, "the answer", func() bool { return c.State().Status == "done" })
	if before.ID == "" || c.State().ID != before.ID {
		t.Errorf("the id went from %q to %q", before.ID, c.State().ID)
	}
}

func TestCloseSaysNothing(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("long")
	a.until("some text", func() bool { return len(a.items) == 2 })
	a.adapter.Close()
	a.adapter.Close()
	if s := a.adapter.c.State(); s.Status != "working" || s.Turns != 0 {
		t.Errorf("state %+v", s)
	}
	if n := len(a.shown()); n != 2 {
		t.Errorf("%d items", n)
	}
}

func TestCloseEndsTheCommandClaudeRuns(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.say("runs")
	var command int
	eventually(t, "the command", func() bool {
		out, _ := exec.Command("pgrep", "-P", strconv.Itoa(a.adapter.run.cmd.Process.Pid)).Output()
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
	eventually(t, "the command to go", func() bool { return syscall.Kill(command, 0) == syscall.ESRCH })
	if s := a.adapter.c.State(); s.Status != "working" || s.EndedBecause != "" {
		t.Errorf("state %+v", s)
	}
	a.until("the step to end", func() bool { return a.items[len(a.items)-1].Step.State == failed })
}

func TestARestartEndsTheHelpersOfTheOldProcess(t *testing.T) {
	a := open(t, script(t, `[ -e again ] && exec cat >/dev/null
touch again
cat <<'E'
{"type":"system","subtype":"init"}
{"type":"assistant","message":{"id":"r1","content":[{"type":"tool_use","id":"t1","name":"Agent","input":{}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1"}]},"tool_use_result":{"isAsync":true}}
{"type":"result","subtype":"success"}
E
exec cat >/dev/null`), conversation.Start{})
	a.until("the end of the turn", func() bool { return a.state.Status == "done" })
	a.check("step helper, running: 1 helper")
	a.tell(conversation.FromApp{T: "restart"})
	a.until("the restart", func() bool { return a.state.Status == "idle" })
	a.check("step helper, failed: 1 helper")
	a.checkTurns(1)
}

func TestCloseKillsWhatDoesNotEnd(t *testing.T) {
	a := open(t, script(t, "trap '' TERM; sleep 60 & echo $! >child; wait"), conversation.Start{})
	child, err := strconv.Atoi(strings.TrimSpace(contents(t, filepath.Join(a.folder, "child"))))
	if err != nil {
		t.Fatal(err)
	}
	a.adapter.patience = 50 * time.Millisecond
	a.adapter.Close()
	eventually(t, "the child to go", func() bool { return syscall.Kill(child, 0) == syscall.ESRCH })
}

func TestNothingIsLeftOfAProgramThatEnds(t *testing.T) {
	a := open(t, script(t, "sleep 60 & echo $! >child; exit 3"), conversation.Start{})
	child, err := strconv.Atoi(strings.TrimSpace(contents(t, filepath.Join(a.folder, "child"))))
	if err != nil {
		t.Fatal(err)
	}
	a.until("the end", func() bool { return a.state.Status == "ended" })
	a.check("notice Claude ended: exit status 3 (offers restart)")
	eventually(t, "the child to go", func() bool { return syscall.Kill(child, 0) == syscall.ESRCH })
}

func TestAProgramThatDoesNotReadIsEnded(t *testing.T) {
	a := open(t, script(t, "exec sleep 60"), conversation.Start{})
	a.adapter.patience = 50 * time.Millisecond
	a.say(strings.Repeat("long ", 50_000))
	a.untilStatus("idle", "ended")
	a.until("the refusal", func() bool { return slices.Equal(a.refused, []string{errNotReading.Error()}) })
	if got := a.shown(); len(got) != 1 || !strings.HasPrefix(got[0], "notice Claude ended") {
		t.Errorf("shows %.200q", got)
	}
}
