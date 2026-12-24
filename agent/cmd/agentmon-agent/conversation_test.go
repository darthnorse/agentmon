package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
	"agentmon/shared"
)

func TestMain(m *testing.M) { conversationtest.Main(m) }

// pane runs the subcommand in a tmux server of its own.
type pane struct {
	t                    *testing.T
	server, home, socket string
}

// inPane finds claude and codex only in the folder programs. The shell around
// the program is interactive, as it will be for real.
func inPane(t *testing.T, programs string, args ...string) *pane {
	t.Helper()
	return inPaneWithHome(t, newHome(t), programs, args...)
}

func newHome(t *testing.T) string {
	t.Helper()
	home, err := os.MkdirTemp("/tmp", "agentmon-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(home) })
	if home, err = filepath.EvalSymlinks(home); err != nil {
		t.Fatal(err)
	}
	return home
}

func inPaneWithHome(t *testing.T, home, programs string, args ...string) *pane {
	t.Helper()
	if _, err := exec.LookPath("tmux"); err != nil {
		t.Skip("tmux not installed")
	}
	agent, err := conversationtest.Agent()
	if err != nil {
		t.Fatal(err)
	}
	p := &pane{t: t, server: filepath.Base(home), home: home, socket: filepath.Join(home, "sockets", "1.sock")}

	command := fmt.Sprintf("%s conversation --socket %s %s", agent, p.socket, strings.Join(args, " "))
	start := p.command("-f", "/dev/null", "new-session", "-d", "-s", "s", "-x", "200", "-y", "50", "-c", home,
		fmt.Sprintf("bash -ic '%s'", command))
	start.Env = []string{
		"TMUX_TMPDIR=" + home, "HOME=" + home, "PATH=" + programs + ":/usr/bin:/bin", "SHELL=/bin/sh", "TERM=xterm", "LANG=en_US.UTF-8",
		"BASH_SILENCE_DEPRECATION_WARNING=1",
	}
	if out, err := start.CombinedOutput(); err != nil {
		t.Fatalf("tmux: %v\n%s", err, out)
	}
	t.Cleanup(func() {
		running := p.processes()
		p.command("kill-server").Run()
		p.untilGone(running)
	})
	return p
}

func standIn() string { return filepath.Dir(conversationtest.Claude) }

func (p *pane) command(args ...string) *exec.Cmd {
	cmd := exec.Command("tmux", append([]string{"-L", p.server}, args...)...)
	cmd.Env = append(os.Environ(), "TMUX_TMPDIR="+p.home)
	return cmd
}

func (p *pane) tmux(args ...string) string {
	p.t.Helper()
	out, err := p.command(args...).CombinedOutput()
	if err != nil {
		p.t.Fatalf("tmux %v: %v\n%s", args, err, out)
	}
	return string(out)
}

func (p *pane) connect() *conversationtest.App {
	p.t.Helper()
	a := conversationtest.Connect(p.t, p.socket)
	a.Folder = p.home
	return a
}

func (p *pane) started() *conversationtest.App {
	p.t.Helper()
	a := p.connect()
	a.Until("the start", func() bool { return len(a.State.Models) > 0 })
	return a
}

func (p *pane) shown() string { return p.tmux("capture-pane", "-p", "-S", "-") }

func (p *pane) untilShown(text string) {
	p.t.Helper()
	conversationtest.Eventually(p.t, text+" in the pane", func() bool { return strings.Contains(p.shown(), text) })
}

// processes are those that run in the pane or were started from there, as
// commands by process id.
func (p *pane) processes() map[int]string {
	first, err := p.command("display-message", "-p", "-t", "s", "#{pane_pid}").Output()
	if err != nil {
		return nil
	}
	list, err := exec.Command("ps", "-axo", "pid=,ppid=,command=").Output()
	if err != nil {
		p.t.Error(err)
	}
	var root int
	fmt.Sscan(string(first), &root)
	found := map[int]string{}
	for more := true; more; {
		more = false
		for line := range strings.Lines(string(list)) {
			var pid, parent int
			fmt.Sscan(line, &pid, &parent)
			if (pid == root || found[parent] != "") && found[pid] == "" {
				found[pid], more = strings.Join(strings.Fields(line)[2:], " "), true
			}
		}
	}
	return found
}

// process waits for one whose command has this text.
func (p *pane) process(text string) (pid int) {
	p.t.Helper()
	conversationtest.Eventually(p.t, "the process "+text, func() bool {
		for id, command := range p.processes() {
			if strings.Contains(command, text) {
				pid = id
			}
		}
		return pid != 0
	})
	return pid
}

func (p *pane) untilGone(processes map[int]string) {
	p.t.Helper()
	for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		left := []string{}
		for pid, command := range processes {
			if syscall.Kill(pid, 0) == nil {
				left = append(left, command)
			}
		}
		if len(left) == 0 {
			return
		}
		if time.Now().After(deadline) {
			p.t.Fatalf("still running after 10 s: %s", strings.Join(left, "\n"))
		}
	}
}

func (p *pane) quit(a *conversationtest.App) {
	p.t.Helper()
	a.Tell(conversation.FromApp{T: "quit"})
	now := a.Now()
	id := ""
	if len(a.Shown()) > 0 {
		id = now.ID
	}
	answer := fmt.Sprintf(`{"t":"quit","id":%q,"folder":%q,"model":%q,"mode":%q}`, id, now.Folder, now.Model, now.Mode)
	a.Until("the answer "+answer, func() bool { return strings.Contains(a.Received.String(), answer) })
}

func (p *pane) checkNoSocket() {
	p.t.Helper()
	if _, err := os.Stat(p.socket); !os.IsNotExist(err) {
		p.t.Errorf("the socket is still there: %v", err)
	}
}

func TestThePaneIsAPlainRecord(t *testing.T) {
	t.Parallel()
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			t.Parallel()
			p := inPane(t, standIn(), "--agent", agent)
			a := p.started()
			a.Say("hello")
			p.untilShown("\nYou wrote: hello\n")
			a.Say("command")
			id, request := a.Request()
			p.untilShown("\n" + request.Title + "\n" + request.Command + "\n")
			a.Answer(id, "allow")
			a.Until("the end", func() bool { return a.State.Turns == 2 })

			shown := p.shown()
			if first, _, _ := strings.Cut(shown, "\n"); first != "Open this conversation in the AgentMon app to read and answer it. Typing here does nothing." {
				t.Errorf("the first line is %q", first)
			}
			if n := strings.Count(shown, "You wrote: hello"); n != 1 {
				t.Errorf("the reply is there %d times:\n%s", n, shown)
			}
		})
	}
}

func TestTypingDoesNothing(t *testing.T) {
	t.Parallel()
	p := inPane(t, standIn(), "--agent", "claude")
	a := p.started()
	program := p.process("agentmon-agent conversation")
	p.tmux("send-keys", "-t", "s", "C-c", "C-z", "C-\\", "typed", "Enter", "C-d", "C-s", "C-o")
	for _, signal := range []syscall.Signal{syscall.SIGINT, syscall.SIGQUIT, syscall.SIGTSTP} {
		if err := syscall.Kill(program, signal); err != nil {
			t.Fatal(err)
		}
	}
	a.Say("hello")
	p.untilShown("You wrote: hello")
	if shown := p.shown(); strings.Contains(shown, "typed") || strings.Contains(shown, "^") {
		t.Errorf("typing is shown:\n%s", shown)
	}
}

func TestKillingTheSessionLeavesNothing(t *testing.T) {
	t.Parallel()
	for _, agent := range []string{"claude", "codex"} {
		t.Run(agent, func(t *testing.T) {
			t.Parallel()
			p := inPane(t, standIn(), "--agent", agent)
			p.started().Say("runs")
			p.process("sleep 600")
			running := p.processes()
			p.tmux("kill-session", "-t", "s")
			p.untilGone(running)
			p.checkNoSocket()
		})
	}
	t.Run("while Codex hangs at its start", func(t *testing.T) {
		t.Parallel()
		programs := t.TempDir()
		hangs := "#!/bin/sh\ntrap '' TERM\nwhile :; do sleep 1; done\n"
		if err := os.WriteFile(filepath.Join(programs, "codex"), []byte(hangs), 0o755); err != nil {
			t.Fatal(err)
		}
		p := inPane(t, programs, "--agent", "codex")
		p.connect()
		p.process("sleep 1")
		running := p.processes()
		p.tmux("kill-session", "-t", "s")
		p.untilGone(running)
		p.checkNoSocket()
	})
}

func TestTerminatingTheProgramLeavesNothing(t *testing.T) {
	t.Parallel()
	p := inPane(t, standIn(), "--agent", "claude")
	p.started().Say("runs")
	p.process("sleep 600")
	running := p.processes()
	syscall.Kill(p.process("agentmon-agent conversation"), syscall.SIGTERM)
	p.untilGone(running)
	p.checkNoSocket()
}

func TestThePaneCanBeReplacedAfterQuit(t *testing.T) {
	t.Parallel()
	p := inPane(t, standIn(), "--agent", "claude", "--model", "opus", "--mode", "plan")
	a := p.started()
	program, claude := p.process("agentmon-agent conversation"), p.process("claude -p")
	running := p.processes()
	where := p.tmux("list-panes", "-a", "-F", "#{session_id} #{session_name} #{pane_id}")

	p.quit(a)
	p.untilGone(map[int]string{claude: "claude"})
	if err := syscall.Kill(program, 0); err != nil {
		t.Errorf("the program has not stayed: %v", err)
	}

	p.tmux("respawn-pane", "-k", "-t", "s", "exec sleep 601")
	p.untilGone(running)
	p.process("sleep 601")
	if now := p.tmux("list-panes", "-a", "-F", "#{session_id} #{session_name} #{pane_id}"); now != where {
		t.Errorf("the pane is %s, was %s", now, where)
	}
	p.checkNoSocket()
}

func TestThePaneStaysAfterACrash(t *testing.T) {
	t.Parallel()
	p := inPane(t, standIn(), "--agent", "claude")
	a := p.started()
	a.Say("hello")
	a.Until("the reply", func() bool { return a.State.Turns == 1 })
	before := a.Now()
	a.Say("crash")
	a.Until("the end", func() bool { return a.State.Status == "ended" })
	p.untilShown("Claude ended: Fatal error: out of memory")

	a.Tell(conversation.FromApp{T: "restart"})
	a.Until("the new start", func() bool { return a.State.Status == "idle" })
	p.process("--resume " + before.ID)
	again := p.connect()
	if got := again.Now(); got.ID != before.ID || got.Folder != before.Folder {
		t.Errorf("resumed %s in %s, was %s in %s", got.ID, got.Folder, before.ID, before.Folder)
	}
	again.Check("user hello", "text You wrote: hello", "user crash", "text The build needs a moment, ",
		"notice Claude ended: Fatal error: out of memory (offers restart)")
	if shown := p.shown(); strings.Count(shown, "You wrote: hello") != 1 {
		t.Errorf("the history was printed again:\n%s", shown)
	}
}

func TestResumeInAnotherPane(t *testing.T) {
	t.Parallel()
	first := inPane(t, standIn(), "--agent", "claude")
	a := first.started()
	a.Say("hello")
	a.Until("the reply", func() bool { return a.State.Turns == 1 })
	before := a.Now()
	first.quit(a)

	home := newHome(t)
	if err := os.Symlink(filepath.Join(first.home, ".claude"), filepath.Join(home, ".claude")); err != nil {
		t.Fatal(err)
	}
	second := inPaneWithHome(t, home, standIn(), "--agent", "claude", "--id", before.ID, "--folder", before.Folder)
	b := second.started()
	b.Check("user hello", "text You wrote: hello")
	second.untilShown("> hello\nYou wrote: hello\n")
}

func TestTheStartWaitsForOtherProcesses(t *testing.T) {
	t.Parallel()
	for _, ends := range []bool{true, false} {
		t.Run(fmt.Sprintf("that end %v", ends), func(t *testing.T) {
			t.Parallel()
			other := exec.Command("sleep", "600")
			if err := other.Start(); err != nil {
				t.Fatal(err)
			}
			began := time.Now()
			gone := make(chan struct{})
			go func() { other.Wait(); close(gone) }()
			t.Cleanup(func() { other.Process.Kill(); <-gone })

			p := inPane(t, standIn(), "--agent", "claude", "--after", fmt.Sprintf("%d,%d", other.Process.Pid, other.Process.Pid))
			a := p.connect()
			if ends {
				time.Sleep(300 * time.Millisecond)
				if a.Now().ID != "" {
					t.Error("it did not wait")
				}
				other.Process.Kill()
			}
			a.Until("the start", func() bool { return a.State.ID != "" })
			select {
			case <-gone:
			case <-time.After(time.Second):
				t.Error("the other process still runs")
			}
			if waited := time.Since(began); !ends && waited < 10*time.Second {
				t.Errorf("it waited only %s", waited)
			}
		})
	}
}

func TestAProgramThatIsNotThere(t *testing.T) {
	t.Parallel()
	p := inPane(t, t.TempDir(), "--agent", "claude")
	a := p.connect()
	a.Until("the end", func() bool { return a.State.Status == "ended" })
	if reason := a.Now().EndedBecause; reason != "claude was not found on this host" {
		t.Errorf("reason = %s", reason)
	}
	p.untilShown("\nclaude was not found on this host\n")
	a.Tell(conversation.FromApp{T: "restart"})
	a.Tell(conversation.FromApp{T: "stop"})
	a.UntilRefused("The agent is not running.")
	if reason := a.Now().EndedBecause; reason != "claude was not found on this host" {
		t.Errorf("reason after a restart = %s", reason)
	}
}

// createdSession lets the agent itself create session s, on a host where no tmux
// runs yet and only the user's profile knows where the programs are. listed asks
// the agent for that session, and view for another view of it.
func createdSession(t *testing.T, request string) (p *pane, listed func() shared.Session, view func(string)) {
	t.Helper()
	tmuxPath, err := exec.LookPath("tmux")
	if err != nil {
		t.Skip("tmux not installed")
	}
	agent, err := conversationtest.Agent()
	if err != nil {
		t.Fatal(err)
	}
	home := newHome(t)
	p = &pane{t: t, server: filepath.Base(home), home: home}
	port, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	address := port.Addr().String()
	port.Close()
	config := filepath.Join(home, "agent.toml")
	for path, text := range map[string]string{
		config: fmt.Sprintf("listen = %q\nserver_id = \"test\"\nhub_token = \"env:TOKEN\"\ndirective_key = \"env:TOKEN\"\n[[targets]]\nlabel = \"default\"\nsocket_name = %q\n",
			address, p.server),
		filepath.Join(home, ".bash_profile"): "PATH=" + standIn() + ":$PATH\necho Welcome\n",
	} {
		if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	programs := t.TempDir()
	if err := os.Symlink(tmuxPath, filepath.Join(programs, "tmux")); err != nil {
		t.Fatal(err)
	}
	running := exec.Command(agent, "--config", config)
	running.Env = []string{"TMUX_TMPDIR=" + home, "HOME=" + home, "PATH=" + programs + ":/usr/bin:/bin", "SHELL=/bin/bash", "LANG=en_US.UTF-8", "TOKEN=secret"}
	var log strings.Builder
	running.Stderr = &log
	if err := running.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		running.Process.Kill()
		running.Wait()
		if t.Failed() {
			t.Logf("the agent's log:\n%s", &log)
		}
		started := p.processes()
		p.command("kill-server").Run()
		p.untilGone(started)
	})

	ask := func(method, path, body string, answer any) error {
		r, err := http.NewRequest(method, "http://"+address+path, strings.NewReader(body))
		if err != nil {
			return err
		}
		r.Header.Set("Authorization", "Bearer secret")
		response, err := http.DefaultClient.Do(r)
		if err != nil {
			return err
		}
		defer response.Body.Close()
		if response.StatusCode != http.StatusOK {
			text, _ := io.ReadAll(response.Body)
			return fmt.Errorf("%s: %s", response.Status, text)
		}
		return json.NewDecoder(response.Body).Decode(answer)
	}
	conversationtest.Eventually(t, "both programs", func() bool {
		var health shared.AgentHealth
		err := ask("GET", "/healthz", "", &health)
		return err == nil && health.Conversations != nil && slices.Equal(*health.Conversations, []string{"claude", "codex"})
	})
	var name shared.CreateSessionResponse
	if err := ask("POST", "/sessions", request, &name); err != nil {
		t.Fatal(err)
	}
	p.socket = strings.TrimSpace(p.tmux("show-options", "-pv", "-t", "s", "@agentmon_socket"))
	listed = func() shared.Session {
		t.Helper()
		var list shared.SessionList
		if err := ask("GET", "/sessions", "", &list); err != nil || len(list.Sessions) != 1 {
			t.Fatalf("sessions = %+v, %v", list, err)
		}
		return list.Sessions[0]
	}
	view = func(view string) {
		t.Helper()
		if err := ask("POST", "/sessions/view", `{"name":"s","view":"`+view+`"}`, &name); err != nil {
			t.Fatal(err)
		}
	}
	return p, listed, view
}

func TestCreatedConversations(t *testing.T) {
	t.Parallel()
	for agent, c := range map[string]struct{ request, options string }{
		"claude": {`{"name":"s","agent":"claude","skipChecks":true}`, " --mode bypassPermissions"},
		"codex":  {`{"name":"s","agent":"codex"}`, ""},
	} {
		t.Run(agent, func(t *testing.T) {
			t.Parallel()
			p, listed, view := createdSession(t, c.request)
			if got := listed().Windows[0].Panes[0].Conversation; got != agent {
				t.Errorf("conversation = %q", got)
			}
			conversationtest.Eventually(t, "the socket", func() bool { _, err := os.Stat(p.socket); return err == nil })
			for path, want := range map[string]os.FileMode{p.socket: 0o600, filepath.Dir(p.socket): 0o700} {
				if info, err := os.Stat(path); err != nil || info.Mode().Perm() != want {
					t.Errorf("%s: %v, %v", path, info.Mode(), err)
				}
			}
			a := p.started()
			if now := a.Now(); now.Agent != agent || now.Folder != p.home || c.options != "" && now.Mode != "bypassPermissions" {
				t.Errorf("started %s in %s, mode %s", now.Agent, now.Folder, now.Mode)
			}
			command := p.processes()[p.process("agentmon-agent conversation")]
			if want := " conversation --agent " + agent + " --socket " + p.socket + " --folder " + p.home + c.options; !strings.HasSuffix(strings.Trim(command, "'"), want) {
				t.Errorf("the program runs as %s, want %s", command, want)
			}
			conversationtest.Eventually(t, "the session to be idle", func() bool { return listed().State == shared.StateIdle })
			a.Say("hello")
			p.untilShown("You wrote: hello")
			conversationtest.Eventually(t, "the session to be done", func() bool { return listed().State == shared.StateDone })

			id := a.Now().ID
			view("terminal")
			p.process("resume " + id)
			if got := listed(); got.Windows[0].Panes[0].Conversation != "" || got.State != shared.StateUnknown {
				t.Errorf("after the switch: %+v", got)
			}
		})
	}
}

func TestConversationArguments(t *testing.T) {
	for want, args := range map[string][]string{
		"--after 0":                       {"--agent", "claude", "--socket", "/tmp/x.sock", "--after", "0"},
		"--after -1":                      {"--agent", "claude", "--socket", "/tmp/x.sock", "--after", "-1"},
		"--agent must be claude or codex": {"--socket", "/tmp/x.sock", "--agent", "other"},
		"--socket is required":            {"--agent", "claude"},
		"--after 12,x":                    {"--agent", "claude", "--socket", "/tmp/x.sock", "--after", "12,x"},
	} {
		if err := conversationMain(args, os.Stdout); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%v gives %v, want %s", args, err, want)
		}
	}
}
