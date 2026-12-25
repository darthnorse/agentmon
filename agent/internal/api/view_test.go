package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"agentmon/agent/internal/config"
	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
	"agentmon/agent/internal/programtest"
	"agentmon/agent/internal/state"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

func TestMain(m *testing.M) { conversationtest.Main(m) }

// viewHost has a tmux server of its own, where only the user's profile knows
// where claude and codex are. Its one session is s.
type viewHost struct {
	t             *testing.T
	home, folder  string
	target        config.Target
	machine       *state.Machine
	watcher       *conversation.Watcher
	conversations Conversations
	respawns      atomic.Int32
	remembered    atomic.Int32 // how often
	noTerminals   atomic.Bool  // tmux fails to tell the terminal of a pane
	view, list    http.Handler
}

func newViewHost(t *testing.T) *viewHost {
	t.Helper()
	if _, err := exec.LookPath("tmux"); err != nil {
		t.Skip("tmux not installed")
	}
	agent, err := conversationtest.Agent()
	if err != nil {
		t.Fatal(err)
	}
	home := conversationtest.ShortDir(t)
	h := &viewHost{
		t: t, home: home, folder: filepath.Join(home, "it's here"), machine: state.New(nil),
		target: config.Target{Label: "default", SocketName: filepath.Base(home)},
		conversations: Conversations{
			Program:    agent,
			Sockets:    filepath.Join(home, "sockets"),
			Found:      func() []string { return []string{"claude", "codex"} },
			ClaudeHome: filepath.Join(home, ".claude"),
		},
	}
	h.watcher = conversation.NewWatcher(h.machine)
	h.serve()
	t.Cleanup(func() {
		h.tmux("kill-server")
		conversationtest.Eventually(t, "the conversations to end", func() bool {
			left, _ := filepath.Glob(filepath.Join(h.conversations.Sockets, "*"))
			return len(left) == 0
		})
	})
	programs := filepath.Join(home, "programs")
	for _, folder := range []string{h.folder, programs} {
		if err := os.Mkdir(folder, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for path, text := range map[string]string{
		filepath.Join(home, ".bash_profile"): "PATH=" + programs + ":$PATH\nPS1='$ '\nclaude() { command claude --added-by-the-user \"$@\"; }\n",
		filepath.Join(programs, "claude"): `#!/bin/sh
[ "$1" = -p ] || echo "claude, IS_SANDBOX=$IS_SANDBOX, in $PWD:"
exec ` + conversationtest.Claude + ` "$@"
`,
		filepath.Join(programs, "codex"): `#!/bin/sh
[ "$1" = app-server ] || echo "codex, in $PWD:"
exec ` + conversationtest.Codex + ` "$@"
`,
	} {
		programtest.Write(t, path, text)
	}
	return h
}

// serve takes up what a test has changed in the conversations.
func (h *viewHost) serve() {
	cfg := config.Config{Targets: []config.Target{h.target}}
	h.view = ViewHandler(cfg, h.run, h.machine, h.watcher, h.conversations)
	h.list = SessionsHandler(cfg, func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.DiscoverDetailed(ctx, h.run, opts)
	}, h.run, h.machine, nil, h.watcher, h.conversations)
}

func (h *viewHost) listed() shared.Session {
	h.t.Helper()
	rr := httptest.NewRecorder()
	h.list.ServeHTTP(rr, httptest.NewRequest(http.MethodGet, "/sessions", nil))
	var body shared.SessionList
	if err := json.Unmarshal(rr.Body.Bytes(), &body); err != nil || len(body.Sessions) != 1 {
		h.t.Fatalf("listed %d %s", rr.Code, rr.Body)
	}
	return body.Sessions[0]
}

func (h *viewHost) run(ctx context.Context, args ...string) ([]byte, error) {
	if slices.Contains(args, "respawn-pane") {
		h.respawns.Add(1)
	}
	if slices.Contains(args, "@agentmon_known") {
		h.remembered.Add(1)
	}
	if slices.Contains(args, "#{pane_tty}") && h.noTerminals.Load() {
		return nil, errors.New("no terminal")
	}
	cmd := exec.CommandContext(ctx, "tmux", args...)
	cmd.Env = []string{
		"TMUX_TMPDIR=" + h.home, "HOME=" + h.home, "PATH=/usr/bin:/bin", "SHELL=/bin/bash", "TERM=xterm", "LANG=en_US.UTF-8",
		"BASH_SILENCE_DEPRECATION_WARNING=1",
	}
	out, err := cmd.Output()
	if exit, ok := err.(*exec.ExitError); ok {
		err = fmt.Errorf("%w: %s", err, exit.Stderr)
	}
	return out, err
}

func (h *viewHost) tmux(args ...string) string {
	h.t.Helper()
	out, err := h.run(context.Background(), append([]string{"-L", h.target.SocketName}, args...)...)
	if err != nil {
		h.t.Fatal(err)
	}
	return strings.TrimSuffix(string(out), "\n")
}

func (h *viewHost) pane(field string) string {
	h.t.Helper()
	return h.tmux("display-message", "-p", "-t", "=s:", "#{"+field+"}")
}

func (h *viewHost) shown() string {
	h.t.Helper()
	return h.tmux("capture-pane", "-p", "-J", "-t", "=s:")
}

func (h *viewHost) untilShown(text string) {
	h.t.Helper()
	conversationtest.Eventually(h.t, text+" in the pane", func() bool { return strings.Contains(h.shown(), text) })
}

func (h *viewHost) mark() tmux.Mark {
	h.t.Helper()
	found, err := tmux.DiscoverDetailed(context.Background(), h.run, tmux.DiscoverOpts{SocketName: h.target.SocketName})
	if err != nil {
		h.t.Fatal(err)
	}
	return found.Conversations[h.pane("pane_id")]
}

// converse makes s a conversation that is watched.
func (h *viewHost) converse(agent string, s conversation.Start) *conversationtest.App {
	h.t.Helper()
	s.Folder = h.folder
	mark := tmux.Mark{Agent: agent, Socket: filepath.Join(h.conversations.Sockets, "1.sock")}
	command := conversation.PaneCommand(h.conversations.Program, mark, s, nil)
	if err := tmux.CreateConversation(context.Background(), h.run, h.target.SocketName, "s", h.home, command, mark); err != nil {
		h.t.Fatal(err)
	}
	h.tmux("resize-window", "-t", "=s:", "-x", "300", "-y", "50")
	a := h.connect()
	conversationtest.Eventually(h.t, "the state", func() bool { return h.listed().State == shared.StateIdle })
	return a
}

func (h *viewHost) connect() *conversationtest.App {
	h.t.Helper()
	a := conversationtest.Connect(h.t, h.mark().Socket)
	a.Until("the start", func() bool { return len(a.State.Models) > 0 && a.State.Effort != "" })
	return a
}

func talked(a *conversationtest.App) *conversationtest.App {
	a.T.Helper()
	a.Said("hello")
	return a
}

// pretend makes s a conversation whose program answers a quit with this.
func (h *viewHost) pretend(quit func(*websocket.Conn)) {
	h.t.Helper()
	h.converseWith(func(conn *websocket.Conn) {
		if _, _, err := conn.ReadMessage(); err == nil {
			quit(conn)
		}
		conn.ReadMessage()
	})
}

// converseWith makes s a conversation whose program is this, for each connection.
func (h *viewHost) converseWith(serve func(*websocket.Conn)) {
	h.t.Helper()
	socket := listenUnix(h.t)
	program := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		conn, err := new(websocket.Upgrader).Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()
		serve(conn)
	})}
	go program.Serve(socket)
	h.t.Cleanup(func() { program.Close() })
	mark := tmux.Mark{Agent: "claude", Socket: socket.Addr().String()}
	if err := tmux.CreateConversation(context.Background(), h.run, h.target.SocketName, "s", h.home, "sleep 600", mark); err != nil {
		h.t.Fatal(err)
	}
}

func hasQuit(conn *websocket.Conn, folder string) {
	conn.WriteJSON(conversation.QuitMessage{T: "quit", Start: conversation.Start{ID: "1", Folder: folder}})
}

func (h *viewHost) ask(ctx context.Context, body string) (int, string) {
	rr := httptest.NewRecorder()
	h.view.ServeHTTP(rr, httptest.NewRequestWithContext(ctx, http.MethodPost, "/sessions/view", strings.NewReader(body)))
	return rr.Code, strings.TrimSpace(rr.Body.String())
}

// switched asks for a view, and checks that it is the same pane afterwards.
func (h *viewHost) switched(body string) {
	h.t.Helper()
	const names = "session_id} #{session_name} #{pane_id"
	before := h.pane(names)
	if code, answer := h.ask(context.Background(), body); code != http.StatusOK || answer != `{"name":"s"}` {
		h.t.Fatalf("answered %d %s", code, answer)
	}
	if now := h.pane(names); now != before {
		h.t.Errorf("the pane is %s, was %s", now, before)
	}
}

// refused asks for a view, and checks that the pane is left alone.
func (h *viewHost) refused(body string, code int, reason string) {
	h.t.Helper()
	before, respawns := h.pane("pane_pid"), h.respawns.Load()
	gotCode, answer := h.ask(context.Background(), body)
	if gotCode != code || answer != fmt.Sprintf(`{"error":%q}`, reason) {
		h.t.Errorf("answered %d %s, want %d %s", gotCode, answer, code, reason)
	}
	if now := h.pane("pane_pid"); now != before || h.respawns.Load() != respawns {
		h.t.Error("the pane was replaced")
	}
}

const (
	toTerminal           = `{"name":"s","view":"terminal"}`
	toConversation       = `{"name":"s","view":"conversation"}`
	stopFirst            = `{"name":"s","view":"terminal","stop":true}`
	stopForAConversation = `{"name":"s","view":"conversation","stop":true}`
	unknownConversation  = "Send a message first"
)

func TestAConversationBecomesATerminal(t *testing.T) {
	t.Parallel()
	for name, c := range map[string]struct {
		agent string
		start conversation.Start
		root  bool
		fresh bool
		want  string // with ID for the conversation's
	}{
		"claude":         {agent: "claude", start: conversation.Start{Model: "opus", Mode: "plan"}, want: "claude, IS_SANDBOX=, in FOLDER:\n--resume ID --permission-mode plan --model opus --effort high"},
		"claude as root": {agent: "claude", start: conversation.Start{Model: "opus", Mode: "bypassPermissions"}, root: true, want: "claude, IS_SANDBOX=1, in FOLDER:\n--resume ID --permission-mode bypassPermissions --model opus --effort high"},
		"claude without a message": {agent: "claude", start: conversation.Start{Model: "opus", Mode: "acceptEdits"}, fresh: true,
			want: "claude, IS_SANDBOX=, in FOLDER:\n--permission-mode acceptEdits --model opus --effort high"},
		"codex":                   {agent: "codex", start: conversation.Start{Model: "codex-big", Mode: "never/danger-full-access"}, want: "codex, in FOLDER:\nresume ID -a never -s danger-full-access -m codex-big -c model_reasoning_effort=medium"},
		"codex that plans":        {agent: "codex", start: conversation.Start{Model: "codex-big", Mode: "plan", Effort: "low"}, want: "codex, in FOLDER:\nresume ID -a on-request -s read-only -m codex-big -c model_reasoning_effort=low"},
		"codex without a message": {agent: "codex", start: conversation.Start{Model: "codex-big"}, fresh: true, want: "codex, in FOLDER:\n-a on-request -s workspace-write -m codex-big -c model_reasoning_effort=medium"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newViewHost(t)
			h.conversations.Root = c.root
			h.serve()
			a := h.converse(c.agent, c.start)
			if !c.fresh {
				talked(a)
			}
			h.switched(toTerminal)

			h.untilShown(strings.NewReplacer("ID", a.Now().ID, "FOLDER", h.folder).Replace(c.want) + "\n")
			if got := h.pane("pane_current_command"); got != c.agent {
				t.Errorf("tmux names the program %s", got)
			}
			if mark := h.mark(); mark != (tmux.Mark{}) {
				t.Errorf("still marked: %+v", mark)
			}
			if _, known := h.machine.Pane("default", h.pane("pane_id")); known {
				t.Error("hooks still do not count")
			}

			h.tmux("send-keys", "-t", "=s:", "C-d")
			conversationtest.Eventually(t, "the shell", func() bool { return h.pane("pane_current_command") == "bash" })
			h.tmux("send-keys", "-t", "=s:", `shopt -q login_shell && echo "a login shell, IS_SANDBOX=$IS_SANDBOX, in $PWD"`, "Enter")
			h.untilShown("\na login shell, IS_SANDBOX=, in " + h.folder + "\n")
		})
	}
}

func TestABusyConversationIsNotSwitched(t *testing.T) {
	t.Parallel()
	for name, c := range map[string]struct {
		reason string
		busy   func(*conversationtest.App)
	}{
		"working": {"The agent is working or waiting for an answer.", func(a *conversationtest.App) {
			a.Say("runs")
			a.Until("work", func() bool { return a.State.Status == "working" })
		}},
		"waiting": {"The agent is working or waiting for an answer.", func(a *conversationtest.App) {
			a.Say("command")
			a.Request()
		}},
		"background tasks": {"Background tasks are still running.", func(a *conversationtest.App) {
			a.Say("background")
			a.Until("the end of the turn", func() bool { return a.State.Turns == 1 && a.State.Status == "done" })
		}},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newViewHost(t)
			a := h.converse("claude", conversation.Start{Mode: "plan"})
			c.busy(a)
			h.refused(toTerminal, http.StatusConflict, c.reason)
			h.refused(toConversation, http.StatusConflict, c.reason)
			if status := a.Now().Status; status == "ended" {
				t.Error("the conversation has ended")
			}
			h.switched(stopFirst)
			h.untilShown("--resume " + a.Now().ID + " --permission-mode plan")
		})
	}
}

func TestAConversationStartsAgain(t *testing.T) {
	t.Parallel()
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			t.Parallel()
			h := newViewHost(t)
			a := h.converse(agent, conversation.Start{Model: "codex-big"})
			mode := map[string]string{"claude": "acceptEdits", "codex": "never/danger-full-access"}[agent]
			a.Tell(conversation.FromApp{T: "mode", Value: mode})
			a.Until("the mode", func() bool { return a.State.Mode == mode })
			talked(a)
			before, mark, pid := a.Now(), h.mark(), h.pane("pane_pid")

			h.switched(toConversation)
			if now := h.mark(); now.Agent != agent || now.Socket == mark.Socket || filepath.Dir(now.Socket) != h.conversations.Sockets {
				t.Errorf("marked %+v, was %+v", now, mark)
			}
			if h.pane("pane_pid") == pid {
				t.Error("it is the same program")
			}
			b := h.connect()
			if now := b.Now(); now.Start != before.Start {
				t.Errorf("started with %+v, was %+v", now.Start, before.Start)
			}
			if shown := b.Shown(); !slices.Contains(shown, "user hello") {
				t.Errorf("shows %q", shown)
			}
		})
	}
}

func TestATerminalBecomesAConversation(t *testing.T) {
	t.Parallel()
	for name, c := range map[string]struct {
		agent string
		event state.Event
		want  string
	}{
		"claude":                    {"claude", state.Event{Mode: "acceptEdits", Model: "opus", Effort: "low"}, " --model opus --mode acceptEdits --effort low"},
		"claude, mode not known":    {"claude", state.Event{}, " --mode default"},
		"codex, which tells itself": {"codex", state.Event{Mode: "default", Model: "codex-big"}, ""},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newViewHost(t)
			id := talked(h.converse(c.agent, conversation.Start{})).Now().ID
			h.switched(toTerminal)
			h.untilShown("resume " + id)
			h.tmux("send-keys", "-t", "=s:", "typed there", "Enter")
			h.untilShown("You wrote: typed there")
			c.event.Target, c.event.Pane, c.event.Name = "default", h.pane("pane_id"), "Stop"
			for _, c.event.ClaudeSessionID = range []string{"another", id} { // the first makes it forget the conversation
				h.machine.Apply(c.event)
			}
			listed, err := exec.Command("ps", "-o", "pid=", "-t", h.pane("pane_tty")).Output()
			if err != nil {
				t.Fatal(err)
			}
			before := strings.Fields(string(listed))

			h.switched(toConversation)
			a := h.connect()
			if now := a.Now(); now.ID != id || now.Folder != h.folder {
				t.Errorf("started %+v", now.Start)
			}
			a.Check("user hello", "text You wrote: hello", "user typed there", "text You wrote: typed there")
			mark := h.mark()
			want := h.conversations.Program + " conversation --agent " + c.agent + " --socket " + mark.Socket + " --id " + id + " --folder " + h.folder + c.want + " --after "
			running, err := exec.Command("ps", "-axww", "-o", "command=").Output()
			if err != nil {
				t.Fatal(err)
			}
			_, after, found := strings.Cut(string(running), want)
			after, _, _ = strings.Cut(after, "\n")
			waited := strings.Split(after, ",")
			slices.Sort(waited)
			slices.Sort(before)
			if len(before) < 2 || !slices.Equal(waited, before) {
				t.Errorf("found %v, waited for %v, want %v", found, waited, before)
			}
			for _, pid := range before {
				if exec.Command("kill", "-0", pid).Run() == nil {
					t.Errorf("process %s of the terminal still runs", pid)
				}
			}
		})
	}
}

func TestTheModeSurvivesAVisitToTheTerminal(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	id := talked(h.converse("claude", conversation.Start{Model: "opus", Mode: "bypassPermissions"})).Now().ID
	h.switched(toTerminal)
	h.untilShown("resume " + id)
	h.machine.Apply(state.Event{Target: "default", Pane: h.pane("pane_id"), Name: "SessionStart", ClaudeSessionID: id})
	h.switched(toConversation)
	h.connect()
	running, err := exec.Command("ps", "-axww", "-o", "command=").Output()
	if err != nil {
		t.Fatal(err)
	}
	want := " --socket " + h.mark().Socket + " --id " + id + " --folder " + h.folder + " --model opus --mode bypassPermissions --effort high --after "
	if !strings.Contains(string(running), want) {
		t.Errorf("no program runs with%s", want)
	}
}

func TestWhatWasChosenForCodexSurvivesAVisitWithoutAMessage(t *testing.T) {
	t.Parallel()
	for name, meanwhile := range map[string]func(*viewHost){
		"as it is": func(*viewHost) {},
		"with a new agent": func(h *viewHost) {
			h.listed()
			h.newAgent()
			h.listed()
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newViewHost(t)
			id := talked(h.converse("codex", conversation.Start{Model: "codex-small", Mode: "never/danger-full-access"})).Now().ID
			a := h.connect()
			a.Tell(conversation.FromApp{T: "effort", Value: "low"})
			a.Tell(conversation.FromApp{T: "mode", Value: "plan"})
			a.Until("both", func() bool { return a.State.Effort == "low" && a.State.Mode == "plan" })
			h.switched(toTerminal)
			h.untilShown("resume " + id)
			meanwhile(h)
			h.switched(stopForAConversation)
			if now := h.connect().Now(); now.ID != id || now.Model != "codex-small" || now.Effort != "low" || now.Mode != "plan" {
				t.Errorf("started %+v", now.Start)
			}
		})
	}
}

func TestAnotherClaudeInTheTerminalIsLeftAlone(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	id := talked(h.converse("claude", conversation.Start{Mode: "bypassPermissions"})).Now().ID
	h.switched(toTerminal)
	h.untilShown("resume " + id)
	h.tmux("send-keys", "-t", "=s:", "C-d")
	conversationtest.Eventually(t, "the shell", func() bool { return h.pane("pane_current_command") == "bash" })
	h.tmux("send-keys", "-t", "=s:", "claude", "Enter")
	h.untilShown("\n--added-by-the-user\n")

	for _, body := range []string{toConversation, stopForAConversation} {
		h.refused(body, http.StatusConflict, unknownConversation)
	}
	if runs := h.pane("pane_current_command"); runs != "claude" {
		t.Errorf("the pane runs %s", runs)
	}
}

func TestAnotherCodexInTheTerminalIsLeftAlone(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	h.tmux("new-session", "-d", "-s", "s", "-x", "300", "-c", h.folder)
	runs := func(command string) {
		t.Helper()
		conversationtest.Eventually(t, command, func() bool { return h.pane("pane_current_command") == command })
	}
	h.tmux("send-keys", "-t", "=s:", "codex resume first", "Enter")
	runs("codex")
	h.machine.Apply(state.Event{Target: "default", Pane: h.pane("pane_id"), Name: "Stop", ClaudeSessionID: "first"})
	if !h.listed().CanConverse {
		t.Error("the first cannot converse")
	}
	h.tmux("send-keys", "-t", "=s:", "C-d")
	runs("bash")
	h.listed()
	h.tmux("send-keys", "-t", "=s:", "codex resume second", "Enter")
	runs("codex")
	if got := h.listed(); got.CanConverse || got.State != shared.StateDone {
		t.Errorf("listed %+v", got)
	}
	for _, body := range []string{toConversation, stopForAConversation} {
		h.refused(body, http.StatusConflict, unknownConversation)
	}
	runs("codex")
}

// newAgent takes the place of the agent, as after an update.
func (h *viewHost) newAgent() {
	h.machine = state.New(nil)
	h.watcher = conversation.NewWatcher(h.machine)
	h.serve()
}

// inTerminal makes s a terminal in which a shell runs this.
func (h *viewHost) inTerminal(command string) {
	h.t.Helper()
	h.tmux("new-session", "-d", "-s", "s", "-x", "300", "-c", h.folder)
	h.types(command)
}

// types runs a command in the shell of s, and waits for the program.
func (h *viewHost) types(command string) {
	h.t.Helper()
	h.tmux("send-keys", "-t", "=s:", command, "Enter")
	h.untilRuns(strings.Fields(command)[0])
}

func (h *viewHost) quits() {
	h.t.Helper()
	h.tmux("send-keys", "-t", "=s:", "C-d")
	h.untilRuns("bash")
}

func (h *viewHost) untilRuns(program string) {
	h.t.Helper()
	conversationtest.Eventually(h.t, program, func() bool { return h.pane("pane_current_command") == program })
}

func (h *viewHost) hears(e state.Event) {
	h.t.Helper()
	e.Target, e.Pane = "default", h.pane("pane_id")
	h.machine.Apply(e)
}

func TestATerminalIsStillKnownToANewAgent(t *testing.T) {
	t.Parallel()
	for program, want := range map[string]state.Known{
		"claude": {ID: "one", Mode: "acceptEdits", Model: "opus[1m]", Effort: "max", Heard: true},
		"codex":  {ID: "one", Mode: "default", Model: "codex-big", Heard: true},
	} {
		t.Run(program, func(t *testing.T) {
			t.Parallel()
			h := newViewHost(t)
			h.inTerminal(program)
			h.hears(state.Event{Name: "SessionStart", ClaudeSessionID: "none"})
			h.listed()
			h.hears(state.Event{Name: "Stop", ClaudeSessionID: want.ID, Mode: want.Mode, Model: want.Model, Effort: want.Effort})
			before := h.listed()
			h.newAgent()
			if now := h.listed(); !now.CanConverse || now.Mode != before.Mode || now.State != shared.StateUnknown {
				t.Errorf("listed %+v, was %+v", now, before)
			}
			if got := h.machine.Known("default", h.pane("pane_id")); got != want {
				t.Errorf("known: %+v, want %+v", got, want)
			}
			h.refused(toConversation, http.StatusConflict, "AgentMon does not know whether the agent is working.")
		})
	}
}

func TestWhatIsKnownIsWrittenOnlyWhenItChanges(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	h.inTerminal("claude")
	for i, step := range []struct {
		event  state.Event
		writes int32
	}{
		{state.Event{Name: "SessionStart", ClaudeSessionID: "one"}, 1},
		{state.Event{Name: "UserPromptSubmit", ClaudeSessionID: "one", Mode: "plan"}, 2},
		{state.Event{Name: "PreToolUse", ClaudeSessionID: "one", Mode: "plan"}, 2},
		{state.Event{Name: "Stop", ClaudeSessionID: "one"}, 2},
		{state.Event{Name: "SessionEnd", ClaudeSessionID: "one"}, 3},
	} {
		h.hears(step.event)
		h.listed()
		h.listed()
		if got := h.remembered.Load(); got != step.writes {
			t.Errorf("%d: written %d times, want %d", i, got, step.writes)
		}
	}
	if left := h.tmux("show-options", "-p", "-t", "=s:"); left != "" {
		t.Errorf("left on the pane: %s", left)
	}
}

func TestANewAgentDoesNotTakeOneProgramForAnother(t *testing.T) {
	t.Parallel()
	for first, second := range map[string]string{"claude": "claude", "codex": "codex", "claude ": "codex"} {
		t.Run(first+" then "+second, func(t *testing.T) {
			t.Parallel()
			h := newViewHost(t)
			h.inTerminal(first)
			h.hears(state.Event{Name: "Stop", ClaudeSessionID: "one"})
			if !h.listed().CanConverse {
				t.Error("the first cannot converse")
			}
			h.newAgent()
			h.quits()
			h.types(second)
			for range 2 {
				if h.listed().CanConverse {
					t.Errorf("the second is taken for the first")
				}
			}
			h.refused(stopForAConversation, http.StatusConflict, unknownConversation)
		})
	}
}

func TestAProgramThatTookThePlaceOfAnotherIsNotStopped(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	h.inTerminal("codex")
	h.hears(state.Event{Name: "Stop", ClaudeSessionID: "one"})
	h.listed()
	h.quits()
	h.types("codex")
	for _, body := range []string{toConversation, stopForAConversation} {
		h.refused(body, http.StatusConflict, unknownConversation)
	}
	if now := h.listed(); now.CanConverse || now.WhyNot != unknownConversation {
		t.Errorf("listed %+v", now)
	}
	if left := h.tmux("show-options", "-pqv", "-t", "=s:", "@agentmon_known"); left != "" {
		t.Errorf("left on the pane: %s", left)
	}
	h.hears(state.Event{Name: "Stop", ClaudeSessionID: "two"})
	if !h.listed().CanConverse {
		t.Error("it cannot converse after a message")
	}
}

func TestAProgramThatTookThePlaceOfAnotherIsOpenedAsItself(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	h.inTerminal("codex")
	h.hears(state.Event{Name: "Stop", ClaudeSessionID: "one"})
	h.listed()
	h.quits()
	h.types("codex")
	h.hears(state.Event{Name: "Stop", ClaudeSessionID: "two"})
	h.switched(toConversation)
	if id := conversationtest.Connect(t, h.mark().Socket).Now().ID; id != "two" {
		t.Errorf("it opens %q", id)
	}
}

func TestAnEventBeforeTheFirstListingDoesNotReplaceWhatWasKnown(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	h.inTerminal("claude")
	h.hears(state.Event{Name: "Stop", ClaudeSessionID: "one", Mode: "acceptEdits", Model: "opus"})
	h.listed()
	for range 2 {
		h.newAgent()
		h.hears(state.Event{Name: "Notification", ClaudeSessionID: "one"})
		if now := h.listed(); !now.CanConverse || now.Mode != "Edits freely" {
			t.Errorf("listed %+v", now)
		}
	}
	h.newAgent()
	h.hears(state.Event{Name: "SessionStart", ClaudeSessionID: "two"})
	if now := h.listed(); !now.CanConverse || now.Mode != "" {
		t.Errorf("another conversation is listed as %+v", now)
	}
}

func TestWhatIsKnownOutlivesAFailedReading(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	h.inTerminal("claude")
	h.hears(state.Event{Name: "Stop", ClaudeSessionID: "one"})
	h.listed()
	h.newAgent()
	h.noTerminals.Store(true)
	h.listed()
	h.noTerminals.Store(false)
	if !h.listed().CanConverse {
		t.Error("it cannot converse")
	}
}

func TestWhatIsKnownGoesWithTheTerminal(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	id := talked(h.converse("claude", conversation.Start{Mode: "plan"})).Now().ID
	h.switched(toTerminal)
	h.untilShown("resume " + id)
	h.hears(state.Event{Name: "SessionStart", ClaudeSessionID: id})
	h.listed()
	h.newAgent()
	if !h.listed().CanConverse {
		t.Error("it cannot converse")
	}
	h.switched(stopForAConversation)
	if now := h.connect().Now(); now.ID != id || now.Mode != "plan" {
		t.Errorf("started %+v", now.Start)
	}
	h.listed()
	if left := h.tmux("show-options", "-pqv", "-t", "=s:", "@agentmon_known"); left != "" {
		t.Errorf("left on the pane: %s", left)
	}
}

func TestNothingIsReportedAfterTheSwitch(t *testing.T) {
	t.Parallel()
	for body, kept := range map[string]string{toTerminal: "1", toConversation: ""} {
		t.Run(body, func(t *testing.T) {
			t.Parallel()
			h := newViewHost(t)
			switched, left := make(chan struct{}), make(chan struct{})
			h.converseWith(func(conn *websocket.Conn) {
				say := func(status string) {
					conn.WriteJSON(map[string]string{"t": "state", "id": "1", "status": status})
				}
				say(conversation.StatusIdle)
				read := make(chan error, 1)
				go func() {
					_, _, err := conn.ReadMessage()
					read <- err
				}()
				select {
				case err := <-read:
					if err == nil {
						hasQuit(conn, h.folder)
						return
					}
				case <-switched:
					say(conversation.StatusEnded)
					<-read
				}
				close(left)
			})
			conversationtest.Eventually(t, "the state", func() bool { return h.listed().State == shared.StateIdle })
			h.switched(body)
			before := h.machine.Snapshot("")
			close(switched)
			select {
			case <-left:
			case <-time.After(5 * time.Second):
				t.Error("the old conversation is still watched")
			}
			if now := h.machine.Snapshot(""); len(before) != 0 || len(now) != 0 {
				t.Errorf("the state was %+v, is %+v", before, now)
			}
			h.listed()
			if got := h.machine.Known("default", h.pane("pane_id")); got.ID != kept {
				t.Errorf("known: %+v, want %q", got, kept)
			}
		})
	}
}

func TestCodexComesStraightBackOnlyWithStop(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	id := talked(h.converse("codex", conversation.Start{})).Now().ID
	h.switched(toTerminal)
	h.untilShown("resume " + id)
	h.refused(toConversation, http.StatusConflict, "AgentMon does not know whether the agent is working.")
	h.switched(stopForAConversation)
	if now := h.connect().Now(); now.ID != id {
		t.Errorf("the id is %s, want %s", now.ID, id)
	}
}

func TestATerminalWithoutAMessageBecomesAConversation(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	h.tmux("new-session", "-d", "-s", "s", "-c", h.folder)
	h.tmux("send-keys", "-t", "=s:", "claude", "Enter")
	conversationtest.Eventually(t, "claude", func() bool { return h.pane("pane_current_command") == "claude" })
	id := conversation.NewID()
	h.machine.Apply(state.Event{Target: "default", Pane: h.pane("pane_id"), Name: "SessionStart", ClaudeSessionID: id})
	h.switched(toConversation)
	if now := talked(h.connect()).Now(); now.ID != id {
		t.Errorf("the id is %s, want %s", now.ID, id)
	}
}

func TestACodexConversationThatDoesNotOpenKeepsItsID(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	mark := tmux.Mark{Agent: "codex", Socket: filepath.Join(h.conversations.Sockets, "1.sock")}
	command := conversation.PaneCommand(h.conversations.Program, mark, conversation.Start{ID: "gone", Folder: h.folder}, nil)
	if err := tmux.CreateConversation(context.Background(), h.run, h.target.SocketName, "s", h.home, command, mark); err != nil {
		t.Fatal(err)
	}
	for _, view := range []string{toConversation, toTerminal} {
		a := conversationtest.Connect(t, h.mark().Socket)
		a.Until("the failure", func() bool { return a.State.EndedBecause == "no rollout found for thread id gone" })
		h.switched(view)
	}
	h.untilShown("codex, in " + h.folder + ":\nresume gone\n")
}

func TestTerminalsThatStayTerminals(t *testing.T) {
	t.Parallel()
	const busy = "The agent is working or waiting for an answer."
	for name, c := range map[string]struct {
		event   string
		split   bool
		plain   bool
		missing bool
		reason  string
	}{
		"no known id":      {reason: unknownConversation},
		"working":          {event: "UserPromptSubmit", reason: busy},
		"waiting":          {event: "PermissionRequest", reason: busy},
		"only a shell":     {event: "Stop", plain: true, reason: "Neither Claude nor Codex runs here"},
		"two panes":        {event: "Stop", split: true, reason: "Not with more than one pane"},
		"no longer a host": {event: "Stop", missing: true, reason: "Claude was not found on this server"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newViewHost(t)
			if c.missing {
				h.conversations.Found = func() []string { return []string{"codex"} }
				h.serve()
			}
			h.tmux("new-session", "-d", "-s", "s", "-c", h.folder)
			if !c.plain {
				h.tmux("send-keys", "-t", "=s:", "claude", "Enter")
				conversationtest.Eventually(t, "claude", func() bool { return h.pane("pane_current_command") == "claude" })
			}
			if c.event != "" {
				h.machine.Apply(state.Event{Target: "default", Pane: h.pane("pane_id"), Name: c.event, ClaudeSessionID: "one"})
			}
			if c.split {
				h.tmux("split-window", "-t", "=s:", "sleep 600")
				h.tmux("select-pane", "-t", h.tmux("list-panes", "-t", "=s:", "-f", "#{==:#{pane_index},0}", "-F", "#{pane_id}"))
			}
			h.refused(toConversation, http.StatusConflict, c.reason)
			h.switched(toTerminal)
			if h.respawns.Load() != 0 {
				t.Error("a terminal was replaced by a terminal")
			}
		})
	}
}

func TestAWorkingTerminalCanBeStopped(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	id := talked(h.converse("claude", conversation.Start{})).Now().ID
	h.switched(toTerminal)
	h.untilShown("resume " + id)
	h.machine.Apply(state.Event{Target: "default", Pane: h.pane("pane_id"), Name: "UserPromptSubmit", ClaudeSessionID: id})
	h.switched(stopForAConversation)
	if now := h.connect().Now(); now.ID != id {
		t.Errorf("started %+v", now.Start)
	}
}

func TestTheIDOfAnAgentThatClaudeRanIsNotUsed(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	id := talked(h.converse("claude", conversation.Start{})).Now().ID
	h.switched(toTerminal)
	h.untilShown("resume " + id)
	for _, event := range []state.Event{{Name: "Stop", ClaudeSessionID: id}, {Name: "PreToolUse", ClaudeSessionID: "another"}, {Name: "Stop", ClaudeSessionID: "another"}} {
		event.Target, event.Pane = "default", h.pane("pane_id")
		h.machine.Apply(event)
	}
	for _, body := range []string{toConversation, stopForAConversation} {
		h.refused(body, http.StatusConflict, unknownConversation)
	}
	if runs := h.pane("pane_current_command"); runs != "claude" {
		t.Errorf("the pane runs %s", runs)
	}
}

func TestATerminalStaysWhenClaudesHistoriesCannotBeRead(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	id := talked(h.converse("claude", conversation.Start{})).Now().ID
	h.switched(toTerminal)
	h.untilShown("resume " + id)
	h.machine.Apply(state.Event{Target: "default", Pane: h.pane("pane_id"), Name: "Stop", ClaudeSessionID: id})
	projects := filepath.Join(h.conversations.ClaudeHome, "projects")
	if err := os.Rename(projects, projects+"-before"); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(projects, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	h.refused(toConversation, http.StatusConflict, unknownConversation)
	if runs := h.pane("pane_current_command"); runs != "claude" {
		t.Errorf("the pane runs %s", runs)
	}
}

func TestViewRequestsThatMakeNoSense(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	h.tmux("new-session", "-d", "-s", "s")
	for body, want := range map[string]struct {
		code   int
		reason string
	}{
		`{`:                               {400, "invalid request body"},
		`{"view":"terminal"}`:             {400, "name is required"},
		`{"name":"s","view":"other"}`:     {400, "view must be conversation or terminal"},
		`{"name":"ss","view":"terminal"}`: {404, "no such session"},
	} {
		h.refused(body, want.code, want.reason)
	}
	rr := httptest.NewRecorder()
	h.view.ServeHTTP(rr, httptest.NewRequest(http.MethodPost, "/sessions/view?target=none", strings.NewReader(toTerminal)))
	if rr.Code != http.StatusNotFound || strings.TrimSpace(rr.Body.String()) != `{"error":"unknown target"}` {
		t.Errorf("an unknown target gives %d %s", rr.Code, rr.Body)
	}
}

func TestAConversationThatDoesNotAnswer(t *testing.T) {
	was := quitTimeout
	quitTimeout = 100 * time.Millisecond
	t.Cleanup(func() { quitTimeout = was })
	h := newViewHost(t)
	h.pretend(func(*websocket.Conn) {})
	h.refused(toTerminal, http.StatusBadGateway, "The conversation does not answer.")
}

func TestASwitchGoesOnWithoutTheClient(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	ctx, leave := context.WithCancel(t.Context())
	h.pretend(func(conn *websocket.Conn) {
		leave()
		time.Sleep(50 * time.Millisecond)
		hasQuit(conn, h.folder)
	})
	h.ask(ctx, toTerminal)
	h.untilShown("claude, IS_SANDBOX=, in " + h.folder + ":\n--resume 1\n")
}

func TestTwoSwitchesAtOnce(t *testing.T) {
	t.Parallel()
	h := newViewHost(t)
	asked, second := make(chan struct{}, 2), make(chan struct{})
	h.pretend(func(conn *websocket.Conn) {
		asked <- struct{}{}
		select {
		case <-second:
		case <-time.After(time.Second):
		}
		hasQuit(conn, h.folder)
	})
	first := make(chan int)
	go func() {
		code, _ := h.ask(context.Background(), toTerminal)
		first <- code
	}()
	<-asked
	go func() {
		defer close(second)
		if code, answer := h.ask(context.Background(), toConversation); code != http.StatusConflict {
			t.Errorf("the second is answered %d %s", code, answer)
		}
	}()
	if code := <-first; code != http.StatusOK {
		t.Errorf("the first is answered %d", code)
	}
	<-second
	h.untilShown("--resume 1")
	if n := h.respawns.Load(); n != 1 || h.mark() != (tmux.Mark{}) {
		t.Errorf("the pane was replaced %d times", n)
	}
}

func TestWhichTerminalsCanConverse(t *testing.T) {
	claude := func() shared.Session {
		return shared.Session{Name: "s", Windows: []shared.Window{{Panes: []shared.Pane{{ID: "%1", Command: "claude"}}}}}
	}
	for name, c := range map[string]struct {
		change func(*shared.Session)
		events []state.Event
		found  []string
		kept   bool
		want   bool
		mode   string
		why    string
	}{
		"claude":               {events: []state.Event{{Mode: "acceptEdits"}}, want: true, mode: "Edits freely"},
		"claude, mode unknown": {events: []state.Event{{}}, want: true},
		"claude, working":      {events: []state.Event{{Name: "UserPromptSubmit", Mode: "default"}}, want: true, mode: "Asks first"},
		"codex":                {change: func(s *shared.Session) { s.Windows[0].Panes[0].Command = "codex" }, events: []state.Event{{Mode: "default"}}, want: true},
		"not known":            {why: "Send a message first"},
		"claude, no hook yet":  {kept: true, why: "Send a message first"},
		"claude, started":      {kept: true, events: []state.Event{{Name: "SessionStart"}}, want: true, mode: "Plans only"},
		"claude, state unsaid": {kept: true, events: []state.Event{{Name: "SubagentStop"}}, why: "Send a message first"},
		"codex, no hook yet":   {kept: true, change: func(s *shared.Session) { s.Windows[0].Panes[0].Command = "codex" }, want: true},
		"known without an id":  {events: []state.Event{{ClaudeSessionID: "-"}}, why: "Send a message first"},
		"has ended":            {events: []state.Event{{}, {Name: "SessionEnd"}}, why: "Send a message first"},
		"not on this host":     {events: []state.Event{{}}, found: []string{"codex"}, why: "Claude was not found on this server"},
		"not here, not known":  {found: []string{"claude"}, change: func(s *shared.Session) { s.Windows[0].Panes[0].Command = "codex" }, why: "Codex was not found on this server"},
		"two panes, not known": {change: func(s *shared.Session) { s.Windows[0].Panes = append(s.Windows[0].Panes, shared.Pane{ID: "%2"}) }, why: "Not with more than one pane"},
		"a shell":              {change: func(s *shared.Session) { s.Windows[0].Panes[0].Command = "bash" }, events: []state.Event{{}}, why: "Neither Claude nor Codex runs here"},
		"another program":      {change: func(s *shared.Session) { s.Windows[0].Panes[0].Command = "claude-x" }, events: []state.Event{{}}, why: "Neither Claude nor Codex runs here"},
		"two panes":            {change: func(s *shared.Session) { s.Windows[0].Panes = append(s.Windows[0].Panes, shared.Pane{ID: "%2"}) }, events: []state.Event{{}}, why: "Not with more than one pane"},
		"two windows": {change: func(s *shared.Session) {
			s.Windows = append(s.Windows, shared.Window{Panes: []shared.Pane{{ID: "%2"}}})
		}, events: []state.Event{{}}, why: "Not with more than one pane"},
		"already a conversation": {change: func(s *shared.Session) { s.Windows[0].Panes[0].Conversation = "claude" }, events: []state.Event{{}}, why: "Neither Claude nor Codex runs here"},
		"beside a conversation": {change: func(s *shared.Session) {
			s.Windows[0].Panes = append(s.Windows[0].Panes, shared.Pane{ID: "%2", Conversation: "claude"})
		}, events: []state.Event{{}}, why: "Not with more than one pane"},
	} {
		t.Run(name, func(t *testing.T) {
			session, m := claude(), state.New(nil)
			if c.change != nil {
				c.change(&session)
			}
			if c.kept {
				m.Keep("default", "%1", state.Known{ID: "one", Mode: "plan", Model: "opus"})
			}
			for _, event := range c.events {
				event.Target, event.Pane = "default", "%1"
				if event.Name == "" {
					event.Name = "Stop"
				}
				if event.ClaudeSessionID == "" {
					event.ClaudeSessionID = "one"
				}
				event.ClaudeSessionID = strings.Trim(event.ClaudeSessionID, "-")
				m.Apply(event)
			}
			found := c.found
			if found == nil {
				found = []string{"claude", "codex"}
			}
			sessions := []shared.Session{session}
			stampState(m, "default", sessions, Conversations{Found: func() []string { return found }})
			if got := sessions[0]; got.CanConverse != c.want || got.Mode != c.mode {
				t.Errorf("can converse: %v in %q, want %v in %q", got.CanConverse, got.Mode, c.want, c.mode)
			}
			if got := sessions[0].WhyNot; got != c.why {
				t.Errorf("why not: %q, want %q", got, c.why)
			}
		})
	}
}
