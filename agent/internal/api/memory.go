package api

import (
	"context"
	"encoding/json"
	"log"
	"sync"

	"agentmon/agent/internal/config"
	"agentmon/agent/internal/state"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

// memory keeps what the machine knows of the terminals on their panes, where it
// outlives the agent. The hub lists the sessions all the time, so that is when it
// is brought up to date.
type memory struct {
	run tmux.Runner
	m   *state.Machine

	mu   sync.Mutex
	read map[string]bool // targets whose panes were all read
}

// record is what is kept on a pane.
type record struct {
	Program string // its process group: what is known is not that of another one
	state.Known
}

func recordOf(text string) (r record) {
	json.Unmarshal([]byte(text), &r)
	return r
}

// isOfForeground is whether the program that it was kept for still runs in the pane.
func (r record) isOfForeground(ctx context.Context, run tmux.Runner, socket, pane string) (bool, error) {
	running, err := tmux.Foreground(ctx, run, socket, pane)
	return running == r.Program, err
}

// runsAgent is whether Claude or Codex runs here as a terminal.
func runsAgent(pane shared.Pane) bool { return pane.Conversation == "" && isAgent(pane.Command) }

func (o *memory) update(ctx context.Context, t config.Target, found tmux.Discovery) {
	o.mu.Lock()
	defer o.mu.Unlock()
	all := !found.Partial
	for _, session := range found.Sessions {
		for _, window := range session.Windows {
			for _, pane := range window.Panes {
				if err := o.updatePane(ctx, t, pane, found.Known[pane.ID]); err != nil {
					log.Printf("sessions: what is known of a terminal (target=%q pane=%q): %v", t.Label, pane.ID, err)
					all = false
				}
			}
		}
	}
	o.read[t.Label] = o.read[t.Label] || all
}

func (o *memory) updatePane(ctx context.Context, t config.Target, pane shared.Pane, text string) error {
	kept := recordOf(text)
	var now state.Known
	if runsAgent(pane) {
		// Only at first: later, a pane that the machine knows nothing of has said so itself.
		if kept.ID != "" && !o.read[t.Label] {
			same, err := kept.isOfForeground(ctx, o.run, t.SocketName, pane.ID)
			if err != nil {
				return err
			}
			if same {
				o.m.Restore(t.Label, pane.ID, kept.Known)
			} else {
				kept = record{}
			}
		}
		now = o.m.Known(t.Label, pane.ID)
	}
	if now.ID == "" {
		if text == "" {
			return nil
		}
		return tmux.Remember(ctx, o.run, t.SocketName, pane.ID, "")
	}
	if now == kept.Known {
		return nil
	}
	running, err := tmux.Foreground(ctx, o.run, t.SocketName, pane.ID)
	if err != nil {
		return err
	}
	data, _ := json.Marshal(record{running, now})
	return tmux.Remember(ctx, o.run, t.SocketName, pane.ID, string(data))
}
