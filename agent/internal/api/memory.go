package api

import (
	"context"
	"log"
	"net/url"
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
	read map[string]bool // targets whose panes were read
}

// knownOf is empty unless what is known is that of the program in the pane.
func knownOf(m *state.Machine, target string, pane shared.Pane) state.Known {
	known, heard := m.Known(target, pane.ID)
	if pane.Conversation != "" || !isAgent(pane.Command) || agents[pane.Command].startIsHeard && !heard {
		return state.Known{}
	}
	return known
}

func (o *memory) update(ctx context.Context, t config.Target, found tmux.Discovery) {
	o.mu.Lock()
	defer o.mu.Unlock()
	for _, session := range found.Sessions {
		for _, window := range session.Windows {
			for _, pane := range window.Panes {
				if err := o.updatePane(ctx, t, pane, found.Known[pane.ID]); err != nil {
					log.Printf("sessions: what is known of a terminal (target=%q pane=%q): %v", t.Label, pane.ID, err)
				}
			}
		}
	}
	// Only once: later, a pane that the machine knows nothing of has said so itself.
	o.read[t.Label] = o.read[t.Label] || !found.Partial
}

func (o *memory) updatePane(ctx context.Context, t config.Target, pane shared.Pane, text string) error {
	program, kept := decodeKnown(text)
	now := knownOf(o.m, t.Label, pane)
	if now == kept {
		return nil
	}
	if now.ID == "" && (o.read[t.Label] || !isAgent(pane.Command) || pane.Conversation != "") {
		return tmux.Remember(ctx, o.run, t.SocketName, pane.ID, "")
	}
	running, err := tmux.Foreground(ctx, o.run, t.SocketName, pane.ID)
	if err != nil {
		return err
	}
	if now.ID != "" {
		return tmux.Remember(ctx, o.run, t.SocketName, pane.ID, encodeKnown(running, now))
	}
	if running != program {
		return tmux.Remember(ctx, o.run, t.SocketName, pane.ID, "")
	}
	o.m.Restore(t.Label, pane.ID, kept)
	return nil
}

func encodeKnown(program string, k state.Known) string {
	return url.Values{"program": {program}, "id": {k.ID}, "mode": {k.Mode}, "model": {k.Model}, "effort": {k.Effort}}.Encode()
}

func decodeKnown(text string) (program string, k state.Known) {
	v, _ := url.ParseQuery(text)
	return v.Get("program"), state.Known{ID: v.Get("id"), Mode: v.Get("mode"), Model: v.Get("model"), Effort: v.Get("effort")}
}
