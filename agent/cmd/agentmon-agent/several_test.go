package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"net"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
	"agentmon/shared"
)

const hubPolls = time.Second

// hub is the built hub, with one user who has signed in.
type hub struct {
	t               *testing.T
	program, config string
	address         string
	client          *http.Client
	csrf            string
}

// startHub starts a hub that dials its servers on the port of agent.
func startHub(t *testing.T, folder, agent string) *hub {
	t.Helper()
	h := &hub{t: t, program: filepath.Join(folder, "hubd"), config: filepath.Join(folder, "hub.yaml"), address: conversationtest.FreeAddress(t)}
	_, port, _ := net.SplitHostPort(agent)
	build := exec.Command("go", "build", "-ldflags", "-X agentmon/hubd/internal/api.agentPort="+port, "-o", h.program, "agentmon/hubd/cmd/agentmon-hubd")
	if out, err := build.CombinedOutput(); err != nil {
		t.Fatalf("go build: %v\n%s", err, out)
	}
	config := fmt.Sprintf("listen: %q\nexternal_origin: %q\ndata_dir: %q\nstate_poll_interval: %s\n", h.address, "http://"+h.address, folder, hubPolls)
	if err := os.WriteFile(h.config, []byte(config), 0o600); err != nil {
		t.Fatal(err)
	}
	h.run([]string{"AGENTMON_PASSWORD=dev-password"}, "user", "set-password", "--username", "dev", "--config", h.config)

	running := exec.Command(h.program, "--config", h.config)
	var log bytes.Buffer
	running.Stdout, running.Stderr = &log, &log
	if err := running.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		running.Process.Kill()
		running.Wait()
		if t.Failed() {
			t.Logf("the hub's log:\n%s", &log)
		}
	})
	jar, _ := cookiejar.New(nil)
	h.client = &http.Client{Jar: jar}
	var signedIn struct {
		Token string `json:"csrfToken"`
	}
	conversationtest.Eventually(t, "the hub", func() bool {
		return h.ask("POST", "/api/v1/auth/login", `{"username":"dev","password":"dev-password"}`, &signedIn) == nil
	})
	h.csrf = signedIn.Token
	return h
}

func (h *hub) run(env []string, args ...string) {
	h.t.Helper()
	cmd := exec.Command(h.program, args...)
	cmd.Env = append(os.Environ(), env...)
	if out, err := cmd.CombinedOutput(); err != nil {
		h.t.Fatalf("hubd %v: %v\n%s", args, err, out)
	}
}

func (h *hub) ask(method, path, body string, answer any) error {
	r, err := http.NewRequest(method, "http://"+h.address+path, strings.NewReader(body))
	if err != nil {
		return err
	}
	r.Header.Set("X-CSRF-Token", h.csrf)
	response, err := h.client.Do(r)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	if response.StatusCode/100 != 2 {
		text, _ := io.ReadAll(response.Body)
		return fmt.Errorf("%s: %s", response.Status, text)
	}
	return json.NewDecoder(response.Body).Decode(answer)
}

func (h *hub) connect(s shared.Session) *conversationtest.App {
	h.t.Helper()
	dialer := websocket.Dialer{Jar: h.client.Jar}
	address := "ws://" + h.address + "/api/v1/servers/test/panes/" + url.PathEscape(s.Windows[0].Panes[0].ID) + "/conversation"
	return conversationtest.ConnectBy(h.t, func() (*websocket.Conn, error) {
		conn, _, err := dialer.Dial(address, nil)
		return conn, err
	})
}

// untilListed waits until the hub gives the sessions these states, by name, which
// may take two polls.
func (h *hub) untilListed(want map[string]shared.State) {
	h.t.Helper()
	const slack = time.Second // for a busy machine
	var states map[string]shared.State
	for deadline := time.Now().Add(2*hubPolls + slack); time.Now().Before(deadline); time.Sleep(50 * time.Millisecond) {
		var listed []shared.Session
		if err := h.ask("GET", "/api/v1/servers/test/sessions", "", &listed); err != nil {
			continue
		}
		states = map[string]shared.State{}
		for _, s := range listed {
			states[s.Name] = s.State
		}
		if maps.Equal(states, want) {
			return
		}
	}
	h.t.Errorf("after two polls the hub lists %v, want %v", states, want)
}

func longReply() string {
	var text strings.Builder
	for i := range 100 {
		fmt.Fprintf(&text, "Line %d of a long reply.\n", i+1)
	}
	return text.String()
}

func TestSeveralAtOnce(t *testing.T) {
	t.Parallel()
	if _, err := exec.LookPath("tmux"); err != nil {
		t.Skip("tmux not installed")
	}
	home := conversationtest.ShortDir(t)
	agent := &conversationtest.Host{Folder: home, Address: conversationtest.FreeAddress(t)}
	hub := startHub(t, t.TempDir(), agent.Address)

	var enrolled struct{ Bearer, SigningKey string }
	if err := hub.ask("POST", "/api/v1/enroll", `{"hostname":"test","os":"test","arch":"arm64","target":{"label":"default"}}`, &enrolled); err != nil {
		t.Fatal(err)
	}
	hub.run(nil, "server", "approve", "--config", hub.config, "test")
	logs := filepath.Join(home, "logs")
	agent.Env = []string{"HUB_TOKEN=" + enrolled.Bearer, "DIRECTIVE_KEY=" + enrolled.SigningKey, "STANDIN_LOG=" + logs}
	if err := os.WriteFile(filepath.Join(home, ".bash_profile"), []byte("PATH="+standIn()+":$PATH\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	agent.Start(t)
	untilBothFound(t, agent)

	conversations := []*struct {
		name, program, folder string
		session               shared.Session
		app                   *conversationtest.App
		id                    string
		received              string // before the cut
	}{
		{name: "first", program: "claude", folder: "shared"},
		{name: "second", program: "codex", folder: "shared"},
		{name: "third", program: "claude", folder: "own3"},
		{name: "fourth", program: "codex", folder: "own4"},
	}
	for _, c := range conversations {
		folder := filepath.Join(home, c.folder)
		if err := os.MkdirAll(folder, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := hub.ask("POST", "/api/v1/servers/test/sessions", fmt.Sprintf(`{"name":%q,"cwd":%q,"agent":%q}`, c.name, folder, c.program), &c.session); err != nil {
			t.Fatal(err)
		}
	}
	for _, c := range conversations {
		c.app = hub.connect(c.session)
		c.app.Until("the start", func() bool { return len(c.app.State.Models) > 0 })
	}
	running := agent.Processes("")
	if len(running) < 2*len(conversations) {
		t.Errorf("only these run: %v", running)
	}

	states := map[string]shared.State{}
	for _, c := range conversations {
		states[c.name] = shared.StateWorking
		c.app.Say("long " + c.name)
		c.app.Until("some text", func() bool { return len(c.app.Items) == 2 })
		c.id = c.app.Now().ID
		if err := os.WriteFile(filepath.Join(home, c.folder, "hold-"+c.id), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	for _, c := range conversations {
		c.app.Until("half of the reply", func() bool { return len(c.app.Items) == 2 && strings.Count(c.app.Items[1].Text, "\n") >= 40 })
		c.app.Cut()
		c.app.Lock()
		c.received = c.app.Received.String()
		c.app.Unlock()
		if c.app.Now().Status != conversation.StatusWorking {
			t.Errorf("%s is %s when it is cut off", c.name, c.app.Now().Status)
		}
	}
	hub.untilListed(states)
	agent.Restart()
	// The hub keeps what its last poll said, and takes over all states of a poll at
	// once. So only a poll after the restart can say that the first is done, and the
	// others are what the restarted agent says.
	for i, c := range conversations {
		c.app = hub.connect(c.session)
		if err := os.Remove(filepath.Join(home, c.folder, "hold-"+c.id)); err != nil {
			t.Fatal(err)
		}
		c.app.Until("the end of "+c.name, func() bool { return c.app.State.Status == conversation.StatusDone })
		states[c.name] = shared.StateDone
		if i == 0 || i == len(conversations)-1 {
			hub.untilListed(states)
		}
	}

	for _, c := range conversations {
		c.app.Check("user long "+c.name, "text "+longReply())
		c.app.CheckTurns(1)
		if now := c.app.Now(); now.ID != c.id || now.Folder != filepath.Join(home, c.folder) {
			t.Errorf("%s is %s in %s, was %s", c.name, now.ID, now.Folder, c.id)
		}
		c.app.Lock()
		received := c.received + c.app.Received.String()
		c.app.Unlock()
		for _, other := range conversations {
			if other == c {
				continue
			}
			for _, its := range []string{other.id, "long " + other.name, other.app.Items[0].ID, other.app.Items[1].ID} {
				if strings.Contains(received, its) {
					t.Errorf("%s was told about %s: %s", c.name, other.name, its)
				}
			}
		}
	}
	if now := agent.Processes(""); !maps.Equal(now, running) {
		t.Errorf("the processes are %v, were %v", now, running)
	}

	for _, c := range conversations {
		id := conversation.NewID()
		again := conversation.FromApp{T: "send", ID: id, Text: "hello " + c.name}
		arrived := func() int {
			data, _ := os.ReadFile(filepath.Join(logs, c.folder))
			return strings.Count(string(data), id)
		}
		c.app.Tell(again)
		conversationtest.Eventually(t, "the message", func() bool { return arrived() > 0 })
		c.app.Cut()
		app := hub.connect(c.session)
		app.Tell(again)
		app.Say("next " + c.name)
		app.Until("both replies", func() bool { return len(app.Items) == 6 && app.State.Status == conversation.StatusDone })
		app.Check("user long "+c.name, "text "+longReply(), "user hello "+c.name, "text You wrote: hello "+c.name, "user next "+c.name, "text You wrote: next "+c.name)
		if n := arrived(); n != 1 {
			t.Errorf("%s was sent the message %d times", c.name, n)
		}
	}
	for pid := range running {
		if syscall.Kill(pid, 0) != nil {
			t.Errorf("process %d has ended: %s", pid, running[pid])
		}
	}
}
