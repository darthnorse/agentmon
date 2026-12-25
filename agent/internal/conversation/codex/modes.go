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

// effortSetting is how Codex takes an effort when it starts.
const effortSetting = "model_reasoning_effort"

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
		modes[i].Unsafe = unsafe(modes[i].ID)
	}
	return modes
}

func unsafe(mode string) bool { return strings.HasSuffix(mode, "/danger-full-access") }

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
	mode := s.Mode
	if mode == plansOnly {
		// It cannot start in plan mode, and would take the permissions of the last turn.
		mode = "on-request/read-only"
	}
	if policy, sandbox, ok := startMode(mode); ok {
		command = append(command, "-a", policy, "-s", sandbox)
	}
	if s.Model != "" {
		command = append(command, "-m", s.Model)
	}
	if s.Effort != "" {
		command = append(command, "-c", effortSetting+"="+s.Effort)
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
	StartEffort   string          `json:"reasoningEffort"`
	Effort        string          `json:"effort"`
	Collaboration struct {
		Mode string `json:"mode"`
	} `json:"collaborationMode"`
}

// chosenSettings are the user's, for the next turn. Empty is no choice. The mode
// is never plan, which leaves the permissions as they were, unless those are unsafe.
type chosenSettings struct{ mode, model, effort string }

type settings struct {
	chosen    chosenSettings
	modes     map[string]permissions // that Codex has reported
	unplanned string                 // the mode to go back to from plan
	plans     bool                   // the user is in plan mode
	planning  bool                   // Codex is
}

func (r *run) settled(s reported) {
	if s.Sandbox == nil {
		s.Sandbox, s.Effort = s.StartSandbox, s.StartEffort
	}
	follow := r.plans == r.planning
	r.planning = s.Collaboration.Mode == plansOnly
	if follow {
		r.plans = r.planning
	}
	now := permissions{s.Policy, s.Sandbox}
	mode := now.mode()
	if mode != "" {
		r.modes[mode] = now
		if r.chosen.mode == "" && !r.plansSafely() {
			r.unplanned = mode
		}
	}
	r.c.Update(func(state *conversation.State) {
		if s.Model != "" && r.chosen.model == "" {
			state.Model = s.Model
		}
		if r.chosen.effort == "" {
			state.Effort = s.Effort
		}
	})
	r.showMode()
}

func (r *run) setModel(id string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.chosen.model = id
	now := r.c.State()
	if !lists(now.Models, id, now.Effort) {
		r.chosen.effort, now.Effort = "", ""
	}
	r.tellLater()
	r.c.Update(func(state *conversation.State) { state.Model, state.Effort = id, now.Effort })
}

func lists(models []conversation.Model, id, effort string) bool {
	return slices.ContainsFunc(models, func(m conversation.Model) bool { return m.ID == id && slices.Contains(m.Efforts, effort) })
}

func (r *run) setEffort(value string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if now := r.c.State(); !lists(now.Models, now.Model, value) {
		return conversation.ErrNoChoice
	}
	r.chosen.effort = value
	r.tellLater()
	r.c.Update(func(state *conversation.State) { state.Effort = value })
	return nil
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

// plansSafely is true while plan mode has other permissions than the mode to go
// back to: planning must not skip the checks.
func (r *run) plansSafely() bool { return r.plans && unsafe(r.unplanned) }

// tellLater says whether the turn that runs goes on without what was chosen.
func (r *run) tellLater() {
	later := r.turn != "" && (r.chosen != chosenSettings{} || r.plans != r.planning)
	if later != r.c.State().AppliesLater {
		r.c.Update(func(state *conversation.State) { state.AppliesLater = later })
	}
}

func (r *run) showMode() {
	r.tellLater()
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
	if chosen.effort != "" {
		turn["effort"] = chosen.effort
	}
	permits := chosen.mode
	if r.plansSafely() {
		permits = usualModes[0].ID
	}
	if permits != "" {
		now, known := r.modes[permits]
		if !known {
			now = usual(permits)
		}
		turn["approvalPolicy"], turn["sandboxPolicy"] = now.Policy, now.Sandbox
	}
	if r.plans == r.planning && (!r.plans || chosen.model == "" && chosen.effort == "") {
		return
	}
	// This comes before the model and the effort above, so it has to name them too.
	// An effort that was not chosen belongs to the model.
	now := r.c.State()
	settings := map[string]any{"model": now.Model, "reasoning_effort": nil, "developer_instructions": nil}
	if chosen.effort != "" {
		settings["reasoning_effort"] = chosen.effort
	} else if chosen.model == "" && now.Effort != "" {
		settings["reasoning_effort"] = now.Effort
	}
	mode := "default"
	if r.plans {
		mode = plansOnly
	}
	turn["collaborationMode"] = map[string]any{"mode": mode, "settings": settings}
}
