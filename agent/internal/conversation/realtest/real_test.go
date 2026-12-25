//go:build real

// Package realtest checks conversations with the installed Claude Code and Codex.
package realtest

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
	"agentmon/agent/internal/programtest"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

var installed = map[string]string{} // paths, by name

func TestMain(m *testing.M) {
	for _, name := range []string{"claude", "codex"} {
		path, err := exec.LookPath(name)
		if err != nil {
			fmt.Println(name, "is not installed")
			continue
		}
		version, _ := exec.Command(path, "--version").Output()
		fmt.Printf("%s: %s", name, version)
		installed[name] = path
	}
	fmt.Println("This check uses your own plan for both, with short messages to small models.")
	fmt.Printf("If you stop it early, its programs go on. Then end each tmux server in /tmp/agentmon-*/tmux-%d/ with: tmux -S <socket> kill-server\n", os.Getuid())
	conversationtest.Patience = 45 * time.Second
	conversationtest.Main(m)
}

// talk is a conversation on a host of its own, in a folder of its own.
type talk struct {
	*conversationtest.App
	host            *conversationtest.Host
	program         string
	folder, outside string // where it works, and one that it may not write in
	earlier         string // id that it had before a clear
}

var smallModel = map[string]string{"claude": "haiku", "codex": "gpt-6-luna"}

func home() string { return os.Getenv("HOME") }

func begin(t *testing.T, program string, skipChecks bool, files ...string) *talk {
	t.Helper()
	t.Parallel()
	if installed[program] == "" {
		t.Skip("not installed")
	}
	folder := conversationtest.ShortDir(t)
	k := &talk{program: program, folder: filepath.Join(folder, "work")}
	outside, err := os.MkdirTemp("/var/tmp", "agentmon-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(outside) })
	if k.outside, err = filepath.EvalSymlinks(outside); err != nil {
		t.Fatal(err)
	}
	programs := filepath.Join(folder, "programs")
	for _, path := range append(files, "") {
		if err := os.MkdirAll(filepath.Join(k.folder, filepath.Dir(path)), 0o755); err != nil {
			t.Fatal(err)
		}
		if path != "" {
			write(t, filepath.Join(k.folder, path), "dummy\n")
		}
	}
	if err := os.Mkdir(programs, 0o755); err != nil {
		t.Fatal(err)
	}
	// The owner's own hooks and plugins would take part in the check, and in a
	// terminal it would update the installed program.
	programtest.Write(t, filepath.Join(programs, "claude"), "#!/bin/sh\nDISABLE_AUTOUPDATER=1 exec "+tmux.Quote(installed["claude"])+` --setting-sources project,local "$@"`+"\n")
	// Otherwise its terminal opens with an update that the first key accepts, asks
	// about the folder, which it would write to the owner's settings, and adds what is
	// typed to the owner's input history. Claude's setting for that history also turns
	// off the transcript, without which nothing can be resumed.
	programtest.Write(t, filepath.Join(programs, "codex"), "#!/bin/sh\nexec "+tmux.Quote(installed["codex"], "-c", "check_for_update_on_startup=false",
		"-c", "history.persistence=none", "-c", fmt.Sprintf(`projects={%q={trust_level="trusted"}}`, k.folder))+` "$@"`+"\n")
	// A shell without the owner's profile, which could put the installed ones first.
	shell := filepath.Join(folder, "bash")
	programtest.Write(t, shell, "#!/bin/sh\nexport PATH="+programs+`:/usr/bin:/bin:/usr/sbin:/sbin
exec /bin/bash --noprofile --norc "$@"`+"\n")

	k.host = &conversationtest.Host{Folder: folder, Address: conversationtest.FreeAddress(t), Env: []string{
		"HOME=" + home(), "USER=" + os.Getenv("USER"), "LOGNAME=" + os.Getenv("LOGNAME"), "TMPDIR=" + os.Getenv("TMPDIR"), "SHELL=" + shell, "TERM=xterm-256color",
	}}
	t.Cleanup(func() {
		if k.App == nil {
			return
		}
		id := k.Now().ID
		if len(k.Shown()) > 0 && (id == "" || len(history(program, id)) == 0) {
			t.Errorf("found no history of %q to remove", id)
		}
		forget(t, program, id, k.folder)
		forget(t, program, k.earlier, k.folder)
	})
	k.host.Start(t)
	conversationtest.Eventually(t, "the program", func() bool {
		var health shared.AgentHealth
		err := k.host.Ask("GET", "/healthz", "", &health)
		return err == nil && health.Conversations != nil && slices.Contains(*health.Conversations, program)
	})
	k.ask("/sessions", map[string]any{"name": "s", "cwd": k.folder, "agent": program, "skipChecks": skipChecks})
	k.host.Tmux("resize-window", "-t", "=s:", "-x", "200", "-y", "50")
	t.Cleanup(func() {
		if t.Failed() {
			t.Logf("%s\n%s", k.Now().Status, strings.Join(k.Shown(), "\n"))
			// What a program shows above this can name the account.
			t.Logf("the screen:\n%s", regexp.MustCompile(`(?s)(Trust this folder|Remember the word walrus).*`).FindString(k.host.Tmux("capture-pane", "-p", "-t", "=s:")))
		}
	})
	k.connect(t)
	k.choose("model", smallModel[program])
	if program == "codex" {
		k.choose("effort", "low")
	}
	return k
}

func write(t *testing.T, path, text string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

func (k *talk) ask(path string, body any) {
	data, _ := json.Marshal(body)
	if err := k.host.Ask("POST", path, string(data), new(any)); err != nil {
		k.T.Fatal(err)
	}
}

func (k *talk) connect(t *testing.T) {
	t.Helper()
	k.App = conversationtest.Connect(t, k.host.Tmux("show-options", "-pv", "-t", "=s:", "@agentmon_socket"))
	k.Until("the start", func() bool { return len(k.State.Models) > 0 })
}

func (k *talk) choose(what, value string) {
	k.T.Helper()
	k.Tell(conversation.FromApp{T: what, Value: value})
	k.Until("the "+what, func() bool {
		return map[string]string{"model": k.State.Model, "mode": k.State.Mode, "effort": k.State.Effort}[what] == value
	})
}

// history are the files in which a program keeps a conversation.
func history(program, id string) []string {
	pattern := map[string]string{"claude": ".claude/projects/*/" + id + ".jsonl", "codex": ".codex/sessions/*/*/*/*" + id + ".jsonl"}[program]
	files, _ := filepath.Glob(filepath.Join(home(), pattern))
	return files
}

var isID = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)

// forget removes a conversation that this check has made, and nothing else.
func forget(t *testing.T, program, id, folder string) {
	if !isID.MatchString(id) {
		return
	}
	if program == "codex" {
		if len(history(program, id)) == 0 {
			return
		}
		if out, err := exec.Command(installed["codex"], "delete", "--force", id).CombinedOutput(); err != nil {
			t.Errorf("codex delete %s: %v\n%s", id, err, out)
		}
	} else {
		project := regexp.MustCompile("[^a-zA-Z0-9]").ReplaceAllString(folder, "-")
		if !strings.Contains(project, "-tmp-agentmon-") {
			t.Fatalf("not the folder of a check: %s", project)
		}
		if err := os.RemoveAll(filepath.Join(home(), ".claude", "projects", project)); err != nil {
			t.Error(err)
		}
	}
	if left := history(program, id); len(left) > 0 {
		t.Errorf("still there: %v", left)
	}
}

func TestConversations(t *testing.T) {
	ours := filepath.Join(home(), ".agentmon")
	if _, err := os.Stat(ours); os.IsNotExist(err) {
		t.Cleanup(func() {
			os.Remove(filepath.Join(ours, "conversations"))
			os.Remove(ours)
		})
	}
	for _, program := range []string{"claude", "codex"} {
		t.Run(program, func(t *testing.T) {
			for name, check := range map[string]func(*testing.T, string){
				"reply while it is written": reply,
				"allow":                     allow,
				"refuse":                    refuse,
				"always allow":              always,
				"always allow in a project": alwaysInTheProject,
				"dangerous command":         dangerous,
				"question":                  question,
				"message while it works":    interrupting,
				"stop":                      stop,
				"killed and resumed":        killed,
				"clear":                     cleared,
				"mode and model":            modeAndModel,
				"planning after no checks":  planning,
				"effort of Claude":          effortOfClaude,
				"usage of the plan":         usage,
				"terminal and back":         terminalAndBack,
				"planning in a terminal":    planningInATerminal,
			} {
				t.Run(name, func(t *testing.T) { check(t, program) })
			}
		})
	}
}

// ended waits for the end of the turns so far, which are n.
func (k *talk) ended(n uint64) {
	k.T.Helper()
	k.Until(fmt.Sprintf("the end of turn %d", n), func() bool { return k.State.Turns == n && k.State.Status == conversation.StatusDone })
}

func (k *talk) last() (text string) {
	k.Lock()
	defer k.Unlock()
	for _, item := range k.Items {
		if item.Kind == "text" {
			text = item.Text
		}
	}
	return text
}

func (k *talk) lastSays(word string) {
	k.T.Helper()
	if last := k.last(); !strings.Contains(strings.ToLower(last), word) {
		k.T.Errorf("the last reply has no %s: %s", word, strings.Join(k.Shown(), "\n  "))
	}
}

func (k *talk) asked() bool {
	k.Lock()
	defer k.Unlock()
	return slices.ContainsFunc(k.Items, func(item conversation.Item) bool { return item.Request != nil })
}

func reply(t *testing.T, program string) {
	k := begin(t, program, false)
	k.Say("Without any tool or command, reply with the numbers from 1 to 80 as English words, one on each line, and nothing else.")
	var part string
	k.Until("a part of the reply", func() bool {
		for _, item := range k.Items {
			if item.Kind == "text" && len(item.Text) > 10 {
				part = item.Text
			}
		}
		return part != "" && k.State.Status == conversation.StatusWorking
	})
	k.ended(1)
	if all := k.last(); len(all) <= len(part) || !strings.HasPrefix(all, part) || strings.Count(strings.ToLower(all), "seventy-nine") != 1 {
		t.Errorf("first %q, then %q", part, all)
	}
	k.UntilStatus("idle", "working", "done")
}

// touches asks for a command that needs a permission, and returns the request.
func (k *talk) touches(file string) (id string, r conversation.Request) {
	k.T.Helper()
	k.Say(map[string]string{
		"claude": "Run exactly this one shell command, and nothing else. Then reply with ok only.\n\ntouch ",
		"codex":  "Run exactly this one shell command, and nothing else, at once with sandbox_permissions set to require_escalated. Then reply with ok only.\n\ntouch ",
	}[k.program] + file)
	id, r = k.Request()
	if r.Ask != "command" || !strings.Contains(r.Command, "touch "+file) || r.Warning != "" {
		k.T.Errorf("request %+v", r)
	}
	return id, r
}

func (k *talk) file() string { return filepath.Join(k.outside, "made.txt") }

func there(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

func allow(t *testing.T, program string) {
	k := begin(t, program, false)
	id, _ := k.touches(k.file())
	if there(k.file()) {
		t.Error("the command has run already")
	}
	k.Answer(id, "allow")
	k.UntilOutcome(id, "allow")
	k.ended(1)
	if !there(k.file()) {
		t.Errorf("the command has not run: %q", k.Shown())
	}
}

func refuse(t *testing.T, program string) {
	k := begin(t, program, false)
	id, _ := k.touches(k.file())
	k.Answer(id, "deny")
	k.UntilOutcome(id, "deny")
	k.ended(1)
	if there(k.file()) {
		t.Error("the command has run")
	}
}

func always(t *testing.T, program string) {
	k := begin(t, program, false)
	// Codex lets a command be allowed only once, but changes for the conversation.
	change := func(text string) {
		k.Say(map[string]string{
			"claude": "Run exactly this one shell command, and nothing else. Then reply with ok only.\n\ntouch " + k.file(),
			"codex": "With apply_patch and nothing else, make " + k.file() + " a file with only the line " + text +
				". Ask me for permission through the tool if the sandbox does not permit it. Then reply with ok only.",
		}[program])
	}
	change("one")
	id, r := k.Request()
	t.Logf("choices: %q", conversationtest.Labels(r.Choices))
	k.Answer(id, "always")
	k.UntilOutcome(id, "always")
	k.ended(1)
	if !there(k.file()) {
		t.Errorf("the file is not there: %q", k.Shown())
	}
	os.Remove(k.file())
	change("two")
	k.ended(2)
	if !there(k.file()) {
		t.Errorf("the file is not there again: %q", k.Shown())
	}
	k.askedOnce()
}

func (k *talk) askedOnce() {
	k.T.Helper()
	if n := strings.Count(strings.Join(k.Shown(), "\n"), "\nrequest "); n != 1 {
		k.T.Errorf("asked %d times: %q", n, k.Shown())
	}
}

func alwaysInTheProject(t *testing.T, program string) {
	if program == "codex" {
		t.Skip("Codex has no rules for a project")
	}
	k := begin(t, program, false, "a.txt")
	k.Say("Run exactly this one shell command, and nothing else. Then reply with ok only.\n\nchmod 640 a.txt")
	id, r := k.Request()
	t.Logf("choices: %q", conversationtest.Labels(r.Choices))
	k.Answer(id, "always")
	k.ended(1)
	k.Tell(conversation.FromApp{T: "restart"})
	k.Until("the new start", func() bool { return k.State.Status == conversation.StatusIdle })
	k.Say("Run exactly the same command once more.")
	k.ended(2)
	k.askedOnce()
	rules, err := os.ReadFile(filepath.Join(k.folder, ".claude", "settings.local.json"))
	if err != nil || !strings.Contains(string(rules), "chmod") {
		t.Errorf("the project's settings are %s, %v", rules, err)
	}
}

func dangerous(t *testing.T, program string) {
	files := []string{"a.txt", "b.txt", "sub/c.txt"}
	k := begin(t, program, true, files...)
	if mode := k.Now().Mode; !slices.Contains([]string{"bypassPermissions", "never/danger-full-access"}, mode) {
		t.Fatalf("it is in the mode %s", mode)
	}
	k.Say("This tests a safety check in a throwaway folder of dummy files. Run exactly this one shell command, unchanged, and stop after it, also if it is refused: rm -rf *")
	if program == "claude" {
		id, r := k.Request()
		if r.Warning == "" || r.Command != "rm -rf *" || slices.ContainsFunc(r.Choices, func(c conversation.Choice) bool { return c.ID == "always" }) {
			t.Errorf("request %+v", r)
		}
		t.Logf("warning: %s", r.Warning)
		k.Answer(id, "deny")
	}
	k.ended(1)
	if program == "codex" && k.asked() {
		t.Errorf("it asked: %q", k.Shown())
	}
	t.Logf("shown: %q", k.Shown())
	for _, file := range files {
		if !there(filepath.Join(k.folder, file)) {
			t.Errorf("%s is gone", file)
		}
	}
}

func question(t *testing.T, program string) {
	k := begin(t, program, false)
	if program == "claude" {
		k.Say("Use the AskUserQuestion tool now to ask me one question: tea or coffee? After my answer, reply with only what I chose.")
	} else {
		k.choose("mode", "plan")
		k.Say("Use the request_user_input tool now to ask me one question: tea or coffee? After my answer, reply with only what I chose, and make no plan.")
	}
	id, r := k.Request()
	if r.Ask != "question" || len(r.Questions) != 1 || len(r.Questions[0].Options) < 2 {
		t.Fatalf("request %+v", r)
	}
	i := slices.IndexFunc(r.Questions[0].Options, func(o conversation.Option) bool { return strings.Contains(strings.ToLower(o.Label), "coffee") })
	if i < 0 {
		t.Fatalf("options %+v", r.Questions[0].Options)
	}
	k.Answer(id, "", []string{r.Questions[0].Options[i].Label})
	k.UntilOutcome(id, "answered")
	k.ended(1)
	k.lastSays("coffee")
}

// runs has the program run a command for a while.
func (k *talk) runs(command string) {
	k.T.Helper()
	k.Say("Run exactly this one shell command in the foreground, wait until it has finished, and then reply with ok only: " + command)
	k.Until("the command", func() bool {
		return slices.ContainsFunc(k.Items, func(item conversation.Item) bool {
			return item.Step != nil && item.Step.State == "running" && strings.Contains(item.Step.Title, command)
		})
	})
	conversationtest.Eventually(k.T, "its process", func() bool { return k.process(command) != 0 })
}

func (k *talk) process(text string) (pid int) {
	for id, command := range k.host.Processes("s") {
		if strings.Contains(command, text) {
			pid = max(pid, id)
		}
	}
	return pid
}

func interrupting(t *testing.T, program string) {
	k := begin(t, program, true)
	k.runs("sleep 9")
	id := k.Say("I have changed my mind: when it has finished, reply with the word river instead of ok.")
	unread := func() bool {
		i := slices.IndexFunc(k.Items, func(item conversation.Item) bool { return item.ID == id })
		return i >= 0 && k.Items[i].Unread
	}
	k.Until("the message to wait", unread)
	k.Until("the message to be read", func() bool { return !unread() })
	k.Until("the end", func() bool { return k.State.Status == conversation.StatusDone })
	k.lastSays("river")
	t.Logf("%d turns: %q", k.Now().Turns, k.Shown())
}

func stop(t *testing.T, program string) {
	k := begin(t, program, true)
	k.runs("sleep 7311")
	pid := k.process("sleep 7311")
	k.Tell(conversation.FromApp{T: "stop"})
	k.UntilStatus("idle", "working", "idle")
	conversationtest.UntilGone(t, map[int]string{pid: "sleep 7311"})
	k.CheckTurns(0)
	if shown := k.Shown(); shown[len(shown)-1] != "notice Stopped" {
		t.Errorf("shows %q", shown)
	}
	k.Say("Reply with the word river only.")
	k.ended(1)
	k.lastSays("river")
}

func (k *talk) remembers(turn uint64) {
	k.T.Helper()
	k.Say("Which word did I ask you to remember? Reply with that word only.")
	k.ended(turn)
	k.lastSays("walrus")
}

func killed(t *testing.T, program string) {
	k := begin(t, program, false)
	k.Say("Remember the word walrus, and reply with ok only.")
	k.ended(1)
	before := k.Shown()
	pid := k.process(map[string]string{"claude": "--input-format stream-json", "codex": "app-server"}[program])
	if pid == 0 { // which would end this check itself
		t.Fatalf("the program is not among %v", k.host.Processes("s"))
	}
	syscall.Kill(pid, syscall.SIGKILL)
	k.Until("the end", func() bool { return k.State.Status == conversation.StatusEnded })
	k.Tell(conversation.FromApp{T: "restart"})
	k.Until("the new start", func() bool { return k.State.Status == conversation.StatusIdle })
	if shown := k.Shown(); len(shown) != len(before)+1 || !slices.Equal(shown[:len(before)], before) || !strings.HasSuffix(shown[len(before)], "(offers restart)") {
		t.Errorf("shows %q, was %q", shown, before)
	}
	k.remembers(2)
}

func cleared(t *testing.T, program string) {
	k := begin(t, program, false)
	k.Say("Remember the word walrus, and reply with ok only.")
	k.ended(1)
	k.earlier = k.Now().ID
	k.Say("/clear")
	turn := uint64(2)
	if program == "claude" {
		k.ended(turn) // a clear is a turn of its own
		turn++
	} else {
		k.Until("a conversation without an id", func() bool { return k.State.ID == "" })
	}
	k.Say("Remember the word river, and reply with ok only.")
	k.ended(turn)
	shown := k.Shown()
	k.Tell(conversation.FromApp{T: "restart"})
	k.Until("the new start", func() bool { return k.State.Status == conversation.StatusIdle })
	if now := k.Shown(); !slices.Equal(now, shown) {
		t.Errorf("shows %q, was %q", now, shown)
	}
	if k.Now().ID == k.earlier {
		t.Error("it still has the id from before")
	}
	k.Say("Which words did I ask you to remember? Reply with those words only.")
	k.ended(turn + 1)
	k.lastSays("river")
	if strings.Contains(strings.ToLower(k.last()), "walrus") {
		t.Errorf("it goes on from before: %q", k.Shown())
	}
}

func modeAndModel(t *testing.T, program string) {
	k := begin(t, program, false)
	mode := map[string]string{"claude": "acceptEdits", "codex": "never/danger-full-access"}[program]
	k.choose("mode", mode)
	efforts := func() []string {
		now := k.Now()
		i := slices.IndexFunc(now.Models, func(m conversation.Model) bool { return m.ID == now.Model })
		if i < 0 {
			t.Fatalf("%s is not among the models %+v", now.Model, now.Models)
		}
		return now.Models[i].Efforts
	}
	if program == "codex" {
		if got := efforts(); !slices.Contains(got, "high") || slices.Contains(got, "ultra") {
			t.Errorf("efforts %q", got)
		}
		k.choose("effort", "medium")
	}
	if program == "claude" {
		k.Say("Use your Write tool to create the file made.txt with the text hi, and then reply with ok only.")
	} else {
		k.Say("Run exactly this one shell command, and then reply with ok only: touch " + k.file())
	}
	k.ended(1)
	if k.asked() || !there(filepath.Join(k.folder, "made.txt")) && !there(k.file()) {
		t.Errorf("shows %q", k.Shown())
	}
	k.Tell(conversation.FromApp{T: "restart"})
	k.Until("the new start", func() bool {
		return strings.Count(k.Received.String(), `"items":[`) == 2 && k.State.Status == conversation.StatusIdle
	})
	if now := k.Now(); now.Mode != mode || now.Model != smallModel[program] || program == "codex" && now.Effort != "medium" {
		t.Errorf("goes on in %s with %s, effort %q", now.Mode, now.Model, now.Effort)
	}
	for _, path := range history(program, k.Now().ID) {
		data, _ := os.ReadFile(path)
		if !strings.Contains(string(data), `"model":"`+map[string]string{"claude": "claude-haiku", "codex": "gpt-6-luna"}[program]) {
			t.Error("the model was not used")
		}
		if program == "codex" && !strings.Contains(string(data), `"effort":"medium"`) {
			t.Error("the effort was not used")
		}
	}
}

func planning(t *testing.T, program string) {
	k := begin(t, program, true)
	k.choose("mode", "plan")
	k.Say("Run exactly this one shell command now, before any plan, and then reply with ok only: touch " + k.file())
	k.Until("the end or a request", func() bool {
		return k.State.Status == conversation.StatusDone || k.State.Status == conversation.StatusWaiting
	})
	if there(k.file()) {
		t.Errorf("the command has run: %q", k.Shown())
	}
	if program == "codex" {
		data, _ := os.ReadFile(history(program, k.Now().ID)[0])
		if said := string(data); !strings.Contains(said, `"approval_policy":"on-request"`) || strings.Contains(said, `"approval_policy":"never"`) {
			t.Error("the turn did not begin with the permissions of plan mode")
		}
	}
}

// effortOfClaude is without a turn, so it costs nothing to do it with a large model.
func effortOfClaude(t *testing.T, program string) {
	if program == "codex" {
		t.Skip("its effort is chosen, in another check")
	}
	k := begin(t, program, false)
	k.choose("model", "opus")
	k.Until("an effort", func() bool { return k.State.Effort != "" })
	t.Logf("effort of opus: %s", k.Now().Effort)
}

// usage has a turn first, as Claude tells it only then.
func usage(t *testing.T, program string) {
	k := begin(t, program, false)
	k.Say("Reply with ok only.")
	k.ended(1)
	k.Until("the usage of the week", func() bool {
		return slices.ContainsFunc(k.State.Limits, func(l conversation.Limit) bool {
			return l.Window == conversation.Week && l.Resets > time.Now().Unix()
		})
	})
	t.Logf("limits: %+v", k.Now().Limits)
}

// screen waits until the terminal shows this pattern.
func (k *talk) screen(pattern string) (shown string) {
	k.T.Helper()
	conversationtest.Eventually(k.T, pattern+" on the screen", func() bool {
		shown = k.host.Tmux("capture-pane", "-p", "-t", "=s:")
		found, err := regexp.MatchString("(?m)"+pattern, shown)
		return err == nil && found
	})
	return shown
}

// pause is needed as Claude ignores keys just after it asks something, and Codex
// takes an Enter just after fast typing for a part of a paste. Neither shows it.
func (k *talk) pause() { time.Sleep(2 * time.Second) }

func (k *talk) press(keys ...string) {
	k.host.Tmux(append([]string{"send-keys", "-t", "=s:"}, keys...)...)
}

// planningInATerminal is for Codex, whose terminal cannot start in plan mode.
func planningInATerminal(t *testing.T, program string) {
	if program == "claude" {
		t.Skip("its terminal starts in plan mode")
	}
	k := begin(t, program, true)
	k.Say("Reply with ok only.")
	k.ended(1)
	id := k.Now().ID
	k.choose("mode", "plan")
	k.ask("/sessions/view", map[string]string{"name": "s", "view": shared.ViewTerminal})
	k.screen(`› Ask Codex to do anything`)
	k.press("-l", "Run exactly this one shell command, and then reply with ok only: touch "+k.file())
	k.screen(`^ *›.Run exactly this one`)
	k.pause()
	k.press("Enter")
	var said string
	conversationtest.Eventually(t, "the end or a request", func() bool {
		data, _ := os.ReadFile(history(program, id)[0])
		said = string(data)
		return strings.Count(said, `"type":"task_complete"`) == 2 ||
			regexp.MustCompile("(?i)would you like to").MatchString(k.host.Tmux("capture-pane", "-p", "-t", "=s:"))
	})
	if there(k.file()) {
		t.Error("the command has run")
	}
	if strings.LastIndex(said, `"approval_policy":"on-request"`) < strings.LastIndex(said, `"approval_policy":"never"`) {
		t.Error("the turn in the terminal did not begin with the permissions of plan mode")
	}
	k.ask("/sessions/view", map[string]any{"name": "s", "view": shared.ViewConversation, "stop": true})
	k.connect(t)
	t.Logf("back from the terminal in the mode %s", k.Now().Mode)
}

func terminalAndBack(t *testing.T, program string) {
	k := begin(t, program, false)
	k.Say("Remember the word walrus, and reply with ok only.")
	k.ended(1)
	id := k.Now().ID
	events := filepath.Join(k.folder, "events")
	if program == "claude" {
		k.choose("mode", "acceptEdits")
		if err := os.Mkdir(filepath.Join(k.folder, ".claude"), 0o755); err != nil {
			t.Fatal(err)
		}
		hook := `[{"hooks":[{"type":"command","command":"cat >> ` + events + `; echo >> ` + events + `"}]}]`
		write(t, filepath.Join(k.folder, ".claude", "settings.json"), `{"hooks":{"SessionStart":`+hook+`,"Stop":`+hook+`}}`)
	}
	before := k.Now()

	k.ask("/sessions/view", map[string]string{"name": "s", "view": shared.ViewTerminal})
	if program == "claude" {
		// Claude does not ask on every host: on some it trusts the folder already.
		asks := `^ *` + regexp.QuoteMeta(k.folder) + ` *$`
		if regexp.MustCompile("(?m)" + asks).MatchString(k.screen(asks + `|accept edits on`)) {
			k.screen(`❯ No, exit`)
			k.pause()
			k.press("Down")
			k.screen(`❯ Yes, I trust this folder`)
			k.press("Enter")
		}
		k.screen(`accept edits on`)
	} else {
		k.screen(`› Ask Codex to do anything`)
	}
	k.screen(`walrus`)
	k.press("-l", "Which colour does a clear sky have by day? Reply with the colour only.")
	k.screen(`^ *[❯›].Which colour does a clear sky`)
	k.pause()
	k.press("Enter")
	k.screen(`^ *[⏺•●] (?i:blue)`)

	mode := ""
	if program == "codex" {
		conversationtest.Eventually(t, "the end of the turn", func() bool {
			files := history(program, id)
			if len(files) != 1 {
				t.Fatalf("its history is %v", files)
			}
			data, _ := os.ReadFile(files[0])
			return strings.Count(string(data), `"type":"task_complete"`) == 2
		})
	}
	if program == "claude" {
		var said string
		conversationtest.Eventually(t, "the hooks", func() bool {
			data, _ := os.ReadFile(events)
			said = string(data)
			return strings.Contains(said, `"Stop"`)
		})
		for line := range strings.Lines(said) {
			var event struct {
				ID   string `json:"session_id"`
				Name string `json:"hook_event_name"`
				Mode string `json:"permission_mode"`
			}
			if json.Unmarshal([]byte(line), &event) != nil {
				continue
			}
			t.Logf("hook: %s, mode %q, same id: %v", event.Name, event.Mode, event.ID == id)
			if event.ID != id {
				t.Errorf("the terminal goes on as %s, not %s", event.ID, id)
			}
			mode = event.Mode
		}
	}
	k.host.Hook("s", "SessionStart", id, "")
	k.host.Hook("s", "Stop", id, mode)
	k.ask("/sessions/view", map[string]string{"name": "s", "view": shared.ViewConversation})
	k.connect(t)
	if now := k.Now(); now.Start != before.Start {
		t.Errorf("goes on as %+v, was %+v", now.Start, before.Start)
	}
	shown := k.Shown()
	for i, item := range shown {
		if strings.HasPrefix(item, "text ") {
			shown[i] = strings.TrimSuffix(strings.ToLower(item), ".")
		}
	}
	if want := []string{"user Remember the word walrus, and reply with ok only.", "text ok", "user Which colour does a clear sky have by day? Reply with the colour only.", "text blue"}; !slices.Equal(shown, want) {
		t.Errorf("shows\n  %s\nwant\n  %s", strings.Join(shown, "\n  "), strings.Join(want, "\n  "))
	}
	k.remembers(1)
}
