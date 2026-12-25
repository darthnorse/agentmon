package conversation

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// fakeAdapter keeps the promises in Adapter's doc comment and notes each call.
type fakeAdapter struct {
	c *Conversation

	mu       sync.Mutex
	calls    []string
	fail     error
	failing  string // only calls that start with this fail
	history  []Item
	closing  time.Duration
	hasEnded bool
}

func (f *fakeAdapter) note(format string, args ...any) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	call := fmt.Sprintf(format, args...)
	f.calls = append(f.calls, call)
	if strings.HasPrefix(call, f.failing) {
		return f.fail
	}
	return nil
}

func (f *fakeAdapter) noted() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.calls)
}

func (f *fakeAdapter) failWith(err error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.fail = err
}

func (f *fakeAdapter) ended() bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.hasEnded
}

func (f *fakeAdapter) Start(_ context.Context, s Start) error {
	if err := f.note("start %s %s %s %s", s.ID, s.Folder, s.Model, s.Mode); err != nil {
		return err
	}
	for _, item := range f.history {
		f.c.Put(item)
	}
	f.c.SetStatus(StatusIdle)
	return nil
}

func (f *fakeAdapter) Send(id, text string) error {
	f.c.Put(Item{ID: id, Kind: "user", Text: text, Unread: true})
	err := f.note("send %s %s", id, text)
	if err != nil {
		f.c.Remove(id)
	}
	return err
}

func (f *fakeAdapter) Answer(id string, a Answer) error {
	if err := f.note("answer %s %s %v", id, a.Choice, a.Answers); err != nil {
		return err
	}
	f.c.Resolve(id, a.Choice)
	return nil
}

func (f *fakeAdapter) Stop() error {
	if err := f.note("stop"); err != nil {
		return err
	}
	f.cancel()
	return nil
}

func (f *fakeAdapter) cancel() {
	for _, request := range f.c.Waiting() {
		f.c.Resolve(request.ID, "cancelled")
	}
}

func (f *fakeAdapter) StopTask(id string) error { return f.note("stop task %s", id) }
func (f *fakeAdapter) Output(id string) (string, error) {
	return "output of " + id, f.note("output %s", id)
}
func (f *fakeAdapter) SetModel(v string) error  { return f.note("model %s", v) }
func (f *fakeAdapter) SetMode(v string) error   { return f.note("mode %s", v) }
func (f *fakeAdapter) SetEffort(v string) error { return f.note("effort %s", v) }

func (f *fakeAdapter) Close() {
	f.note("close")
	time.Sleep(f.closing)
	f.cancel()
	f.mu.Lock()
	defer f.mu.Unlock()
	f.hasEnded = true
}

// socketPath is short enough for macOS, where t.TempDir() is not.
func socketPath(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "agentmon-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return filepath.Join(dir, "conversations", "1.sock")
}

func eventually(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for deadline := time.Now().Add(10 * time.Second); !ok(); time.Sleep(2 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
	}
}

func serve(t *testing.T, c *Conversation) (*fakeAdapter, string) {
	t.Helper()
	path := socketPath(t)
	return serveAt(t, path, c), path
}

func serveAt(t *testing.T, path string, c *Conversation) *fakeAdapter {
	t.Helper()
	a := &fakeAdapter{c: c}
	ctx, cancel := context.WithCancel(context.Background())
	served := make(chan error, 1)
	go func() { served <- Serve(ctx, path, c, a) }()
	t.Cleanup(func() {
		cancel()
		if err := <-served; err != nil {
			t.Errorf("Serve: %v", err)
		}
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Errorf("the socket is still there: %v", err)
		}
	})
	eventually(t, "the socket", func() bool {
		info, err := os.Stat(path)
		return err == nil && info.Mode().Perm() == 0o600
	})
	return a
}

func dial(t *testing.T, path string) *websocket.Conn {
	t.Helper()
	conn, err := Dial(t.Context(), path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return conn
}

func next(t *testing.T, conn *websocket.Conn) message {
	t.Helper()
	conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	_, data, err := conn.ReadMessage()
	if err != nil {
		t.Fatal(err)
	}
	return decode(t, data)
}

// nextOf skips messages of other types.
func nextOf(t *testing.T, conn *websocket.Conn, kind string) message {
	t.Helper()
	for {
		if m := next(t, conn); m.T == kind {
			return m
		}
	}
}

func connect(t *testing.T, path string) *websocket.Conn {
	t.Helper()
	conn := dial(t, path)
	if m := next(t, conn); m.T != "state" || m.Items == nil {
		t.Fatalf("the first message is %+v", m)
	}
	return conn
}

func say(t *testing.T, conn *websocket.Conn, m FromApp) {
	t.Helper()
	if err := conn.WriteJSON(m); err != nil {
		t.Fatal(err)
	}
}

// settle returns once everything conn said before has been handled.
func settle(t *testing.T, conn *websocket.Conn) {
	t.Helper()
	say(t, conn, FromApp{T: "open", ID: "settle"})
	for {
		if m := nextOf(t, conn, "refused"); m.ID == "settle" {
			return
		}
	}
}

func wantCalls(t *testing.T, a *fakeAdapter, want ...string) {
	t.Helper()
	if got := a.noted(); !slices.Equal(got, want) {
		t.Errorf("the adapter got %q, want %q", got, want)
	}
}

func TestEveryConnectionGetsTheStateAndThenTheChanges(t *testing.T) {
	c := New("claude", time.Now)
	fill(c, 1, 3)
	_, path := serve(t, c)
	one, two := connect(t, path), connect(t, path)

	c.SetStatus(StatusWorking)
	c.Put(Item{ID: "4", Kind: "text"})
	c.Append("4", "hello")
	c.SetStatus(StatusDone)

	for name, conn := range map[string]*websocket.Conn{"one": one, "two": two} {
		var got []message
		for range 4 {
			got = append(got, next(t, conn))
		}
		if kinds(got) != "state item text state" || got[2].Text != "hello" || got[3].Turns != 1 {
			t.Errorf("%s got %+v", name, got)
		}
	}
}

func TestARepeatedSendReachesTheAdapterOnce(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(Item{ID: "old", Kind: "user", Text: "from the history"})
	a, path := serve(t, c)
	one, two := connect(t, path), connect(t, path)

	say(t, one, FromApp{T: "send", ID: "m1", Text: "hello"})
	say(t, one, FromApp{T: "send", ID: "m1", Text: "hello"})
	say(t, one, FromApp{T: "send", ID: "old", Text: "from the history"})
	settle(t, one)
	say(t, two, FromApp{T: "send", ID: "m1", Text: "hello"})
	settle(t, two)
	wantCalls(t, a, "send m1 hello")
}

func TestASendThatFailsIsRefusedAndCanBeRepeated(t *testing.T) {
	c := New("claude", time.Now)
	a, path := serve(t, c)
	conn := connect(t, path)

	a.failWith(errors.New("broken pipe"))
	say(t, conn, FromApp{T: "send", ID: "m1", Text: "hello"})
	if m := nextOf(t, conn, "refused"); m.ID != "m1" || m.Reason != "broken pipe" {
		t.Errorf("got %+v", m)
	}
	a.failWith(nil)
	say(t, conn, FromApp{T: "send", ID: "m1", Text: "hello"})
	if m := next(t, conn); m.T != "item" || m.Item.ID != "m1" {
		t.Errorf("got %+v", m)
	}
}

func TestASendRefusesEveryWaitingRequest(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(command("r1"))
	c.Put(command("r2"))
	c.Put(command("r3"))
	c.Resolve("r2", "allow")
	a, path := serve(t, c)
	conn := connect(t, path)

	say(t, conn, FromApp{T: "send", ID: "m1", Text: "no, use make"})
	settle(t, conn)
	wantCalls(t, a, "send m1 no, use make", "answer r1 refuse []", "answer r3 refuse []")
}

func TestOnlyTheFirstAnswerCounts(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(command("r1"))
	a, path := serve(t, c)
	one, two := connect(t, path), connect(t, path)

	say(t, one, FromApp{T: "answer", ID: "r1", Choice: "allow"})
	settle(t, one)
	say(t, two, FromApp{T: "answer", ID: "r1", Choice: "deny"})
	if m := nextOf(t, two, "refused"); m.ID != "r1" || m.Reason == "" {
		t.Errorf("got %+v", m)
	}
	wantCalls(t, a, "answer r1 allow []")
}

func TestAnswersToQuestionsArriveWhole(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(Item{ID: "q", Kind: "request", Request: &Request{Ask: "question"}})
	a, path := serve(t, c)
	conn := connect(t, path)
	say(t, conn, FromApp{T: "answer", ID: "q", Answers: [][]string{{"Blue"}, {"A", "B"}}})
	settle(t, conn)
	wantCalls(t, a, "answer q  [[Blue] [A B]]")
}

func TestAnAnswerAfterAStopIsRefused(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(command("r1"))
	a, path := serve(t, c)
	one, two := connect(t, path), connect(t, path)

	say(t, one, FromApp{T: "stop"})
	settle(t, one)
	if m := nextOf(t, two, "item"); m.Item.Request.Outcome != "cancelled" {
		t.Errorf("outcome = %q", m.Item.Request.Outcome)
	}
	say(t, two, FromApp{T: "answer", ID: "r1", Choice: "allow"})
	if m := nextOf(t, two, "refused"); m.ID != "r1" {
		t.Errorf("got %+v", m)
	}
	wantCalls(t, a, "stop")
}

func TestAStopThatFailsLeavesTheRequestWaiting(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(command("r1"))
	a, path := serve(t, c)
	conn := connect(t, path)
	a.failWith(errors.New("broken pipe"))
	say(t, conn, FromApp{T: "stop"})
	if m := next(t, conn); m.T != "refused" || m.Reason != "broken pipe" {
		t.Errorf("got %+v", m)
	}
	if len(c.Waiting()) != 1 {
		t.Error("the request no longer waits")
	}
}

func TestWhatIsChosenGoesToTheAdapter(t *testing.T) {
	c := New("claude", time.Now)
	a, path := serve(t, c)
	one, two := connect(t, path), connect(t, path)
	say(t, one, FromApp{T: "model", Value: "opus"})
	say(t, one, FromApp{T: "mode", Value: "plan"})
	say(t, one, FromApp{T: "effort", Value: "high"})
	settle(t, one)
	wantCalls(t, a, "model opus", "mode plan", "effort high")

	a.failWith(errors.New("no such mode"))
	say(t, one, FromApp{T: "mode", Value: "other"})
	if m := next(t, one); m.T != "refused" || m.Reason != "no such mode" {
		t.Errorf("got %+v", m)
	}
	c.SetStatus(StatusWorking)
	if m := next(t, two); m.T != "state" {
		t.Errorf("the refusal also went to the other connection: %+v", m)
	}
}

func TestOlderAndOpenOverTheSocket(t *testing.T) {
	c := New("claude", time.Now)
	fill(c, 1, 150)
	_, path := serve(t, c)
	conn := connect(t, path)
	say(t, conn, FromApp{T: "older", Before: "51"})
	if m := next(t, conn); m.T != "older" || ids(m.Items) != "1..50 (50)" {
		t.Errorf("got %s %s", m.T, ids(m.Items))
	}
	say(t, conn, FromApp{T: "open", ID: "7"})
	if m := next(t, conn); m.T != "full" || m.Item.ID != "7" {
		t.Errorf("got %+v", m)
	}
}

func TestUnknownMessagesAreIgnored(t *testing.T) {
	c := New("claude", time.Now)
	a, path := serve(t, c)
	conn := connect(t, path)
	for _, text := range []string{`{"t":"dance"}`, `not json`, `{"t":"open","id":"x","new":1}`} {
		if err := conn.WriteMessage(websocket.TextMessage, []byte(text)); err != nil {
			t.Fatal(err)
		}
	}
	if m := next(t, conn); m.T != "refused" || m.ID != "x" {
		t.Errorf("got %+v", m)
	}
	wantCalls(t, a)
}

func TestAConnectionThatStopsReadingIsClosed(t *testing.T) {
	c := New("claude", time.Now)
	c.patience = time.Second
	_, path := serve(t, c)
	stuck, reading := connect(t, path), connect(t, path)

	const n = 20
	go func() {
		for i := range n {
			c.Put(Item{ID: fmt.Sprint(i), Kind: "text", Text: strings.Repeat("x", 64<<10)})
		}
	}()
	for i := range n {
		if m := next(t, reading); m.Item.ID != fmt.Sprint(i) {
			t.Fatalf("item %d is %q", i, m.Item.ID)
		}
	}
	listeners := func() int {
		c.mu.Lock()
		defer c.mu.Unlock()
		return len(c.listeners)
	}
	if listeners() != 2 {
		t.Error("the other connection had to wait for the stuck one")
	}
	eventually(t, "the stuck connection to be closed", func() bool { return listeners() == 1 })

	stuck.SetReadDeadline(time.Now().Add(10 * time.Second))
	for {
		if _, _, err := stuck.ReadMessage(); err != nil {
			if errors.Is(err, os.ErrDeadlineExceeded) {
				t.Error("the stuck connection is still open")
			}
			break
		}
	}
	c.SetStatus(StatusWorking)
	if m := next(t, reading); m.T != "state" {
		t.Errorf("got %+v", m)
	}
}

func TestQuitIsRefusedWhileBusy(t *testing.T) {
	for name, busy := range map[string]func(*Conversation){
		"working": func(c *Conversation) { c.SetStatus(StatusWorking) },
		"waiting": func(c *Conversation) { c.SetStatus(StatusWaiting) },
	} {
		t.Run(name, func(t *testing.T) {
			c := New("claude", time.Now)
			busy(c)
			a, path := serve(t, c)
			conn := connect(t, path)
			say(t, conn, FromApp{T: "quit"})
			if m := next(t, conn); m.T != "refused" || m.Reason != "The agent is working or waiting for an answer." {
				t.Errorf("got %+v", m)
			}
			wantCalls(t, a)
		})
	}
}

func TestQuitAnswersOnceTheProgramHasGone(t *testing.T) {
	for name, tc := range map[string]struct {
		status string
		quit   FromApp
	}{
		"idle":           {StatusIdle, FromApp{T: "quit"}},
		"done":           {StatusDone, FromApp{T: "quit"}},
		"ended":          {StatusEnded, FromApp{T: "quit"}},
		"told to stop":   {StatusWorking, FromApp{T: "quit", Stop: true}},
		"told, not busy": {StatusIdle, FromApp{T: "quit", Stop: true}},
	} {
		t.Run(name, func(t *testing.T) {
			c := New("claude", time.Now)
			c.Update(func(s *State) { s.ID, s.Folder, s.Model, s.Mode = "abc", "/work", "opus", "plan" })
			c.Put(Item{ID: "m0", Kind: "user", Text: "hello"})
			c.SetStatus(tc.status)
			if tc.status == StatusEnded {
				c.Update(func(s *State) { s.EndedBecause = "it crashed" })
			}
			before := c.State()
			a, path := serve(t, c)
			a.closing = 50 * time.Millisecond
			conn := connect(t, path)

			say(t, conn, tc.quit)
			m := nextOf(t, conn, "quit")
			if !a.ended() {
				t.Error("answered before Close had returned")
			}
			if m.ID != "abc" || m.Folder != "/work" || m.Model != "opus" || m.Mode != "plan" {
				t.Errorf("got %+v", m)
			}
			if s := c.State(); s.Status != StatusEnded || s.Turns != before.Turns || s.EndedBecause != before.EndedBecause {
				t.Errorf("state = %+v, was %+v", s, before)
			}

			say(t, conn, FromApp{T: "send", ID: "m1", Text: "hello"})
			if m := next(t, conn); m.T != "refused" || m.ID != "m1" {
				t.Errorf("a later send gave %+v", m)
			}
			other := connect(t, path)
			for _, kind := range []string{"answer", "restart", "stop", "stopTask", "output", "model", "mode", "effort"} {
				say(t, other, FromApp{T: kind})
				if m := next(t, other); m.T != "refused" {
					t.Errorf("a later %s gave %+v", kind, m)
				}
			}
			say(t, other, FromApp{T: "quit"})
			if again := next(t, other); again.T != "quit" || again.ID != "abc" || again.Mode != "plan" {
				t.Errorf("a later quit gave %+v", again)
			}
			wantCalls(t, a, "close")
		})
	}
}

func TestQuitHasNoIDWithoutAMessage(t *testing.T) {
	message := Item{ID: "m", Kind: "user", Text: "hello"}
	unread := message
	unread.Unread = true
	old := []Item{message}
	for i := range 2 * pageSize {
		old = append(old, Item{ID: fmt.Sprint(i), Kind: "text", Text: "hi"})
	}
	for name, tc := range map[string]struct {
		items []Item
		want  string
	}{
		"nothing":        {nil, ""},
		"only a notice":  {[]Item{{ID: "n", Kind: "notice", Text: "hi"}}, ""},
		"never read":     {[]Item{unread}, ""},
		"a message":      {[]Item{message}, "abc"},
		"an old message": {old, "abc"},
	} {
		t.Run(name, func(t *testing.T) {
			c := New("claude", time.Now)
			c.Update(func(s *State) { s.Start = Start{ID: "abc", Folder: "/work", Model: "opus", Mode: "plan"} })
			for _, item := range tc.items {
				c.Put(item)
			}
			_, path := serve(t, c)
			for range 2 {
				got, err := Quit(t.Context(), path, true)
				if want := (Start{ID: tc.want, Folder: "/work", Model: "opus", Mode: "plan"}); err != nil || got != want {
					t.Errorf("got %+v, %v, want %+v", got, err, want)
				}
			}
		})
	}
}

func TestQuitDoesNotLoseAnUnreadMessage(t *testing.T) {
	for _, status := range []string{StatusIdle, StatusEnded} {
		t.Run(status, func(t *testing.T) {
			c := New("claude", time.Now)
			c.Put(Item{ID: "m", Kind: "user", Text: "hello", Unread: true})
			c.SetStatus(status)
			a, path := serve(t, c)
			_, err := Quit(t.Context(), path, false)
			var refusal Refusal
			if !errors.As(err, &refusal) || refusal.Error() != "A message has not been read yet." {
				t.Errorf("got %v", err)
			}
			wantCalls(t, a)
			for _, stop := range []bool{true, false} { // the second repeats the first
				if _, err := Quit(t.Context(), path, stop); err != nil {
					t.Errorf("stop %v gives %v", stop, err)
				}
			}
		})
	}
}

func TestQuitKeepsTheIDOfWhatNeverOpened(t *testing.T) {
	for name, tc := range map[string]struct {
		given  string
		opens  bool // when it is started again
		wantID string
	}{
		"resumed":              {"abc", false, "abc"},
		"new":                  {"", false, ""},
		"opened after a while": {"abc", true, ""},
	} {
		t.Run(name, func(t *testing.T) {
			c := New("codex", time.Now)
			a, path := &fakeAdapter{c: c, fail: errors.New("no answer")}, socketPath(t)
			s := &server{c: c, a: a}
			ctx, cancel := context.WithCancel(t.Context())
			served := make(chan error, 1)
			go func() {
				served <- s.serve(ctx, path, func() {
					s.startAfter(nil, Start{ID: tc.given})
					c.Update(func(state *State) { state.ID = "of the last start" })
				})
			}()
			defer func() { cancel(); <-served }()
			eventually(t, "the failure", func() bool { return c.State().Status == StatusEnded })
			if tc.opens {
				a.failWith(nil)
				say(t, connect(t, path), FromApp{T: "restart"})
				eventually(t, "the start", func() bool { return c.State().Status == StatusIdle })
			}
			if got, err := Quit(t.Context(), path, false); err != nil || got.ID != tc.wantID {
				t.Errorf("got %+v, %v, want the id %q", got, err, tc.wantID)
			}
		})
	}
}

func TestQuitGivesTheReasonOfARefusal(t *testing.T) {
	c := New("claude", time.Now)
	c.SetStatus(StatusWorking)
	a, path := serve(t, c)
	_, err := Quit(t.Context(), path, false)
	var refusal Refusal
	if !errors.As(err, &refusal) || refusal.Error() != "The agent is working or waiting for an answer." {
		t.Errorf("got %v", err)
	}
	wantCalls(t, a)
}

func TestAQuitThatNobodyWaitsForDoesNothing(t *testing.T) {
	c := New("claude", time.Now)
	a, path := &fakeAdapter{c: c}, socketPath(t)
	s := &server{c: c, a: a}
	ctx, cancel := context.WithCancel(t.Context())
	starting, served := make(chan struct{}), make(chan error, 1)
	go func() { served <- s.serve(ctx, path, func() { <-starting }) }()
	defer func() { cancel(); <-served }()
	eventually(t, "the socket", func() bool { _, err := os.Stat(path); return err == nil })

	impatient, stop := context.WithTimeout(t.Context(), 100*time.Millisecond)
	defer stop()
	if got, err := Quit(impatient, path, false); err == nil {
		t.Fatalf("answered %+v while it started", got)
	}
	close(starting)
	eventually(t, "the connection to end", func() bool { return c.connections() == 0 })
	if status := c.State().Status; status != StatusIdle {
		t.Errorf("it is %s", status)
	}
	wantCalls(t, a)
}

func TestStartAgain(t *testing.T) {
	setUp := func(t *testing.T, status string) (*Conversation, *fakeAdapter, *websocket.Conn) {
		c := New("claude", time.Now)
		c.Update(func(s *State) { s.ID, s.Folder, s.Model, s.Mode = "abc", "/work", "opus", "plan" })
		c.SetStatus(status)
		a, path := serve(t, c)
		return c, a, connect(t, path)
	}

	t.Run("after it ended", func(t *testing.T) {
		c, a, conn := setUp(t, StatusEnded)
		say(t, conn, FromApp{T: "restart"})
		settle(t, conn)
		wantCalls(t, a, "close", "start abc /work opus plan")
		if s := c.State().Status; s != StatusIdle {
			t.Errorf("status = %s", s)
		}
	})
	t.Run("while working", func(t *testing.T) {
		_, a, conn := setUp(t, StatusWorking)
		say(t, conn, FromApp{T: "restart"})
		if m := next(t, conn); m.T != "refused" || m.Reason != ErrBusy.Error() {
			t.Errorf("got %+v", m)
		}
		wantCalls(t, a)
	})
	for _, status := range []string{StatusWorking, StatusWaiting, StatusIdle} {
		for _, fails := range []bool{false, true} {
			t.Run(fmt.Sprintf("while %s, told to stop, fails %v", status, fails), func(t *testing.T) {
				c, a, conn := setUp(t, status)
				c.Put(Item{ID: "m1", Kind: "user", Text: "one", Unread: true})
				want, calls := StatusIdle, []string{"close", "start abc /work opus plan", "send m1 one"}
				if fails {
					want, calls = StatusEnded, calls[:2]
					a.failWith(errors.New("claude was not found on this host"))
				}
				say(t, conn, FromApp{T: "restart", Stop: true})
				settle(t, conn)
				wantCalls(t, a, calls...)
				if s := c.State(); s.Status != want || s.Turns != 0 {
					t.Errorf("%s after %d turns", s.Status, s.Turns)
				}
			})
		}
	}
	t.Run("and it fails", func(t *testing.T) {
		c, a, conn := setUp(t, StatusIdle)
		a.failWith(errors.New("claude was not found on this host"))
		say(t, conn, FromApp{T: "restart"})
		settle(t, conn)
		if s := c.State(); s.Status != StatusEnded || s.EndedBecause != "claude was not found on this host" {
			t.Errorf("state = %+v", s)
		}
	})
}

func TestAMessageTheProgramNeverReadIsSentAgainAfterARestart(t *testing.T) {
	c := New("claude", time.Now)
	a, path := serve(t, c)
	conn := connect(t, path)
	say(t, conn, FromApp{T: "send", ID: "m1", Text: "one"})
	say(t, conn, FromApp{T: "send", ID: "m2", Text: "two"})
	settle(t, conn)

	c.SetStatus(StatusEnded)
	say(t, conn, FromApp{T: "restart"})
	say(t, conn, FromApp{T: "send", ID: "m1", Text: "one"})
	settle(t, conn)
	want := []string{"send m1 one", "send m2 two", "close", "start    ", "send m1 one", "send m2 two"}
	wantCalls(t, a, want...)

	c.SetStatus(StatusEnded)
	a.mu.Lock()
	a.history = []Item{{ID: "m1", Kind: "user", Text: "one"}}
	a.mu.Unlock()
	say(t, conn, FromApp{T: "restart"})
	settle(t, conn)
	want = append(want, "close", "start    ", "send m2 two")
	wantCalls(t, a, want...)

	c.Put(Item{ID: "m2", Kind: "user", Text: "two"})
	say(t, conn, FromApp{T: "quit"})
	nextOf(t, conn, "quit")
}

func TestAMessageThatFailsAgainWaitsForTheNextStart(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(Item{ID: "m1", Kind: "user", Text: "one", Unread: true})
	c.SetStatus(StatusEnded)
	a, path := serve(t, c)
	conn := connect(t, path)

	a.failing = "send"
	a.failWith(errors.New("broken pipe"))
	say(t, conn, FromApp{T: "restart"})
	if m := nextOf(t, conn, "refused"); m.Reason != "broken pipe" {
		t.Errorf("got %+v", m)
	}
	c.SetStatus(StatusEnded)
	a.failWith(nil)
	say(t, conn, FromApp{T: "restart"})
	settle(t, conn)
	wantCalls(t, a, "close", "start    ", "send m1 one", "close", "start    ", "send m1 one")
}

func TestAMessageThatIsRefusedAfterARestartIsNotKept(t *testing.T) {
	c := New("codex", time.Now)
	c.Put(Item{ID: "m1", Kind: "user", Text: "one", Unread: true})
	c.SetStatus(StatusEnded)
	a, path := serve(t, c)
	conn := connect(t, path)

	a.failing = "send"
	a.failWith(Refusal("The limit is reached"))
	say(t, conn, FromApp{T: "restart"})
	settle(t, conn)
	if items := only(t, c.listen()).Items; len(items) != 1 || items[0].Kind != "notice" || items[0].Text != "The limit is reached\n\nThis was not sent:\n\none" {
		t.Errorf("shows %+v", items)
	}
	say(t, conn, FromApp{T: "quit"})
	if m := nextOf(t, conn, "quit"); m.T != "quit" {
		t.Errorf("got %+v", m)
	}
}

func TestServeReturnsOnlyWhenTheAdapterIsLeftAlone(t *testing.T) {
	c := New("claude", time.Now)
	a, path := &fakeAdapter{c: c, closing: 200 * time.Millisecond}, socketPath(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	served := make(chan error, 1)
	go func() { served <- Serve(ctx, path, c, a) }()
	eventually(t, "the socket", func() bool {
		info, err := os.Stat(path)
		return err == nil && info.Mode().Perm() == 0o600
	})
	conn := connect(t, path)
	say(t, conn, FromApp{T: "restart"})
	eventually(t, "Close to be called", func() bool { return len(a.noted()) == 1 })
	cancel()
	if err := <-served; err != nil {
		t.Error(err)
	}
	wantCalls(t, a, "close", "start    ")
}

func TestAnExistingFolderBecomesPrivate(t *testing.T) {
	path := socketPath(t)
	if err := os.Mkdir(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	serveAt(t, path, New("claude", time.Now))
	info, err := os.Stat(filepath.Dir(path))
	if err != nil {
		t.Fatal(err)
	}
	if got := info.Mode().Perm(); got != 0o700 {
		t.Errorf("the folder is %o", got)
	}
}

func TestTheSocketIsPrivate(t *testing.T) {
	_, path := serve(t, New("claude", time.Now))
	for name, want := range map[string]os.FileMode{filepath.Dir(path): 0o700, path: 0o600} {
		info, err := os.Stat(name)
		if err != nil {
			t.Fatal(err)
		}
		if got := info.Mode().Perm(); got != want {
			t.Errorf("%s is %o, want %o", name, got, want)
		}
	}
}

func TestATooLongSocketPathIsNamed(t *testing.T) {
	dir := filepath.Dir(filepath.Dir(socketPath(t)))
	path := filepath.Join(dir, strings.Repeat("a", 104-len(dir)-1))
	c := New("claude", time.Now)
	err := Serve(t.Context(), path, c, &fakeAdapter{c: c})
	if err == nil || !strings.Contains(err.Error(), path) {
		t.Errorf("a path of %d bytes gave %v", len(path), err)
	}
}

func TestDialGivesUpOnAProgramThatHangs(t *testing.T) {
	was := handshakeTimeout
	handshakeTimeout = 50 * time.Millisecond
	t.Cleanup(func() { handshakeTimeout = was })
	path := socketPath(t)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	socket, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close()
	dialled := make(chan error, 1)
	go func() {
		_, err := Dial(context.Background(), path)
		dialled <- err
	}()
	select {
	case err := <-dialled:
		if err == nil {
			t.Fatal("connected to a program that never answered")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("still waiting for the program")
	}
}
