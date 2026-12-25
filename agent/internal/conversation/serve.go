package conversation

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/gorilla/websocket"

	"agentmon/shared"
)

// Adapter speaks to one program. It calls the Conversation as things happen,
// and the status follows what the program reports, not what was sent to it. It
// cancels the requests that wait when the turn is stopped or the program ends.
//
// Its methods are called one at a time, so they must not wait for a turn to
// end, and writing to the program must have a time limit: while one blocks,
// nobody can stop or quit. Before a Start has succeeded, and after one that
// failed, only Start and Close are called. The text of an error is shown to the
// user.
type Adapter interface {
	// Start starts the program: a new conversation, or a resumed one when
	// Start.ID is set. It is called again on the same Adapter after Close,
	// with the conversation's current id, folder, model, mode and effort. It gives the
	// history to Restore, its items under the ids they had, and sets the status.
	// User's items that are unread after that are given to Send again. The list
	// of tasks is empty, and those in the history are not put in it: they ended
	// with their program. When ctx ends the program is closed as by Close, at
	// any time, so that a method that waits for it returns.
	Start(ctx context.Context, s Start) error
	// Send puts the user's item under this id, unread, and then writes to the
	// program: the other way round, the item could replace the one that a quick
	// report has just marked as read. If it fails, Send takes the item back with
	// Remove, as a repeated send is recognised by its item. The error is a
	// Refusal if the program goes on and would only refuse the message again.
	Send(id, text string) error
	// Answer answers a waiting request and calls Resolve for it before it
	// returns, for questions with the answers that the program got. The choice
	// "refuse" means that the user sent a message instead; the program has been
	// given that message already.
	Answer(id string, a Answer) error
	// Stop interrupts the turn, and leaves the tasks.
	Stop() error
	// StopTask ends one task that is listed as running, and leaves the others. It
	// returns once the program has confirmed that. The task gets its end with
	// PutTask, like one that ended by itself.
	StopTask(id string) error
	// Output is the end of what a listed shell has written, made with OutputEnd
	// or ReadOutputEnd. It may be called after the program has ended.
	Output(id string) (string, error)
	SetModel(value string) error
	SetMode(value string) error
	SetEffort(value string) error
	// Close ends the program and waits until it has gone, which may already be
	// so. The caller sets the status.
	Close()
}

// Refusal is why something was not done, by a program or a conversation that goes
// on as before.
type Refusal string

func (r Refusal) Error() string { return string(r) }

type Answer struct {
	Choice  string
	Answers [][]string
}

// maxSocketPath is what macOS allows; Linux allows a few bytes more.
const maxSocketPath = 103

// Shown to the user as they are.
var (
	ErrBusy   = Refusal("The agent is working or waiting for an answer.")
	errEnded  = errors.New("The agent is not running.")
	errTasks  = errors.New("Background tasks are still running.")
	errUnread = errors.New("A message has not been read yet.")
)

type server struct {
	c *Conversation
	a Adapter

	// acting is held from checking what the conversation is doing until the
	// adapter has acted on it, across all connections.
	acting sync.Mutex
	over   bool // guarded by acting: the adapter must not be called again
	// unopened is the id that the program was given, until it has started with it
	// once. Guarded by acting.
	unopened string

	ctx context.Context // of the programs
}

// Serve accepts connections on a unix socket until ctx ends, and then removes
// the socket. Every request is upgraded to a WebSocket. Once Serve returns it
// makes no more calls to the adapter; closing it is left to the caller.
func Serve(ctx context.Context, path string, c *Conversation, a Adapter) error {
	return (&server{c: c, a: a}).serve(ctx, path, func() {})
}

// serve accepts connections while begin runs, and lets them act after it.
func (s *server) serve(ctx context.Context, path string, begin func()) error {
	if len(path) > maxSocketPath {
		return fmt.Errorf("socket path is longer than %d bytes: %s", maxSocketPath, path)
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	if err := os.Chmod(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	socket, err := net.Listen("unix", path)
	if err != nil {
		return err
	}
	if err := os.Chmod(path, 0o600); err != nil {
		socket.Close()
		return err
	}
	s.ctx = ctx
	s.acting.Lock()
	go func() {
		defer s.acting.Unlock()
		begin()
	}()
	defer func() {
		s.acting.Lock()
		defer s.acting.Unlock()
		s.over = true
	}()
	web := &http.Server{
		Handler:     http.HandlerFunc(s.connect),
		BaseContext: func(net.Listener) context.Context { return ctx },
	}
	defer context.AfterFunc(ctx, func() { web.Close() })()
	if err := web.Serve(socket); ctx.Err() == nil {
		return err
	}
	return nil
}

func (s *server) connect(w http.ResponseWriter, r *http.Request) {
	upgrader := websocket.Upgrader{}
	conn, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer conn.Close()
	conn.SetReadLimit(shared.MaxAppMessage)

	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	l := s.c.listen()
	defer s.c.leave(l)
	go s.write(ctx, conn, l)

	for {
		_, data, err := conn.ReadMessage()
		if err != nil {
			return
		}
		var m FromApp
		if json.Unmarshal(data, &m) == nil {
			s.handle(conn, l, m)
		}
	}
}

// write gives a connection everything that waits for it under one deadline, so
// one that stops reading, or cannot keep up, is closed and its queue freed.
func (s *server) write(ctx context.Context, conn *websocket.Conn, l *listener) {
	defer conn.Close()
	for {
		select {
		case <-ctx.Done():
			return
		case <-l.wake:
		}
		conn.SetWriteDeadline(time.Now().Add(s.c.patience))
		for _, data := range l.take() {
			if err := conn.WriteMessage(websocket.TextMessage, data); err != nil {
				return
			}
		}
	}
}

func (s *server) handle(conn *websocket.Conn, l *listener, m FromApp) {
	var act func() error
	switch m.T {
	case "older":
		s.c.older(l, m.Before)
	case "open":
		s.c.open(l, m.ID)
	case "send":
		act = func() error { return s.send(l, m.ID, m.Text) }
	case "answer":
		act = func() error { return s.answer(m.ID, Answer{Choice: m.Choice, Answers: m.Answers}) }
	case "stop":
		act = s.unlessEnded(s.a.Stop)
	case "restart":
		act = func() error { return s.restart(m.Stop) }
	case "stopTask":
		act = func() error { return s.stopTask(m.ID) }
	case "output":
		act = func() error { return s.output(l, m.ID) }
	case "model":
		act = s.unlessEnded(func() error { return s.a.SetModel(m.Value) })
	case "mode":
		act = s.unlessEnded(func() error { return s.a.SetMode(m.Value) })
	case "effort":
		act = s.unlessEnded(func() error { return s.a.SetEffort(m.Value) })
	case "quit":
		act = func() error { return s.quit(conn, l, m.Stop) }
	}
	if act == nil {
		return
	}
	s.acting.Lock()
	defer s.acting.Unlock()
	err := errEnded
	if !s.over || m.T == "quit" {
		err = act()
	}
	if err != nil {
		s.refuse(l, m.ID, err)
	}
}

func (s *server) unlessEnded(act func() error) func() error {
	return func() error {
		if s.c.State().Status == StatusEnded {
			return errEnded
		}
		return act()
	}
}

func (s *server) refuse(l *listener, id string, err error) {
	s.c.reply(l, RefusedMessage{T: "refused", ID: id, Reason: err.Error()})
}

func (s *server) send(l *listener, id, text string) error {
	if s.c.has(id) {
		return nil
	}
	if s.c.State().Status == StatusEnded {
		return errEnded
	}
	waiting := s.c.Waiting()
	if err := s.a.Send(id, text); err != nil {
		return err
	}
	for _, request := range waiting {
		if err := s.answer(request.ID, Answer{Choice: "refuse"}); err != nil {
			s.refuse(l, request.ID, err)
		}
	}
	return nil
}

func (s *server) answer(id string, a Answer) error {
	if !s.c.isWaiting(id) {
		return ErrNotWaiting
	}
	return s.a.Answer(id, a)
}

func (s *server) stopTask(id string) error {
	if t, _ := s.c.Task(id); t.State != TaskRunning {
		return errNoTask
	}
	return s.a.StopTask(id)
}

func (s *server) output(l *listener, id string) error {
	if t, _ := s.c.Task(id); t.Kind != "shell" {
		return ErrNoOutput
	}
	text, err := s.a.Output(id)
	if err != nil {
		return err
	}
	s.c.reply(l, TextMessage{T: "output", ID: id, Text: text})
	return nil
}

func (s *server) restart(stop bool) error {
	if err := s.close(stop); err != nil {
		return err
	}
	s.c.Update(func(state *State) { state.Tasks = nil })
	if !s.start(s.c.State().Start) {
		return nil
	}
	return s.sendUnread()
}

func (s *server) close(stop bool) error {
	if !stop && s.c.busy() {
		return ErrBusy
	}
	if !stop && s.c.tasksRun() {
		return errTasks
	}
	s.a.Close()
	if s.c.State().Status == StatusWorking {
		// Ending while working would count a turn, which alerts the user.
		s.c.SetStatus(StatusIdle)
	}
	return nil
}

func (s *server) start(first Start) (started bool) {
	if err := s.a.Start(s.ctx, first); err != nil {
		s.c.Update(func(state *State) { state.EndedBecause = err.Error() })
		s.c.SetStatus(StatusEnded)
		return false
	}
	s.unopened = ""
	return true
}

// sendUnread sends what the program had not read when it ended. A message that
// it does not get this time either stays in the list for the next start.
func (s *server) sendUnread() error {
	var failed error
	for _, item := range s.c.unread() {
		err := s.a.Send(item.ID, item.Text)
		if errors.As(err, new(Refusal)) {
			s.c.NotSent(item.Text, err)
		} else if err != nil {
			s.c.Put(item)
			failed = err
		}
	}
	return failed
}

// quit may be repeated, as the agent does when it failed to go on after it. Its
// answer has no id if there is nothing to resume. That is not known of a
// conversation that never opened, which keeps the id it was given.
func (s *server) quit(conn *websocket.Conn, l *listener, stop bool) error {
	if conn.WriteControl(websocket.PingMessage, nil, time.Now().Add(time.Second)) != nil {
		// The agent gave up while this waited its turn, and will not put anything
		// else in the pane.
		return nil
	}
	if !s.over {
		if !stop && len(s.c.unread()) > 0 {
			return errUnread // it would be lost, where a restart sends it
		}
		if err := s.close(stop); err != nil {
			return err
		}
		s.over = true
		s.c.SetStatus(StatusEnded)
	}
	answer := QuitMessage{T: "quit", Start: s.c.State().Start}
	if !s.c.begun() {
		answer.ID = s.unopened
	}
	s.c.reply(l, answer)
	return nil
}
