// Package codex speaks to Codex through codex app-server.
package codex

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"sync"
	"time"

	"agentmon/agent/internal/conversation"
)

// Shown to the user as they are.
var (
	errNotRunning = errors.New("Codex is not running.")
	errNoAnswer   = errors.New("Codex did not answer.")
)

type adapter struct {
	c        *conversation.Conversation
	command  string
	patience time.Duration // for Codex to take a message, to answer, and to end
	loading  time.Duration // for each answer while it starts

	run   *run   // nil unless the last start succeeded
	empty string // id of a thread without a message, which Codex cannot resume
	shown bool   // the conversation has the thread's items

	// Of the last run, as a start is only told that the mode is plan.
	unplanned string
	modes     map[string]permissions
}

// New returns an adapter that runs command, the name or path of Codex.
func New(c *conversation.Conversation, command string) conversation.Adapter {
	return &adapter{c: c, command: command, patience: 5 * time.Second, loading: 30 * time.Second}
}

func (a *adapter) Start(ctx context.Context, s conversation.Start) error {
	if r := a.run; r != nil {
		r.mu.Lock()
		if r.recorded {
			a.empty = ""
		}
		a.unplanned, a.modes = r.unplanned, r.modes
		r.mu.Unlock()
	}
	a.run = nil
	// Also when it fails: these are what the next start is given.
	a.c.Update(func(state *conversation.State) {
		state.ID, state.Folder, state.Model, state.Mode = s.ID, s.Folder, s.Model, s.Mode
		state.Modes = offered(s.Mode)
	})
	resumed := s.ID != "" && s.ID != a.empty
	process, err := conversation.StartProcess("Codex", s.Folder, nil, a.command, "app-server")
	if err != nil {
		return err
	}
	r := &run{
		c: a.c, process: process, gone: make(chan struct{}), sent: map[string]func(message){}, asked: conversation.NewAsked[*request](a.c),
		items: newItems(a.c.Put), files: map[[2]string][]change{}, settings: settings{modes: map[string]permissions{}, unplanned: a.unplanned}, skills: map[string]string{}, shown: a.shown,
		tasks: tasks{outputs: map[string]string{}, stopping: map[string]bool{}},
	}
	maps.Copy(r.modes, a.modes)
	go r.listen()
	context.AfterFunc(ctx, func() { r.close(a.patience) })
	err = r.open(s, resumed, a.loading)
	a.shown = r.shown
	if err != nil {
		r.close(a.patience)
		if r.reason != "" {
			return errors.New(r.reason)
		}
		return err
	}
	if !resumed {
		a.empty = r.thread
	}
	a.run = r
	r.askWhatCanBeChosen(a.c.State().Folder, a.patience)
	return nil
}

func (a *adapter) Send(id, text string) error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.send(id, text, a.patience)
}

func (a *adapter) Stop() error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.stop(a.patience)
}

func (a *adapter) Answer(id string, answer conversation.Answer) error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.answer(id, answer, a.patience)
}

func (a *adapter) StopTask(id string) error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.stopTask(id, a.patience)
}

func (a *adapter) Output(id string) (string, error) {
	if a.run == nil {
		return "", errNotRunning
	}
	return a.run.output(id), nil
}

func (a *adapter) SetModel(value string) error {
	if a.run == nil {
		return errNotRunning
	}
	a.run.setModel(value)
	return nil
}

func (a *adapter) SetMode(value string) error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.setMode(value)
}

func (a *adapter) Close() {
	if a.run != nil {
		a.run.close(a.patience)
	}
}

// run is one process, from its start to its end.
type run struct {
	c       *conversation.Conversation
	process *conversation.Process
	gone    chan struct{} // closed once it says nothing more to the conversation

	delivering sync.Mutex // held while a message is brought to a turn

	mu       sync.Mutex
	thread   string
	turn     string // id of the one that runs, or empty
	stopped  string // id of the turn that the user stopped last
	recorded bool   // the thread has a message
	shown    bool   // the conversation has the thread's items
	unread   []*said
	asked    conversation.Asked[*request]
	sent     map[string]func(message) // our requests that Codex has not answered
	calls    int
	files    map[[2]string][]change // of the fileChange items that run, by thread and item
	plan     *item                  // of the running turn
	skills   map[string]string      // paths, by name
	opened   bool                   // the start has succeeded
	closing  bool
	reason   string // why it ended by itself
	tasks
	settings
	items
}

func (r *run) close(patience time.Duration) {
	r.mu.Lock()
	r.closing = true
	r.mu.Unlock()
	r.process.Close(patience, r.gone)
}

func (r *run) listen() {
	defer close(r.gone)
	reason := r.process.Read(func(line []byte) {
		// An error is ignored: a field of an unexpected type stays empty while
		// the others are read, and what is not JSON gives an empty message.
		var m message
		json.Unmarshal(line, &m)
		r.mu.Lock()
		defer r.mu.Unlock()
		if !r.closing {
			r.handle(m)
		}
	})
	r.mu.Lock()
	defer r.mu.Unlock()
	r.steps.EndAll()
	r.asked.End()
	if r.closing {
		return
	}
	r.reason = reason
	if r.opened {
		r.notice(conversation.NewID(), fmt.Sprintf("Codex ended: %s", reason), "restart")
		r.c.Update(func(state *conversation.State) { state.EndedBecause = reason })
		r.c.SetStatus(conversation.StatusEnded)
	}
}

// message is any message from Codex: a notification, a request if it also has an
// id, or an answer if it has no method.
type message struct {
	ID     json.RawMessage `json:"id"`
	Method string          `json:"method"`
	Params json.RawMessage `json:"params"`
	Result json.RawMessage `json:"result"`
	Error  *struct {
		Message string `json:"message"`
	} `json:"error"`
}

type params struct {
	Thread    string          `json:"threadId"`
	TurnID    string          `json:"turnId"`
	Turn      turn            `json:"turn"`
	Item      item            `json:"item"`
	ItemID    string          `json:"itemId"`
	Delta     string          `json:"delta"`
	Changes   []change        `json:"changes"`
	Message   string          `json:"message"`
	RequestID json.RawMessage `json:"requestId"`
	Settings  reported        `json:"threadSettings"`
}

func (r *run) handle(m message) {
	switch {
	case m.Method == "":
		if answered := r.sent[string(m.ID)]; answered != nil {
			delete(r.sent, string(m.ID))
			answered(m)
		}
	case m.ID != nil:
		r.asks(m)
	default:
		var p params
		json.Unmarshal(m.Params, &p)
		r.reports(m.Method, p)
	}
}

func (r *run) reports(method string, p params) {
	switch {
	case method == "serverRequest/resolved":
		r.withdrawn(p.RequestID)
	case method == "item/started" && p.Item.Type == "fileChange":
		r.files[[2]string{p.Thread, p.Item.ID}] = p.Item.Changes
	case method == "item/fileChange/patchUpdated":
		r.files[[2]string{p.Thread, p.ItemID}] = p.Changes
	case method == "item/completed":
		delete(r.files, [2]string{p.Thread, p.Item.ID})
	case method == "warning" && p.Thread == "":
		r.notice(conversation.NewID(), p.Message, "")
	}
	if p.Thread != r.thread {
		if method == "turn/completed" {
			r.steps.HelperEnded(p.Thread, p.Turn.Status != "completed")
		}
		return
	}
	switch method {
	case "turn/started":
		r.turn = p.Turn.ID
		r.asked.Turn(conversation.StatusWorking)
	case "turn/completed":
		r.turnEnded(p.Turn)
	case "item/started":
		r.goesOn()
		r.started(p.TurnID, p.Item)
		if p.TurnID == r.stopped && p.Item.Process != "" {
			go r.terminate(p.Item.Process, time.Second)
		}
	case "item/agentMessage/delta":
		r.write(p.ItemID, p.Delta)
	case "item/completed":
		switch {
		case p.Item.asks():
			r.asksQuestions(p.Item)
		case p.Item.Type == "plan":
			r.plan = &p.Item
		default:
			r.completed(p.TurnID, p.Item)
			r.taskEnded(p.Item)
		}
	case "item/commandExecution/outputDelta":
		r.outputs[p.ItemID] = conversation.OutputEnd(r.outputs[p.ItemID] + p.Delta)
	case "thread/settings/updated":
		r.settled(p.Settings)
	case "warning", "guardianWarning":
		r.notice(conversation.NewID(), p.Message, "")
	}
	if p.Item.Type == "userMessage" {
		r.recorded = true
		r.read(p.Item.ClientID)
	}
}

func (r *run) write(id, text string) {
	if id == r.writing {
		r.c.Append(id, text)
		return
	}
	r.writing = id
	r.steps.CloseGroup()
	r.put(conversation.Item{ID: id, Kind: "text", Text: text})
}

func (r *run) turnEnded(t turn) {
	r.listTasks(func(c command) bool { return c.turn == t.ID })
	r.endTurn(t, t.ID == r.stopped)
	r.turn = ""
	status := conversation.StatusDone
	if t.Status == "interrupted" {
		r.notice(noticeID(t), "Stopped", "")
		status = conversation.StatusIdle
	}
	if r.plan != nil {
		r.asksAboutPlan(*r.plan, t.Status == "completed")
		r.plan = nil
	}
	for _, q := range r.asked.All() {
		if q.id == nil {
			status = conversation.StatusIdle // the user is called to answer instead
		}
	}
	r.sendLost(t.ID)
	r.asked.Turn(status)
}
