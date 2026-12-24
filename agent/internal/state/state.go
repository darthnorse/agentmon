// Package state derives a coding-agent session/pane state from hook events, or
// takes it from the conversation that a pane is. It is pure (no tmux, no HTTP),
// in-memory, and safe for concurrent use.
package state

import (
	"cmp"
	"sort"
	"strings"
	"sync"
	"time"

	"agentmon/shared"
)

// Event is a parsed, correlated hook signal handed to the machine.
type Event struct {
	Target           string    // resolved config.Target.Label
	Pane             string    // tmux pane id, e.g. "%3"
	Name             string    // hook_event_name
	NotificationKind string    // notification_type (Notification only; else "")
	ClaudeSessionID  string    // session_id (UUID) — informational; legacy field name
	Mode             string    // permission_mode; "" if the event does not say
	Model            string    // "" if the event does not say
	Epoch            string    // $TMUX server pid; "" if unknown
	At               time.Time // event time; defaults to now() when zero
}

// Reported is what a conversation says about itself. The counters are its own,
// so they stay the same when the agent restarts.
type Reported struct {
	State          shared.State
	Turns, Changes uint64
	ID             string
	Since          time.Time // when the state began
}

// program is whether Claude or Codex runs in a terminal.
type program int

const (
	unseen  program = iota // as the login shell comes first after Keep
	running                // seen, or heard by a hook
	gone                   // until the next hook event, as another could follow
)

type paneState struct {
	Reported        bool // by a conversation: hook events do not count
	Program         program
	State           shared.State // "" until the first hook event after Keep
	LastEvent       string
	ClaudeSessionID string
	Mode, Model     string // from the last event of this ClaudeSessionID that had them
	Epoch           string
	TransitionSeq   uint64
	DoneSeq         uint64
	ChangedAt       time.Time
	UpdatedAt       time.Time
}

type key struct{ target, pane string }

// Machine holds current state per (target, pane).
type Machine struct {
	mu    sync.Mutex
	panes map[key]paneState
	now   func() time.Time
}

// New builds a Machine. now defaults to time.Now when nil.
func New(now func() time.Time) *Machine {
	if now == nil {
		now = time.Now
	}
	return &Machine{panes: map[key]paneState{}, now: now}
}

// derive maps a hook event to a state, or (_, false) to preserve the prior state.
func derive(name, notificationKind string) (shared.State, bool) {
	switch name {
	case "SessionStart":
		return shared.StateIdle, true
	case "UserPromptSubmit", "PreToolUse", "PostToolUse":
		return shared.StateWorking, true
	case "PermissionRequest":
		return shared.StateBlocked, true
	case "Notification":
		if strings.Contains(strings.ToLower(notificationKind), "permission") {
			return shared.StateBlocked, true
		}
		return shared.StateDone, true
	case "Stop":
		return shared.StateDone, true
	default: // SubagentStop and any unknown event preserve the prior state
		return "", false
	}
}

// Apply records the event and returns the new pane state plus whether it changed.
func (m *Machine) Apply(ev Event) (shared.State, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	k := key{ev.Target, ev.Pane}
	ps := m.panes[k] // zero value for a new pane (counters 0)
	if ps.Reported {
		return ps.State, false
	}
	prior := ps.State
	if prior == "" {
		prior = shared.StateUnknown
	}
	at := ev.At
	if at.IsZero() {
		at = m.now()
	}
	if ev.Name == "SessionEnd" {
		delete(m.panes, k) // counters die with the entry
		return shared.StateUnknown, prior != shared.StateUnknown
	}
	next := prior
	d, ok := derive(ev.Name, ev.NotificationKind)
	if ok {
		next = d
	}
	changed := next != prior
	if changed {
		ps.TransitionSeq++
		ps.ChangedAt = at
	}
	if ok && d == shared.StateDone { // every finished turn, incl. done→done
		ps.DoneSeq++
	}
	ps.State = next
	ps.LastEvent = ev.Name
	if ev.ClaudeSessionID != ps.ClaudeSessionID || ps.Program == gone {
		ps.Mode, ps.Model = "", ""
	}
	ps.Program = running
	ps.ClaudeSessionID = ev.ClaudeSessionID
	ps.Mode, ps.Model = cmp.Or(ev.Mode, ps.Mode), cmp.Or(ev.Model, ps.Model)
	ps.Epoch = ev.Epoch
	ps.UpdatedAt = at
	m.panes[k] = ps
	return next, changed
}

// Report sets the state of a pane that is a conversation. Hook events for the
// pane change nothing from then on, until Forget or Keep.
func (m *Machine) Report(target, pane string, s Reported) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.panes[key{target, pane}] = paneState{
		Reported:        true,
		State:           s.State,
		ClaudeSessionID: s.ID,
		TransitionSeq:   s.Changes,
		DoneSeq:         s.Turns,
		ChangedAt:       s.Since,
		UpdatedAt:       m.now(),
	}
}

// Forget removes a pane that is no longer a conversation. It leaves one that
// hooks have given a state since, as a terminal took its place.
func (m *Machine) Forget(target, pane string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if k := (key{target, pane}); m.panes[k].Reported {
		delete(m.panes, k)
	}
}

// Keep is for a pane whose conversation goes on in a terminal. What it was is
// Known until hooks say otherwise, as Claude tells its mode only with the first
// message. The pane has no state until then, and without hooks it never gets one.
func (m *Machine) Keep(target, pane, id, mode, model string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	k := key{target, pane}
	delete(m.panes, k)
	if id != "" {
		m.panes[k] = paneState{ClaudeSessionID: id, Mode: mode, Model: model, UpdatedAt: m.now()}
	}
}

// Known is what hooks, or Keep, said last about the conversation in a terminal.
// The mode can be out of date, as a change is only told with the next event. All
// are empty for a pane that is a conversation here, and once the program has left:
// Codex does not tell that it ends, nor before its first message that it runs.
func (m *Machine) Known(target, pane string) (id, mode, model string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	ps := m.panes[key{target, pane}]
	if ps.Reported || ps.Program == gone {
		return "", "", ""
	}
	return ps.ClaudeSessionID, ps.Mode, ps.Model
}

// Pane returns the current state for one pane (ok=false if never seen).
func (m *Machine) Pane(target, pane string) (shared.State, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	ps := m.panes[key{target, pane}]
	if ps.State == "" {
		return shared.StateUnknown, false
	}
	return ps.State, true
}

// Rollup reduces the known states of the given panes to one. Panes with no
// recorded state are excluded; no known panes → StateUnknown.
func (m *Machine) Rollup(target string, panes []string) shared.State {
	m.mu.Lock()
	defer m.mu.Unlock()
	var states []shared.State
	for _, p := range panes {
		if ps, ok := m.panes[key{target, p}]; ok {
			states = append(states, ps.State)
		}
	}
	return shared.RollUp(states...)
}

// Reconcile removes state for panes absent from a successful tmux discovery.
// Only entries last updated at or before observedBefore are eligible, so a hook
// that arrives while discovery is running is not deleted by the older snapshot.
// Other targets are untouched. live has all panes, and whether Claude or Codex
// runs in each. When it no longer does, nothing is Known, but the state stays:
// what an npm install runs is called node.
func (m *Machine) Reconcile(target string, live map[string]bool, observedBefore time.Time) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for k, ps := range m.panes {
		if k.target != target || ps.UpdatedAt.After(observedBefore) {
			continue
		}
		runs, found := live[k.pane]
		switch {
		case !found:
			delete(m.panes, k)
		case runs && ps.Program == unseen:
			ps.Program = running
			m.panes[k] = ps
		case !runs && ps.Program == running:
			ps.Program = gone
			m.panes[k] = ps
		}
	}
}

// Snapshot returns the per-pane state for all panes matching target (or all panes
// if target is ""). Results are sorted by target then pane for determinism.
func (m *Machine) Snapshot(target string) []shared.PaneState {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]shared.PaneState, 0, len(m.panes))
	for k, ps := range m.panes {
		if target != "" && k.target != target || ps.State == "" {
			continue
		}
		out = append(out, shared.PaneState{
			Target: k.target, Pane: k.pane, State: ps.State,
			TransitionSeq: ps.TransitionSeq, DoneSeq: ps.DoneSeq,
			Epoch: ps.Epoch, ClaudeSessionID: ps.ClaudeSessionID,
			LastChangeAt: ps.ChangedAt,
		})
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Target != out[j].Target {
			return out[i].Target < out[j].Target
		}
		return out[i].Pane < out[j].Pane
	})
	return out
}
