package conversation

import (
	"context"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"agentmon/agent/internal/state"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

func marks(path string) map[string]tmux.Mark {
	return map[string]tmux.Mark{"%1": {Agent: "claude", Socket: path}}
}

func untilState(t *testing.T, m *state.Machine, pane string, want shared.State) {
	t.Helper()
	eventually(t, fmt.Sprintf("%s to be %s", pane, want), func() bool {
		got, _ := m.Pane("dev", pane)
		return got == want
	})
}

func (c *Conversation) connections() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.listeners)
}

func paneOf(t *testing.T, m *state.Machine) shared.PaneState {
	t.Helper()
	panes := m.Snapshot("dev")
	if len(panes) != 1 {
		t.Fatalf("panes = %+v", panes)
	}
	return panes[0]
}

// serveUntil serves c until the function that it returns is called.
func serveUntil(t *testing.T, path string, c *Conversation) (stop func()) {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	served := make(chan error, 1)
	go func() { served <- Serve(ctx, path, c, &fakeAdapter{c: c}) }()
	eventually(t, "the socket", func() bool { _, err := os.Stat(path); return err == nil })
	return func() {
		t.Helper()
		cancel()
		if err := <-served; err != nil {
			t.Errorf("Serve: %v", err)
		}
	}
}

func TestStatusBecomesThePanesState(t *testing.T) {
	seconds := int64(1000)
	c := New("claude", func() time.Time { seconds++; return time.Unix(seconds, 0) })
	c.Update(func(s *State) { s.ID = "one" })
	_, path := serve(t, c)
	m := state.New(nil)
	NewWatcher(m).Sync("dev", marks(path))

	for i, step := range []struct {
		status string
		want   shared.State
		turns  uint64
	}{
		{StatusWorking, shared.StateWorking, 0},
		{StatusWaiting, shared.StateBlocked, 0},
		{StatusEnded, shared.StateIdle, 0},
		{StatusWorking, shared.StateWorking, 0},
		{StatusDone, shared.StateDone, 1},
		{StatusEnded, shared.StateIdle, 1},
		{StatusIdle, shared.StateIdle, 1},
		{StatusWorking, shared.StateWorking, 1},
		{StatusEnded, shared.StateDone, 2},
		{StatusIdle, shared.StateIdle, 2},
	} {
		c.SetStatus(step.status)
		want := shared.PaneState{
			Target: "dev", Pane: "%1", State: step.want, TransitionSeq: uint64(i + 1), DoneSeq: step.turns,
			ClaudeSessionID: "one", LastChangeAt: time.Unix(c.State().Since, 0),
		}
		eventually(t, fmt.Sprintf("change %d, %s", i+1, step.status), func() bool {
			panes := m.Snapshot("dev")
			return len(panes) == 1 && reflect.DeepEqual(panes[0], want)
		})
	}
}

func TestANewWatcherReportsTheSame(t *testing.T) {
	for _, statuses := range [][]string{
		{},
		{StatusWorking},
		{StatusWorking, StatusWaiting},
		{StatusWorking, StatusDone},
		{StatusEnded},
		{StatusWorking, StatusDone, StatusEnded},
		{StatusWorking, StatusEnded},
	} {
		t.Run(fmt.Sprint(statuses), func(t *testing.T) {
			t.Parallel()
			seconds := int64(1000)
			c := New("claude", func() time.Time { seconds++; return time.Unix(seconds, 0) })
			c.Update(func(s *State) { s.ID = "one" })
			_, path := serve(t, c)
			before := state.New(nil)
			NewWatcher(before).Sync("dev", marks(path))
			untilState(t, before, "%1", shared.StateIdle)
			for _, status := range statuses {
				c.SetStatus(status)
			}
			eventually(t, "the last change", func() bool {
				panes := before.Snapshot("dev")
				return len(panes) == 1 && panes[0].TransitionSeq == uint64(len(statuses))
			})

			after := state.New(nil)
			NewWatcher(after).Sync("dev", marks(path))
			eventually(t, "the pane", func() bool { return len(after.Snapshot("dev")) == 1 })
			if got, want := paneOf(t, after), paneOf(t, before); !reflect.DeepEqual(got, want) {
				t.Errorf("reported %+v, was %+v", got, want)
			}
		})
	}
}

func TestATurnAndAnIdleEndWithoutAConnection(t *testing.T) {
	c := New("claude", time.Now)
	path := socketPath(t)
	stop := serveUntil(t, path, c)
	m := state.New(nil)
	w := NewWatcher(m)
	w.Sync("dev", marks(path))
	c.SetStatus(StatusWorking)
	untilState(t, m, "%1", shared.StateWorking)
	stop()

	c.SetStatus(StatusDone)
	c.SetStatus(StatusEnded)
	defer serveUntil(t, path, c)()
	eventually(t, "the last change", func() bool {
		w.Sync("dev", marks(path))
		return paneOf(t, m).TransitionSeq == 3
	})
	if got := paneOf(t, m); got.State != shared.StateIdle || got.DoneSeq != 1 {
		t.Errorf("reported %+v", got)
	}
}

func TestAPaneThatIsNoLongerMarkedIsForgotten(t *testing.T) {
	c := New("claude", time.Now)
	other := New("codex", time.Now)
	_, path := serve(t, c)
	_, otherPath := serve(t, other)
	m := state.New(nil)
	w := NewWatcher(m)
	w.Sync("dev", marks(path))
	w.Sync("prod", marks(otherPath))
	untilState(t, m, "%1", shared.StateIdle)
	eventually(t, "the other target", func() bool { return len(m.Snapshot("prod")) == 1 })

	w.Sync("dev", nil)
	if _, known := m.Pane("dev", "%1"); known {
		t.Error("the pane is still known")
	}
	eventually(t, "the connection to close", func() bool { return c.connections() == 0 })
	c.SetStatus(StatusWorking)
	if len(m.Snapshot("dev")) != 0 || len(m.Snapshot("prod")) != 1 || other.connections() != 1 {
		t.Errorf("panes = %+v, connections to the other target = %d", m.Snapshot(""), other.connections())
	}
}

func TestNothingIsReportedAfterAPaneIsForgotten(t *testing.T) {
	c := New("claude", time.Now)
	_, path := serve(t, c)
	m := state.New(nil)
	w := NewWatcher(m)
	for range 50 {
		w.Sync("dev", marks(path))
		untilState(t, m, "%1", shared.StateIdle)
		w.mu.Lock()
		watched := w.watched[paneKey{"dev", "%1"}]
		w.mu.Unlock()
		for range 100 {
			c.Update(func(*State) {})
		}
		w.Sync("dev", nil)
		eventually(t, "the connection to end", func() bool {
			w.mu.Lock()
			defer w.mu.Unlock()
			return !watched.connected
		})
		if got := m.Snapshot("dev"); len(got) != 0 {
			t.Fatalf("reported %+v", got)
		}
	}
}

func TestATerminalKeepsItsStateWhenTheConversationIsDropped(t *testing.T) {
	c := New("claude", time.Now)
	_, path := serve(t, c)
	m := state.New(nil)
	w := NewWatcher(m)
	w.Sync("dev", marks(path))
	untilState(t, m, "%1", shared.StateIdle)

	m.Forget("dev", "%1")
	m.Apply(state.Event{Target: "dev", Pane: "%1", Name: "UserPromptSubmit"})
	w.Sync("dev", nil)
	if got, _ := m.Pane("dev", "%1"); got != shared.StateWorking {
		t.Errorf("the terminal is %s", got)
	}
}

func TestWhatIsKeptOfAConversationOutlivesTheNextSync(t *testing.T) {
	c := New("claude", time.Now)
	_, path := serve(t, c)
	m := state.New(nil)
	w := NewWatcher(m)
	w.Sync("dev", marks(path))
	untilState(t, m, "%1", shared.StateIdle)

	m.Keep("dev", "%1", "one", "plan", "opus")
	w.Sync("dev", nil)
	if id, mode, model := m.Known("dev", "%1"); id != "one" || mode != "plan" || model != "opus" {
		t.Errorf("known: %q, %q, %q", id, mode, model)
	}
}

func TestAnotherConversationInTheSamePane(t *testing.T) {
	first, second := New("claude", time.Now), New("claude", time.Now)
	_, path := serve(t, first)
	_, otherPath := serve(t, second)
	first.SetStatus(StatusWorking)
	second.SetStatus(StatusWaiting)
	m := state.New(nil)
	w := NewWatcher(m)
	w.Sync("dev", marks(path))
	untilState(t, m, "%1", shared.StateWorking)

	w.Sync("dev", marks(otherPath))
	untilState(t, m, "%1", shared.StateBlocked)
	eventually(t, "the first connection to close", func() bool { return first.connections() == 0 })
}

func TestADroppedConnectionIsDialledAtTheNextSync(t *testing.T) {
	c := New("claude", time.Now)
	path := socketPath(t)
	m := state.New(nil)
	w := NewWatcher(m)
	w.Sync("dev", marks(path)) // nothing serves it yet

	for _, status := range []string{StatusWorking, StatusWaiting} {
		c.SetStatus(status)
		stop := serveUntil(t, path, c)
		eventually(t, status, func() bool {
			w.Sync("dev", marks(path))
			panes := m.Snapshot("dev")
			return len(panes) == 1 && panes[0].TransitionSeq == c.State().Changes
		})
		stop()
		if got := paneOf(t, m).TransitionSeq; got != c.State().Changes {
			t.Errorf("without a connection change %d is known, want %d", got, c.State().Changes)
		}
	}
}

// The server answers no dial until Sync has been called twice, and tells the
// connections apart by the turn that each of them gets.
func TestASecondSyncOpensNoSecondConnection(t *testing.T) {
	path := socketPath(t)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	socket, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	var connections atomic.Uint64
	synced, more := make(chan struct{}), make(chan struct{})
	web := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := connections.Add(1)
		<-synced
		conn, err := new(websocket.Upgrader).Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()
		conn.WriteJSON(StateMessage{T: "state", State: State{Status: StatusDone, Turns: n, Changes: 1}})
		<-more
		conn.WriteJSON(StateMessage{T: "state", State: State{Status: StatusDone, Turns: n, Changes: 2}})
		conn.ReadMessage()
	})}
	go web.Serve(socket)
	t.Cleanup(func() { web.Close() })

	m := state.New(nil)
	w := NewWatcher(m)
	w.Sync("dev", marks(path))
	w.Sync("dev", marks(path))
	close(synced)
	untilState(t, m, "%1", shared.StateDone)
	w.Sync("dev", marks(path))
	close(more)
	eventually(t, "the second message", func() bool { return paneOf(t, m).TransitionSeq == 2 })
	if n := connections.Load(); n != 1 {
		t.Errorf("%d connections", n)
	}
	w.Sync("dev", nil)
}

func TestOnlyStatesAreReported(t *testing.T) {
	c := New("claude", time.Now)
	_, path := serve(t, c)
	m := state.New(nil)
	NewWatcher(m).Sync("dev", marks(path))
	c.SetStatus(StatusWorking)
	untilState(t, m, "%1", shared.StateWorking)

	c.mu.Lock()
	for l := range c.listeners {
		l.push([]byte(`{"t":"item","status":"done","changes":9,"item":{"id":"1","kind":"text"}}`))
		l.push([]byte(`not JSON`))
		l.push([]byte(`{"t":"state","status":"waiting","since":1000,"changes":2,"later":{"a":1}}`))
	}
	c.mu.Unlock()
	untilState(t, m, "%1", shared.StateBlocked)
	if got := paneOf(t, m); got.TransitionSeq != 2 || !got.LastChangeAt.Equal(time.Unix(1000, 0)) {
		t.Errorf("reported %+v", got)
	}
}

func TestConnectForgetsNothing(t *testing.T) {
	first, second := New("claude", time.Now), New("claude", time.Now)
	_, path := serve(t, first)
	_, otherPath := serve(t, second)
	m := state.New(nil)
	w := NewWatcher(m)
	w.Sync("dev", marks(path))
	untilState(t, m, "%1", shared.StateIdle)

	w.Connect("dev", map[string]tmux.Mark{"%2": {Agent: "claude", Socket: otherPath}})
	untilState(t, m, "%2", shared.StateIdle)
	first.SetStatus(StatusWorking)
	untilState(t, m, "%1", shared.StateWorking)
}
