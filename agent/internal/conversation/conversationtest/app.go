// Package conversationtest has what the tests of the adapters share: the
// stand-in for the programs, and an app that is connected to a conversation.
package conversationtest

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
	"agentmon/agent/internal/programtest"
)

// Where Main puts the stand-in.
var Claude, Codex string

// Agent builds agentmon-agent once for a package, and returns its path.
var Agent = sync.OnceValues(func() (string, error) {
	path := filepath.Join(filepath.Dir(Claude), "agentmon-agent")
	out, err := exec.Command("go", "build", "-o", path, "agentmon/agent/cmd/agentmon-agent").CombinedOutput()
	if err != nil {
		err = fmt.Errorf("go build: %w\n%s", err, out)
	}
	return path, err
})

// Main builds the stand-in and runs the tests of a package.
func Main(m *testing.M) {
	os.Exit(func() int {
		dir, err := os.MkdirTemp("", "standin")
		if err != nil {
			panic(err)
		}
		defer os.RemoveAll(dir)
		Claude, Codex = filepath.Join(dir, "claude"), filepath.Join(dir, "codex")
		if out, err := exec.Command("go", "build", "-o", Claude, "agentmon/agent/cmd/agentmon-standin").CombinedOutput(); err != nil {
			fmt.Fprintf(os.Stderr, "go build: %v\n%s", err, out)
			return 1
		}
		// tmux on macOS names a process after what a symlink leads to.
		if err := os.Link(Claude, Codex); err != nil {
			panic(err)
		}
		return m.Run()
	}())
}

// ShortDir is a t.TempDir() with a path short enough for a socket on macOS. It has
// no symlinks.
func ShortDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "agentmon-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	if dir, err = filepath.EvalSymlinks(dir); err != nil {
		t.Fatal(err)
	}
	return dir
}

// Patience is how long Eventually waits.
var Patience = 15 * time.Second

func Eventually(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for deadline := time.Now().Add(Patience); !ok(); time.Sleep(2 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
	}
}

// App keeps what it is told, as the real one does. Its lock guards the fields.
type App struct {
	T      *testing.T
	Folder string // of the conversation

	socket string
	conn   *websocket.Conn
	sync.Mutex
	State    conversation.State
	Statuses []string
	Items    []conversation.Item
	Refused  []string
	Outputs  []conversation.TextMessage
	Tasks    map[string][]string // the states of each task, by title
	Received strings.Builder     // all messages
}

// NewHome gives the programs a home of their own for one test.
func NewHome(t *testing.T) {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("CLAUDE_CONFIG_DIR", "")
	t.Setenv("CODEX_HOME", "")
}

// Open starts a conversation in a new home, or resumes one in the current home.
// A script that says something by itself waits with that for WhenConnected, or
// the app could miss it.
func Open(t *testing.T, c *conversation.Conversation, adapter conversation.Adapter, s conversation.Start) *App {
	t.Helper()
	if s.ID == "" {
		NewHome(t)
	}
	if s.Folder == "" {
		s.Folder = t.TempDir()
	}
	if err := adapter.Start(context.Background(), s); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(adapter.Close)
	a := Serve(t, c, adapter)
	a.Folder = s.Folder
	if err := os.WriteFile(filepath.Join(a.Folder, "connected"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	return a
}

func Serve(t *testing.T, c *conversation.Conversation, adapter conversation.Adapter) *App {
	t.Helper()
	socket := filepath.Join(ShortDir(t), "sockets", "1.sock")
	ctx, cancel := context.WithCancel(context.Background())
	served := make(chan error, 1)
	go func() { served <- conversation.Serve(ctx, socket, c, adapter) }()
	t.Cleanup(func() {
		cancel()
		if err := <-served; err != nil {
			t.Errorf("Serve: %v", err)
		}
	})
	return Connect(t, socket)
}

// Another is a second app with the same conversation.
func (a *App) Another() *App {
	a.T.Helper()
	return Connect(a.T, a.socket)
}

func Connect(t *testing.T, socket string) *App {
	t.Helper()
	a := ConnectBy(t, func() (*websocket.Conn, error) { return conversation.Dial(context.Background(), socket) })
	a.socket = socket
	return a
}

// ConnectBy is Connect for a conversation that is reached another way.
func ConnectBy(t *testing.T, dial func() (*websocket.Conn, error)) *App {
	t.Helper()
	a := &App{T: t, Tasks: map[string][]string{}}
	Eventually(t, "a connection", func() bool {
		conn, err := dial()
		a.conn = conn
		return err == nil
	})
	t.Cleanup(a.Cut)
	go a.listen()
	a.Until("the first state", func() bool { return a.State.Version != 0 })
	return a
}

// Cut closes the connection.
func (a *App) Cut() { a.conn.Close() }

func (a *App) listen() {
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
		a.Lock()
		a.Received.Write(data)
		at := func(id string) int {
			return slices.IndexFunc(a.Items, func(item conversation.Item) bool { return item.ID == id })
		}
		switch m.T {
		case "state":
			a.State = conversation.State{}
			json.Unmarshal(data, &a.State)
			if n := len(a.Statuses); n == 0 || a.Statuses[n-1] != a.State.Status {
				a.Statuses = append(a.Statuses, a.State.Status)
			}
			for _, task := range a.State.Tasks {
				if n := len(a.Tasks[task.Title]); n == 0 || a.Tasks[task.Title][n-1] != task.State {
					a.Tasks[task.Title] = append(a.Tasks[task.Title], task.State)
				}
			}
			if m.Items != nil {
				a.Items = m.Items
			}
		case "item":
			if i := at(m.Item.ID); i >= 0 {
				a.Items[i] = m.Item
			} else {
				a.Items = append(a.Items, m.Item)
			}
		case "text":
			a.Items[at(m.ID)].Text += m.Text
		case "refused":
			a.Refused = append(a.Refused, m.Reason)
		case "output":
			a.Outputs = append(a.Outputs, conversation.TextMessage{T: m.T, ID: m.ID, Text: m.Text})
		}
		a.Unlock()
	}
}

func (a *App) Until(what string, ok func() bool) {
	a.T.Helper()
	Eventually(a.T, what, func() bool {
		a.Lock()
		defer a.Unlock()
		return ok()
	})
}

// UntilStatus also takes "waiting" and then the end of the turn for "waiting",
// "working" and the end: an answer is with the program before it is shown as given.
func (a *App) UntilStatus(statuses ...string) {
	a.T.Helper()
	want := strings.Join(statuses, ", ")
	short := strings.NewReplacer("waiting, working, done", "waiting, done", "waiting, working, idle", "waiting, idle").Replace(want)
	a.Until(want, func() bool {
		got := strings.Join(a.Statuses, ", ")
		return got == want || got == short
	})
}

func (a *App) Tell(m conversation.FromApp) {
	a.T.Helper()
	if err := a.conn.WriteJSON(m); err != nil {
		a.T.Fatal(err)
	}
}

func (a *App) Say(text string) (id string) {
	a.T.Helper()
	id = conversation.NewID()
	a.Tell(conversation.FromApp{T: "send", ID: id, Text: text})
	return id
}

// Said says something, and waits for the end of the turn.
func (a *App) Said(text string) {
	a.T.Helper()
	turns := a.Now().Turns
	a.Say(text)
	a.Until("the reply to "+text, func() bool { return a.State.Turns == turns+1 })
}

func (a *App) Answer(id, choice string, answers ...[]string) {
	a.T.Helper()
	a.Tell(conversation.FromApp{T: "answer", ID: id, Choice: choice, Answers: answers})
}

// Request waits for a request, and returns the oldest one.
func (a *App) Request() (id string, r conversation.Request) {
	a.T.Helper()
	a.Until("a request", func() bool {
		for _, item := range a.Items {
			if item.Request != nil && item.Request.Outcome == "" && a.State.Status == "waiting" {
				id, r = item.ID, *item.Request
				return true
			}
		}
		return false
	})
	return id, r
}

func (a *App) UntilOutcome(id, outcome string) {
	a.T.Helper()
	a.Until(id+" to be "+outcome, func() bool {
		return slices.ContainsFunc(a.Items, func(item conversation.Item) bool {
			return item.ID == id && item.Request != nil && item.Request.Outcome == outcome
		})
	})
}

func (a *App) UntilRefused(want ...string) {
	a.T.Helper()
	a.Until("the refusal", func() bool { return slices.Equal(a.Refused, want) })
}

// UntilTask waits until a task was in these states.
func (a *App) UntilTask(title string, states ...string) (task conversation.Task) {
	a.T.Helper()
	a.Until(title+" to be "+strings.Join(states, ", "), func() bool {
		for _, t := range a.State.Tasks {
			if t.Title == title {
				task = t
			}
		}
		return slices.Equal(a.Tasks[title], states)
	})
	return task
}

// Output asks for the output of a task, and waits for it.
func (a *App) Output(id string) (text string) {
	a.T.Helper()
	a.Lock()
	n := len(a.Outputs)
	a.Unlock()
	a.Tell(conversation.FromApp{T: "output", ID: id})
	a.Until("the output", func() bool {
		if len(a.Outputs) == n {
			return false
		}
		text = a.Outputs[n].Text
		return a.Outputs[n].ID == id
	})
	return text
}

// Now is the state that the app was last told.
func (a *App) Now() conversation.State {
	a.Lock()
	defer a.Unlock()
	return a.State
}

func (a *App) Shown() []string {
	a.Lock()
	defer a.Unlock()
	var out []string
	for _, item := range a.Items {
		out = append(out, Words(item))
	}
	return out
}

// Words puts an item in one line.
func Words(item conversation.Item) string {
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

func Labels(choices []conversation.Choice) (out []string) {
	for _, c := range choices {
		out = append(out, c.ID+": "+strings.TrimSpace(c.Label+" "+c.Detail))
	}
	return out
}

func (a *App) Check(want ...string) {
	a.T.Helper()
	if got := a.Shown(); !slices.Equal(got, want) {
		a.T.Errorf("shows\n  %s\nwant\n  %s", strings.Join(got, "\n  "), strings.Join(want, "\n  "))
	}
}

func (a *App) CheckTurns(want uint64) {
	a.T.Helper()
	if got := a.Now().Turns; got != want {
		a.T.Errorf("%d turns, want %d", got, want)
	}
}

// Told returns the messages with this text in them that the program got, once
// there are n. The program is the stand-in with a log, or writes them to a file
// named log in its folder.
func (a *App) Told(text string, n int) []string {
	a.T.Helper()
	log := filepath.Join(a.Folder, "log")
	if folder := os.Getenv("STANDIN_LOG"); folder != "" {
		log = filepath.Join(folder, filepath.Base(a.Folder))
	}
	var got []string
	Eventually(a.T, fmt.Sprintf("%d of %s", n, text), func() bool {
		data, _ := os.ReadFile(log)
		got = nil
		for line := range strings.Lines(string(data)) {
			if strings.HasSuffix(line, "\n") && strings.Contains(line, text) {
				got = append(got, strings.TrimSuffix(line, "\n"))
			}
		}
		return len(got) >= n
	})
	return got
}

// readOn makes read pass over what Claude is asked at any time, which scripts are
// not about.
const readOn = `read() { while command read "$@"; do eval 'case $'$1' in *get_settings*) ;; *) return 0;; esac'; done; return 1; }
`

// Script writes a shell program that takes the place of the real one.
func Script(t *testing.T, body string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "script")
	programtest.Write(t, path, "#!/bin/sh\n"+readOn+body)
	return path
}

// WhenConnected is for a script, and waits until the app sees what it does.
var WhenConnected = WaitFor("connected")

// WaitFor is for a script, and waits until its folder has this file.
func WaitFor(file string) string { return "while [ ! -e " + file + " ]; do sleep 0.01; done\n" }

// Contents waits until a file has a whole line.
func Contents(t *testing.T, path string) string {
	t.Helper()
	var data []byte
	Eventually(t, path, func() bool {
		data, _ = os.ReadFile(path)
		return strings.HasSuffix(string(data), "\n")
	})
	return string(data)
}

// Command waits for the command that a program runs, which has a process group of its own.
func Command(t *testing.T, program int) (pid int) {
	t.Helper()
	Eventually(t, "the command", func() bool {
		// On Linux, Go can have another child for a moment.
		out, _ := exec.Command("pgrep", "-P", strconv.Itoa(program)).Output()
		pid, _ = strconv.Atoi(strings.TrimSpace(string(out)))
		group, err := syscall.Getpgid(pid)
		return pid != 0 && err == nil && group == pid
	})
	return pid
}
