package conversationtest

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// Host is the built agent as a program, with a config and a tmux server of its
// own. No tmux runs until the agent starts one.
type Host struct {
	Folder  string   // empty and with a short path; the tmux server is named after it
	Address string   // of the agent, from FreeAddress
	Env     []string // added to what it has, which is enough for bash and the secret "secret"

	t       *testing.T
	program string
	running *exec.Cmd
	log     strings.Builder
}

func FreeAddress(t *testing.T) string {
	t.Helper()
	port, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer port.Close()
	return port.Addr().String()
}

func (h *Host) Start(t *testing.T) {
	t.Helper()
	tmux, err := exec.LookPath("tmux")
	if err != nil {
		t.Skip("tmux not installed")
	}
	h.t = t
	if h.program, err = Agent(); err != nil {
		t.Fatal(err)
	}
	programs := t.TempDir()
	if err := os.Symlink(tmux, filepath.Join(programs, "tmux")); err != nil {
		t.Fatal(err)
	}
	h.Env = append([]string{
		"TMUX_TMPDIR=" + h.Folder, "HOME=" + h.Folder, "PATH=" + programs + ":/usr/bin:/bin", "SHELL=/bin/bash", "LANG=en_US.UTF-8",
		"HUB_TOKEN=secret", "DIRECTIVE_KEY=secret", "HOOK_TOKEN=secret",
	}, h.Env...)
	config := fmt.Sprintf("listen = %q\nserver_id = \"test\"\nhub_token = \"env:HUB_TOKEN\"\ndirective_key = \"env:DIRECTIVE_KEY\"\nhook_token = \"env:HOOK_TOKEN\"\nsession_dirs = [%q]\n"+
		"[[targets]]\nlabel = \"default\"\nsocket_name = %q\n", h.Address, h.Folder, h.Server())
	if err := os.WriteFile(h.config(), []byte(config), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		h.stop()
		if t.Failed() {
			t.Logf("the agent's log:\n%s", &h.log)
		}
		started := h.Processes("")
		h.command("kill-server").Run()
		UntilGone(t, started)
	})
	h.start()
}

func (h *Host) Server() string { return filepath.Base(h.Folder) }

func (h *Host) config() string { return filepath.Join(h.Folder, "agent.toml") }

func (h *Host) start() {
	h.t.Helper()
	h.running = exec.Command(h.program, "--config", h.config())
	h.running.Env, h.running.Stderr = h.Env, &h.log
	if err := h.running.Start(); err != nil {
		h.t.Fatal(err)
	}
	Eventually(h.t, "the agent", func() bool { return h.Ask("GET", "/healthz", "", new(any)) == nil })
}

func (h *Host) stop() {
	h.running.Process.Kill()
	h.running.Wait()
}

// Restart is what an update of the agent does.
func (h *Host) Restart() {
	h.t.Helper()
	h.stop()
	h.start()
}

// Ask sends the agent a request as the hub would.
func (h *Host) Ask(method, path, body string, answer any) error {
	r, err := http.NewRequest(method, "http://"+h.Address+path, strings.NewReader(body))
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

func (h *Host) command(args ...string) *exec.Cmd {
	cmd := exec.Command("tmux", append([]string{"-L", h.Server()}, args...)...)
	cmd.Env = append(os.Environ(), "TMUX_TMPDIR="+h.Folder)
	return cmd
}

func (h *Host) Tmux(args ...string) string {
	h.t.Helper()
	out, err := h.command(args...).CombinedOutput()
	if err != nil {
		h.t.Fatalf("tmux %v: %v\n%s", args, err, out)
	}
	return strings.TrimSuffix(string(out), "\n")
}

// Hook sends the agent an event as the program in a session's terminal would.
func (h *Host) Hook(session, event, id, mode string) {
	h.t.Helper()
	pane := h.Tmux("display-message", "-p", "-t", "="+session+":", "#{pane_id}")
	cmd := exec.Command(h.program, "hook-test", "--config", h.config(), "--pane", pane, "--event", event, "--session-id", id, "--mode", mode)
	cmd.Env = append(h.Env, "TMUX="+h.Tmux("display-message", "-p", "#{socket_path},#{pid},0"))
	if out, err := cmd.CombinedOutput(); err != nil || !strings.Contains(string(out), "HTTP 204") {
		h.t.Fatalf("hook-test: %v\n%s", err, out)
	}
}

// Processes are those in the panes of a session, or of all if it has no name,
// and what they have started.
func (h *Host) Processes(session string) map[int]string {
	args := []string{"list-panes", "-F", "#{pane_pid}"}
	if session == "" {
		args = append(args, "-a")
	} else {
		args = append(args, "-s", "-t", "="+session+":")
	}
	panes, err := h.command(args...).Output()
	if err != nil {
		return nil
	}
	var roots []int
	for _, field := range strings.Fields(string(panes)) {
		pid, _ := strconv.Atoi(field)
		roots = append(roots, pid)
	}
	return Descendants(h.t, roots...)
}

// Descendants are processes and what they have started, as commands by process id.
func Descendants(t *testing.T, roots ...int) map[int]string {
	t.Helper()
	list, err := exec.Command("ps", "-axo", "pid=,ppid=,command=").Output()
	if err != nil {
		t.Error(err)
	}
	wanted, found := map[int]bool{}, map[int]string{}
	for _, pid := range roots {
		wanted[pid] = true
	}
	for more := true; more; {
		more = false
		for line := range strings.Lines(string(list)) {
			var pid, parent int
			fmt.Sscan(line, &pid, &parent)
			if (wanted[pid] || found[parent] != "") && found[pid] == "" {
				found[pid], more = strings.Join(strings.Fields(line)[2:], " "), true
			}
		}
	}
	return found
}

func UntilGone(t *testing.T, processes map[int]string) {
	t.Helper()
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
			t.Fatalf("still running after 10 s: %s", strings.Join(left, "\n"))
		}
	}
}
