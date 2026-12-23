package codex

import (
	"encoding/json"
	"slices"
	"strings"

	"agentmon/agent/internal/conversation"
)

const (
	plansOnly   = "plan"
	skipsChecks = "never/danger-full-access"
)

var modeNames = map[string]string{
	"on-request/read-only":       "Read only",
	"on-request/workspace-write": "Works in this folder",
	skipsChecks:                  "Skips all checks",
	plansOnly:                    "Plans only",
}

// ModeName is what the user reads for a mode, which is the id itself for one
// that only the host's own settings give.
func ModeName(id string) string {
	if name := modeNames[id]; name != "" {
		return name
	}
	return id
}

// offered lists the modes to choose from. Those in use are always among them.
func offered(inUse ...string) []conversation.Mode {
	ids := []string{"on-request/read-only", "on-request/workspace-write", skipsChecks, plansOnly}
	for _, id := range inUse {
		if id != "" && !slices.Contains(ids, id) {
			ids = append(ids, id)
		}
	}
	modes := make([]conversation.Mode, len(ids))
	for i, id := range ids {
		modes[i] = conversation.Mode{ID: id, Name: ModeName(id), Unsafe: strings.HasSuffix(id, "/danger-full-access")}
	}
	return modes
}

// permissions are what a mode other than plan stands for. Codex takes back what
// it has reported, which can say more than the mode's id.
type permissions struct {
	Policy  json.RawMessage
	Sandbox json.RawMessage
}

var sandboxTypes = map[string]string{
	"read-only": "readOnly", "workspace-write": "workspaceWrite", "danger-full-access": "dangerFullAccess", "external-sandbox": "externalSandbox",
}

func usual(mode string) permissions {
	policy, sandbox, _ := strings.Cut(mode, "/")
	quoted, _ := json.Marshal(policy)
	object, _ := json.Marshal(map[string]string{"type": sandboxTypes[sandbox]})
	return permissions{quoted, object}
}

// mode is empty for what is not reported.
func (p permissions) mode() string {
	var policy string
	if json.Unmarshal(p.Policy, &policy) != nil {
		var detailed map[string]json.RawMessage
		json.Unmarshal(p.Policy, &detailed)
		for name := range detailed {
			policy = name
		}
	}
	var sandbox struct {
		Type string `json:"type"`
	}
	json.Unmarshal(p.Sandbox, &sandbox)
	if policy == "" || sandbox.Type == "" {
		return ""
	}
	for name, kind := range sandboxTypes {
		if kind == sandbox.Type {
			return policy + "/" + name
		}
	}
	return policy + "/" + sandbox.Type
}

// reported is what Codex says about its settings: in one form when a thread
// starts, and in another when they change.
type reported struct {
	Folder        string          `json:"cwd"`
	Model         string          `json:"model"`
	Policy        json.RawMessage `json:"approvalPolicy"`
	StartSandbox  json.RawMessage `json:"sandbox"`
	Sandbox       json.RawMessage `json:"sandboxPolicy"`
	StartEffort   json.RawMessage `json:"reasoningEffort"`
	Effort        json.RawMessage `json:"effort"`
	Collaboration struct {
		Mode string `json:"mode"`
	} `json:"collaborationMode"`
}

// chosenSettings are the user's, for the next turn. Empty is no choice.
type chosenSettings struct{ mode, model string }

type settings struct {
	chosen    chosenSettings
	modes     map[string]permissions // that Codex has reported
	unplanned string                 // the mode to go back to from plan
	planning  bool                   // Codex is in plan mode
	effort    json.RawMessage
}

func (r *run) settled(s reported) {
	if s.Sandbox == nil {
		s.Sandbox, s.Effort = s.StartSandbox, s.StartEffort
	}
	r.effort = s.Effort
	r.planning = s.Collaboration.Mode == plansOnly
	now := permissions{s.Policy, s.Sandbox}
	mode := now.mode()
	if mode != "" {
		r.modes[mode] = now
	}
	r.c.Update(func(state *conversation.State) {
		if s.Model != "" && r.chosen.model == "" {
			state.Model = s.Model
		}
		if mode == "" || r.chosen.mode != "" {
			return
		}
		r.unplanned, state.Mode = mode, mode
		if r.planning {
			state.Mode = plansOnly
		}
		state.Modes = offered(mode)
	})
}

func (r *run) setModel(id string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.chosen.model = id
	r.c.Update(func(state *conversation.State) { state.Model = id })
}

func (r *run) setMode(id string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !slices.ContainsFunc(r.c.State().Modes, func(m conversation.Mode) bool { return m.ID == id }) {
		return conversation.ErrNoChoice
	}
	r.choose(id)
	return nil
}

func (r *run) choose(mode string) {
	r.chosen.mode = mode
	if mode != plansOnly {
		r.unplanned = mode
	}
	r.c.Update(func(state *conversation.State) { state.Mode, state.Modes = mode, offered(r.unplanned, mode) })
}

// override adds what the user chose to the start of a turn.
func (r *run) override(turn map[string]any, chosen chosenSettings) {
	if chosen.model != "" {
		turn["model"] = chosen.model
	}
	if chosen.mode != "" && chosen.mode != plansOnly {
		now, known := r.modes[chosen.mode]
		if !known {
			now = usual(chosen.mode)
		}
		turn["approvalPolicy"], turn["sandboxPolicy"] = now.Policy, now.Sandbox
	}
	if !r.planning && chosen.mode != plansOnly || chosen == (chosenSettings{}) {
		return
	}
	// This comes before the model above, so it has to name one too. The effort
	// belongs to the model.
	settings := map[string]any{"model": r.c.State().Model, "reasoning_effort": nil, "developer_instructions": nil}
	if chosen.model == "" && r.effort != nil {
		settings["reasoning_effort"] = r.effort
	}
	mode := "default"
	if chosen.mode == plansOnly || chosen.mode == "" {
		mode = plansOnly
	}
	turn["collaborationMode"] = map[string]any{"mode": mode, "settings": settings}
}
