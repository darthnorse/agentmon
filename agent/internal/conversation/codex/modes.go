package codex

import (
	"encoding/json"
	"maps"
	"slices"
	"strings"

	"agentmon/agent/internal/conversation"
)

const (
	plansOnly   = "plan"
	SkipsChecks = "never/danger-full-access"
)

var usualModes = []conversation.Mode{
	{ID: "on-request/workspace-write", Name: "Works in this folder"},
	{ID: SkipsChecks, Name: "Skips all checks"},
	{ID: plansOnly, Name: "Plans only"},
}

// offered lists the modes to choose from. Those used so far are always among
// them, under their id if only the host's own settings give them.
func offered(used ...string) []conversation.Mode {
	modes := slices.Clone(usualModes)
	for _, id := range used {
		if id != "" && !offers(modes, id) {
			modes = append(modes, conversation.Mode{ID: id, Name: id})
		}
	}
	for i := range modes {
		modes[i].Unsafe = strings.HasSuffix(modes[i].ID, "/danger-full-access")
	}
	return modes
}

func offers(modes []conversation.Mode, id string) bool {
	return slices.ContainsFunc(modes, func(m conversation.Mode) bool { return m.ID == id })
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

// startMode is what Codex can be started with. The modes that it cannot are the
// host's own settings, which it then takes by itself, and plan.
func startMode(mode string) (policy, sandbox string, ok bool) {
	policy, sandbox, ok = strings.Cut(mode, "/")
	return policy, sandbox, ok && policy != "granular" && sandbox != "external-sandbox"
}

// InTerminal is the command that goes on with a conversation in a terminal.
func InTerminal(s conversation.Start) []string {
	command := []string{"codex"}
	if s.ID != "" {
		command = append(command, "resume", s.ID)
	}
	if policy, sandbox, ok := startMode(s.Mode); ok {
		command = append(command, "-a", policy, "-s", sandbox)
	}
	if s.Model != "" {
		command = append(command, "-m", s.Model)
	}
	return command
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

// chosenSettings are the user's, for the next turn. Empty is no choice. The mode
// is never plan, which leaves the permissions as they were.
type chosenSettings struct{ mode, model string }

type settings struct {
	chosen    chosenSettings
	modes     map[string]permissions // that Codex has reported
	unplanned string                 // the mode to go back to from plan
	plans     bool                   // the user is in plan mode
	planning  bool                   // Codex is
	effort    json.RawMessage
}

func (r *run) settled(s reported) {
	if s.Sandbox == nil {
		s.Sandbox, s.Effort = s.StartSandbox, s.StartEffort
	}
	r.effort = s.Effort
	follow := r.plans == r.planning
	r.planning = s.Collaboration.Mode == plansOnly
	if follow {
		r.plans = r.planning
	}
	now := permissions{s.Policy, s.Sandbox}
	mode := now.mode()
	if mode != "" {
		r.modes[mode] = now
		if r.chosen.mode == "" {
			r.unplanned = mode
		}
	}
	r.c.Update(func(state *conversation.State) {
		if s.Model != "" && r.chosen.model == "" {
			state.Model = s.Model
		}
	})
	r.showMode()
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
	if !offers(r.c.State().Modes, id) {
		return conversation.ErrNoChoice
	}
	r.choose(id)
	return nil
}

func (r *run) choose(mode string) {
	r.plans = mode == plansOnly
	if !r.plans {
		r.chosen.mode, r.unplanned = mode, mode
	}
	r.showMode()
}

func (r *run) showMode() {
	mode := r.unplanned
	if r.plans {
		mode = plansOnly
	}
	if mode != "" {
		modes := offered(append(slices.Sorted(maps.Keys(r.modes)), r.unplanned)...)
		r.c.Update(func(state *conversation.State) { state.Mode, state.Modes = mode, modes })
	}
}

// override adds what the user chose to the start of a turn.
func (r *run) override(turn map[string]any, chosen chosenSettings) {
	if chosen.model != "" {
		turn["model"] = chosen.model
	}
	if chosen.mode != "" {
		now, known := r.modes[chosen.mode]
		if !known {
			now = usual(chosen.mode)
		}
		turn["approvalPolicy"], turn["sandboxPolicy"] = now.Policy, now.Sandbox
	}
	if r.plans == r.planning && (!r.plans || chosen.model == "") {
		return
	}
	// This comes before the model above, so it has to name one too. The effort
	// belongs to the model.
	settings := map[string]any{"model": r.c.State().Model, "reasoning_effort": nil, "developer_instructions": nil}
	if chosen.model == "" && r.effort != nil {
		settings["reasoning_effort"] = r.effort
	}
	mode := "default"
	if r.plans {
		mode = plansOnly
	}
	turn["collaborationMode"] = map[string]any{"mode": mode, "settings": settings}
}
