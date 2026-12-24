package conversation

import (
	"context"
	"encoding/json"
	"log"
	"sync"
	"time"

	"agentmon/agent/internal/state"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

// Watcher keeps a connection to each conversation and reports its status as the
// state of its pane.
type Watcher struct {
	machine *state.Machine

	mu      sync.Mutex
	watched map[paneKey]*watched
}

type paneKey struct{ target, id string }

type watched struct {
	mark      tmux.Mark
	ctx       context.Context // until the pane is no longer this conversation
	drop      context.CancelFunc
	connected bool           // or connecting
	last      state.Reported // over all connections
}

func NewWatcher(m *state.Machine) *Watcher {
	return &Watcher{machine: m, watched: map[paneKey]*watched{}}
}

// Sync takes all conversations of a target, by pane id. It connects to those
// without a connection, and forgets the panes that are not among them.
func (w *Watcher) Sync(target string, marks map[string]tmux.Mark) {
	w.mu.Lock()
	defer w.mu.Unlock()
	for p := range w.watched {
		if _, marked := marks[p.id]; p.target == target && !marked {
			w.drop(p)
		}
	}
	w.connect(target, marks)
}

// Connect is Sync for a list that may lack some conversations: it forgets none
// of those.
func (w *Watcher) Connect(target string, marks map[string]tmux.Mark) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.connect(target, marks)
}

func (w *Watcher) connect(target string, marks map[string]tmux.Mark) {
	for id, mark := range marks {
		p := paneKey{target, id}
		c := w.watched[p]
		if c != nil && c.mark != mark {
			w.drop(p)
			c = nil
		}
		if c == nil {
			c = &watched{mark: mark}
			c.ctx, c.drop = context.WithCancel(context.Background())
			w.watched[p] = c
		}
		if !c.connected {
			c.connected = true
			go w.watch(p, c)
		}
	}
}

func (w *Watcher) drop(p paneKey) {
	w.watched[p].drop()
	delete(w.watched, p)
	w.machine.Withdraw(p.target, p.id)
}

func (w *Watcher) watch(p paneKey, c *watched) {
	defer func() {
		w.mu.Lock()
		defer w.mu.Unlock()
		c.connected = false
	}()
	conn, err := Dial(c.ctx, c.mark.Socket)
	if err != nil {
		log.Printf("conversation: no status (target=%q pane=%q): %v", p.target, p.id, err)
		return
	}
	defer conn.Close()
	defer context.AfterFunc(c.ctx, func() { conn.Close() })()
	for {
		_, data, err := conn.ReadMessage()
		if err != nil {
			return
		}
		var m statusMessage
		if json.Unmarshal(data, &m) == nil && m.T == "state" {
			w.report(p, c, m)
		}
	}
}

func (w *Watcher) report(p paneKey, c *watched, m statusMessage) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if c.ctx.Err() != nil {
		return
	}
	c.last = m.after(c.last)
	w.machine.Report(p.target, p.id, c.last)
}

// statusMessage is what counts here of a StateMessage.
type statusMessage struct {
	T       string `json:"t"`
	ID      string `json:"id"`
	Status  string `json:"status"`
	Since   int64  `json:"since"`
	Turns   uint64 `json:"turns"`
	Changes uint64 `json:"changes"`
}

// after needs what was reported last, as the message does not say whether the
// conversation ended while working: only a turn that was counted since tells.
// One that had already ended when it was first seen is therefore idle.
func (m statusMessage) after(last state.Reported) state.Reported {
	now := state.Reported{State: shared.StateIdle, Turns: m.Turns, Changes: m.Changes, ID: m.ID, Since: time.Unix(m.Since, 0)}
	switch m.Status {
	case StatusWorking:
		now.State = shared.StateWorking
	case StatusWaiting:
		now.State = shared.StateBlocked
	case StatusDone:
		now.State = shared.StateDone
	case StatusEnded:
		seen := last.State != ""
		unchanged := last.State == shared.StateDone && m.Changes == last.Changes
		if seen && m.Turns > last.Turns || unchanged {
			now.State = shared.StateDone
		}
	}
	return now
}
