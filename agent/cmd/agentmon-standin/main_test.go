package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"agentmon/agent/internal/conversation/conversationtest"
)

func TestMain(m *testing.M) { conversationtest.Main(m) }

type program struct {
	t      *testing.T
	cmd    *exec.Cmd
	in     io.WriteCloser
	out    *bufio.Reader
	errors strings.Builder
}

// start runs the stand-in in a folder named "work" with its own HOME and log.
func start(t *testing.T, home, name string, args ...string) *program {
	t.Helper()
	folder := filepath.Join(home, "work")
	if err := os.MkdirAll(folder, 0o755); err != nil {
		t.Fatal(err)
	}
	p := &program{t: t, cmd: exec.Command(filepath.Join(filepath.Dir(conversationtest.Claude), name), args...)}
	p.cmd.Dir = folder
	p.cmd.Env = append(p.cmd.Environ(), "HOME="+home, "CLAUDE_CONFIG_DIR=", "CODEX_HOME=", "STANDIN_LOG="+filepath.Join(home, "log"))
	p.cmd.Stderr = &p.errors
	p.in, _ = p.cmd.StdinPipe()
	out, _ := p.cmd.StdoutPipe()
	p.out = bufio.NewReader(out)
	if err := p.cmd.Start(); err != nil {
		t.Fatal(err)
	}
	deadline := time.AfterFunc(20*time.Second, func() { p.cmd.Process.Kill() })
	t.Cleanup(func() {
		p.in.Close()
		p.cmd.Wait()
		deadline.Stop()
	})
	return p
}

func (p *program) write(line string) { io.WriteString(p.in, line+"\n") }

func (p *program) say(id, text string) {
	p.write(fmt.Sprintf(`{"type":"user","uuid":%q,"message":{"role":"user","content":%q}}`, id, text))
}

// until returns the messages up to the first of a type or subtype.
func (p *program) until(kind string) []message {
	p.t.Helper()
	var got []message
	for {
		line, err := p.out.ReadBytes('\n')
		if err != nil {
			p.t.Fatalf("no %s: %v after %v\n%s", kind, err, got, p.errors.String())
		}
		var m message
		if err := json.Unmarshal(line, &m); err != nil {
			p.t.Fatalf("%v: %s", err, line)
		}
		got = append(got, m)
		if m["type"] == kind || m["subtype"] == kind {
			return got
		}
	}
}

// untilRuns waits for a command, of which the messages only tell that it is about
// to run.
func (p *program) untilRuns(command string) {
	p.t.Helper()
	conversationtest.Eventually(p.t, command, func() bool {
		for _, running := range conversationtest.Descendants(p.t, p.cmd.Process.Pid) {
			if strings.Contains(running, command) {
				return true
			}
		}
		return false
	})
}

func last(ms []message) message { return ms[len(ms)-1] }

func read(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

const session = "11111111-1111-4111-8111-111111111111"

func TestClaudeAnswersAndLogs(t *testing.T) {
	home := t.TempDir()
	p := start(t, home, "claude", "-p", "--session-id", session, "--model", "opus", "--replay-user-messages")
	p.say("m1", `say "hi" $session`)

	got := p.until("result")
	var kinds []string
	for _, m := range got {
		kind := fmt.Sprint(m["type"])
		if m["state"] != nil {
			kind += " " + fmt.Sprint(m["state"], m["command_uuid"])
		}
		if m["type"] != "stream_event" {
			kinds = append(kinds, kind)
		}
		if m["session_id"] != session || m["uuid"] == nil {
			t.Errorf("no session or uuid: %v", m)
		}
	}
	if want := []string{"command_lifecycle queuedm1", "command_lifecycle startedm1", "user", "system", "rate_limit_event", "assistant", "result"}; !slices.Equal(kinds, want) {
		t.Errorf("got %v, want %v", kinds, want)
	}
	if got := last(got)["result"]; got != `You wrote: say "hi" $session` {
		t.Errorf("answered %q", got)
	}
	if log := read(t, filepath.Join(home, "log", "work")); strings.Count(log, "\n") != 1 || !strings.Contains(log, `"uuid":"m1"`) {
		t.Errorf("logged %s", log)
	}
}

func TestClaudeStopsOnAnInterrupt(t *testing.T) {
	p := start(t, t.TempDir(), "claude", "-p")
	p.say("m1", "long")
	p.until("stream_event")
	p.write(`{"type":"control_request","request_id":"r1","request":{"subtype":"interrupt"}}`)
	if reply := last(p.until("control_response"))["response"].(message); reply["subtype"] != "success" || reply["request_id"] != "r1" {
		t.Errorf("replied %v", reply)
	}
	if result := last(p.until("result")); result["subtype"] != "error_during_execution" || result["terminal_reason"] != "aborted_streaming" {
		t.Errorf("result %v", result)
	}
	p.say("m1", "runs")
	p.untilRuns("sleep 600")
	p.write(`{"type":"control_request","request_id":"r2","request":{"subtype":"interrupt"}}`)
	if result := last(p.until("result")); result["terminal_reason"] != "aborted_tools" {
		t.Errorf("result %v", result)
	}
	p.say("m2", "again")
	if result := last(p.until("result")); result["result"] != "You wrote: again" {
		t.Errorf("result %v", result)
	}
}

func TestClaudeFinishesItsTurnUnlessTerminated(t *testing.T) {
	p := start(t, t.TempDir(), "claude", "-p")
	p.say("m1", "wakes")
	p.until("init")
	p.in.Close()
	p.until("result")
	p.until("result")
	if err := p.cmd.Wait(); err != nil {
		t.Error(err)
	}

	p = start(t, t.TempDir(), "claude", "-p")
	p.say("m1", "runs")
	p.until("assistant")
	p.in.Close()
	p.cmd.Process.Signal(syscall.SIGTERM)
	p.cmd.Wait()
	if code := p.cmd.ProcessState.ExitCode(); code != 143 {
		t.Errorf("exit code %d", code)
	}
}

func TestClaudeWaitsForAnAnswer(t *testing.T) {
	p := start(t, t.TempDir(), "claude", "-p")
	for range 2 {
		p.say("m1", "command")
		ask := last(p.until("control_request"))
		p.write(fmt.Sprintf(`{"type":"control_response","response":{"subtype":"success","request_id":%q,"response":{"behavior":"allow"}}}`, ask["request_id"]))
		p.until("result")
	}
}

func TestClaudeWithdrawsTheRequestOfAStoppedTurn(t *testing.T) {
	p := start(t, t.TempDir(), "claude", "-p")
	p.say("m1", "command")
	ask := last(p.until("control_request"))
	p.write(`{"type":"control_request","request_id":"r1","request":{"subtype":"interrupt"}}`)
	if cancel := last(p.until("control_cancel_request")); cancel["request_id"] != ask["request_id"] {
		t.Errorf("withdrew %v", cancel)
	}
	p.until("result")
}

func TestClaudeAnswersControlRequests(t *testing.T) {
	p := start(t, t.TempDir(), "claude", "-p", "--permission-mode", "plan")
	p.write(`{"type":"control_request","request_id":"r1","request":{"subtype":"initialize"}}`)
	answer := last(p.until("control_response"))["response"].(message)["response"].(message)
	for _, key := range []string{"models", "commands", "account"} {
		if answer[key] == nil {
			t.Errorf("no %s in %v", key, answer)
		}
	}
	if answer["current_permission_mode"] != "plan" {
		t.Errorf("mode %v", answer["current_permission_mode"])
	}
	p.write(`{"type":"control_request","request_id":"r2","request":{"subtype":"set_permission_mode","mode":"default"}}`)
	p.until("control_response")
	p.write(`{"type":"control_request","request_id":"r3","request":{"subtype":"set_model","model":"opus"}}`)
	p.until("control_response")
	p.write(`{"type":"control_request","request_id":"r5","request":{"subtype":"set_permission_mode","mode":"bypassPermissions"}}`)
	if reply := last(p.until("control_response"))["response"].(message); reply["subtype"] != "error" || !strings.Contains(fmt.Sprint(reply["error"]), "was not launched with") {
		t.Errorf("replied %v", reply)
	}
	p.write(`{"type":"control_request","request_id":"r4","request":{"subtype":"dance"}}`)
	if reply := last(p.until("control_response"))["response"].(message); reply["subtype"] != "error" {
		t.Errorf("replied %v", reply)
	}
	p.say("m1", "hello")
	if init := last(p.until("init")); init["permissionMode"] != "default" || init["model"] != "opus" {
		t.Errorf("init %v", init)
	}
}

func TestClaudeKeepsAHistory(t *testing.T) {
	home := t.TempDir()
	p := start(t, home, "claude", "-p", "--session-id", session)
	p.say("m1", "steps")
	p.until("result")
	p.in.Close()
	p.cmd.Wait()

	p = start(t, home, "claude", "-p", "--resume", session)
	p.say("m2", "helpers")
	p.until("result")
	p.until("result")

	files, _ := filepath.Glob(filepath.Join(home, ".claude", "projects", "*", session+".jsonl"))
	if len(files) != 1 {
		t.Fatalf("history files: %v", files)
	}
	parent, text := any(nil), read(t, files[0])
	for line := range strings.Lines(text) {
		var m message
		if err := json.Unmarshal([]byte(line), &m); err != nil {
			t.Fatal(err)
		}
		if m["parentUuid"] != parent || m["sessionId"] != session || m["cwd"] == "" {
			t.Errorf("a record that does not follow %v: %s", parent, line)
		}
		parent = m["uuid"]
	}
	for _, want := range []string{`"uuid":"m1"`, `"uuid":"m2"`, `"toolUseResult":{`, "task-notification"} {
		if !strings.Contains(text, want) {
			t.Errorf("no %s in the history", want)
		}
	}
	if strings.Contains(text, "I am the first helper") {
		t.Error("the history has a helper's message")
	}
}

func TestClaudeRefusesAnUnknownOrUsedID(t *testing.T) {
	home := t.TempDir()
	p := start(t, home, "claude", "-p", "--resume", session)
	if err := p.cmd.Wait(); err == nil || !strings.Contains(p.errors.String(), "No conversation found with session ID: "+session) {
		t.Errorf("%v: %s", err, p.errors.String())
	}
	p = start(t, home, "claude", "-p", "--session-id", session)
	p.say("m1", "hello")
	p.until("result")
	p = start(t, home, "claude", "-p", "--session-id", session)
	if err := p.cmd.Wait(); err == nil || !strings.Contains(p.errors.String(), "already in use") {
		t.Errorf("%v: %s", err, p.errors.String())
	}
}

func TestTheProgramsInATerminal(t *testing.T) {
	for name, resume := range map[string]string{"claude": "--resume", "codex": "resume"} {
		t.Run(name, func(t *testing.T) {
			home := t.TempDir()
			settings := map[string]string{"claude": ".claude/settings.json", "codex": ".codex/hooks.json"}[name]
			var hooks []string
			for _, event := range []string{"SessionStart", "UserPromptSubmit", "Stop", "SessionEnd"} {
				hooks = append(hooks, fmt.Sprintf(`%q:[{"hooks":[{"type":"command","command":"cat >> events; echo >> events"}]}]`, event))
			}
			path := filepath.Join(home, settings)
			if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, []byte(`{"hooks":{`+strings.Join(hooks, ",")+`}}`), 0o600); err != nil {
				t.Fatal(err)
			}
			talk := func(lines, want string) {
				t.Helper()
				p := start(t, home, name, resume, session, "--model", "opus")
				p.write(lines)
				p.in.Close()
				if out, _ := io.ReadAll(p.out); string(out) != resume+" "+session+" --model opus\n"+want {
					t.Errorf("printed %q", out)
				}
			}
			talk("first", "You wrote: first\n")
			talk("second", "> first\nYou wrote: first\nYou wrote: second\n")
			if log := read(t, filepath.Join(home, "log", "work")); log != "first\nsecond\n" {
				t.Errorf("logged %q", log)
			}
			var events []string
			for line := range strings.Lines(read(t, filepath.Join(home, "work", "events"))) {
				var about message
				if err := json.Unmarshal([]byte(line), &about); err != nil || about["session_id"] != session {
					t.Errorf("a hook was told %s", line)
				}
				events = append(events, fmt.Sprint(about["hook_event_name"]))
			}
			want := []string{"SessionStart", "UserPromptSubmit", "Stop"}
			if name == "claude" {
				want = append(want, "SessionEnd")
			}
			if !slices.Equal(events, slices.Repeat(want, 2)) {
				t.Errorf("events %v", events)
			}
		})
	}
}
