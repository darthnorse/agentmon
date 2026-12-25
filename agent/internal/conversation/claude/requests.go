package claude

import (
	"bytes"
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"agentmon/agent/internal/conversation"
)

// Tools with which Claude asks the user something. They have a card of their
// own instead of a step.
const (
	questionTool = "AskUserQuestion"
	planTool     = "ExitPlanMode"
)

const (
	doesNotKnow = "Claude asked for something this version of AgentMon doesn't know."
	noReason    = "Claude Code warns that this may be dangerous."
)

// Shown to the user as they are.
var (
	errNoAnswer = errors.New("Claude did not answer.")
	errRefused  = errors.New("Claude refused this.")
)

// request is one that Claude makes, and waits with until it is answered.
type request struct {
	Subtype     string            `json:"subtype"`
	Tool        string            `json:"tool_name"`
	ToolUseID   string            `json:"tool_use_id"`
	Input       json.RawMessage   `json:"input"`
	Description string            `json:"description"`
	Reason      string            `json:"decision_reason"`
	ReasonType  string            `json:"decision_reason_type"`
	Suggestions []json.RawMessage `json:"permission_suggestions"`
	NoRule      bool              `json:"suppress_always_allow_rule"`
	Approvable  json.RawMessage   `json:"classifier_approvable"`

	id   string
	card *conversation.Request // nil if this version does not know what it asks
}

type question struct {
	Text    string `json:"question"`
	Title   string `json:"header"`
	Several bool   `json:"multiSelect"`
	Options []struct {
		Label  string `json:"label"`
		Detail string `json:"description"`
	} `json:"options"`
}

// asks shows a request, and leaves it waiting whether or not it is known.
func (r *run) asks(id string, q request) {
	q.id, q.card = id, q.describe()
	item := conversation.Item{ID: conversation.CardID(id), Kind: "request", Request: q.card}
	switch {
	case q.card == nil:
		item.Kind, item.Text, item.Offer = "notice", doesNotKnow, "terminal"
	case (q.Tool == questionTool || q.Tool == planTool) && q.ToolUseID != "":
		// In the history the call has this id too, so it takes the card's place.
		item.ID = conversation.CardID(q.ToolUseID)
	}
	r.asked.Ask(item, q)
}

// withdrawn is for a request that Claude no longer waits with.
func (r *run) withdrawn(id string) {
	for item, q := range r.asked.All() {
		if q.id == id {
			r.asked.Settle(item, "cancelled")
		}
	}
}

func (r *run) answer(item string, a conversation.Answer, patience time.Duration) error {
	r.mu.Lock()
	q, waiting := r.asked.Get(item)
	r.mu.Unlock()
	if !waiting {
		return conversation.ErrNotWaiting
	}
	answer, outcome, err := q.answer(a)
	if err != nil {
		return err
	}
	if err := r.respond(q, answer, patience); err != nil {
		return err
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if outcome == "answered" {
		r.asked.Settle(item, outcome, a.Answers...)
	} else {
		r.asked.Settle(item, outcome)
	}
	return nil
}

// stop also refuses what waits. Claude withdraws it itself, that of a helper in
// the background too, and ignores a refusal after that.
func (r *run) stop(patience time.Duration) error {
	if err := r.post(patience, map[string]any{"subtype": "interrupt"}, func(response) {}); err != nil {
		return err
	}
	r.mu.Lock()
	waiting := r.asked.All()
	r.mu.Unlock()
	for item, q := range waiting {
		if err := r.respond(q, deny("The user stopped this."), patience); err != nil {
			return err
		}
		r.mu.Lock()
		r.asked.Settle(item, "cancelled")
		r.mu.Unlock()
	}
	return nil
}

// respond leaves out the tool's id. Texts in Claude's program file suggest that
// with it, an allow that comes too late still runs a tool whose request Claude
// has withdrawn. That was not tried.
func (r *run) respond(q request, answer map[string]any, patience time.Duration) error {
	response := map[string]any{"subtype": "success", "request_id": q.id, "response": answer}
	if q.card == nil {
		response = map[string]any{"subtype": "error", "request_id": q.id, "error": answer["message"]}
	}
	return r.process.Write(patience, map[string]any{"type": "control_response", "response": response})
}

// post sends a request, and answered gets the answer.
func (r *run) post(patience time.Duration, request map[string]any, answered func(response)) error {
	id := conversation.NewID()
	r.mu.Lock()
	r.sent[id] = answered
	r.mu.Unlock()
	return r.process.Write(patience, map[string]any{"type": "control_request", "request_id": id, "request": request})
}

// change asks Claude for something, and waits until it has confirmed or refused
// it. What it confirms later than that still counts.
func (r *run) change(patience time.Duration, request map[string]any, confirmed func(json.RawMessage)) error {
	answered := make(chan error, 1)
	err := r.post(patience, request, func(answer response) {
		if answer.Subtype == "success" {
			confirmed(answer.Response)
			answered <- nil
		} else if answer.Error != "" {
			answered <- errors.New(answer.Error)
		} else {
			answered <- errRefused
		}
	})
	if err != nil {
		return err
	}
	select {
	case err := <-answered:
		return err
	case <-r.Gone:
		return errNotRunning
	case <-time.After(patience):
		return errNoAnswer
	}
}

func (r *run) setMode(id string, patience time.Duration) error {
	return r.change(patience, map[string]any{"subtype": "set_permission_mode", "mode": id}, func(answer json.RawMessage) {
		var now struct {
			Mode string `json:"mode"`
		}
		json.Unmarshal(answer, &now)
		r.inMode(now.Mode)
	})
}

func (r *run) setModel(id string, patience time.Duration) error {
	err := r.change(patience, map[string]any{"subtype": "set_model", "model": id}, func(json.RawMessage) {
		r.model = ""
		r.c.Update(func(state *conversation.State) { state.Model = id })
	})
	if err != nil {
		return err
	}
	r.readEffort(patience)
	return nil
}

func (r *run) readWhatChanges(patience time.Duration) {
	r.readEffort(patience)
	r.readUsage(patience)
}

// readEffort asks for the effort that Claude applies, which it does not tell by
// itself. An older Claude refuses, and then it stays as it is.
func (r *run) readEffort(patience time.Duration) {
	r.post(patience, map[string]any{"subtype": "get_settings"}, func(answer response) {
		var now struct {
			Applied *struct {
				Effort string `json:"effort"`
			} `json:"applied"`
		}
		json.Unmarshal(answer.Response, &now)
		if now.Applied != nil && now.Applied.Effort != r.c.State().Effort {
			r.c.Update(func(state *conversation.State) { state.Effort = now.Applied.Effort })
		}
	})
}

// inMode is called with every mode that Claude reports, changed or not.
func (r *run) inMode(id string) {
	id = usual(id)
	if id == "" || id == r.c.State().Mode {
		return
	}
	r.c.Update(func(state *conversation.State) { state.Mode, state.Modes = id, offered(r.modes, id) })
}

// withModel is called with the full name of the model at the start of each turn.
// The state keeps the shorter name that was chosen until the full one changes.
func (r *run) withModel(name string) {
	if name == "" || name == r.model {
		return
	}
	changed := r.model != ""
	r.model = name
	if changed || r.c.State().Model == "" {
		r.c.Update(func(state *conversation.State) { state.Model = name })
	}
}

// initialize asks for what can be chosen. The answer also has the user's account,
// of which nothing may be kept.
func (r *run) initialize(patience time.Duration) {
	// If this fails Claude has ended, and the user is told why.
	r.post(patience, map[string]any{"subtype": "initialize"}, func(answer response) {
		var can struct {
			Models []struct {
				ID     string `json:"value"`
				Name   string `json:"displayName"`
				Detail string `json:"description"`
			} `json:"models"`
			Commands []struct {
				Name   string `json:"name"`
				Detail string `json:"description"`
				Hint   string `json:"argumentHint"`
			} `json:"commands"`
			Mode string `json:"current_permission_mode"`
		}
		json.Unmarshal(answer.Response, &can)
		r.c.Update(func(state *conversation.State) {
			state.Models, state.Commands = nil, nil
			for _, m := range can.Models {
				state.Models = append(state.Models, conversation.Model{ID: m.ID, Name: m.Name, Detail: m.Detail})
			}
			for _, c := range can.Commands {
				state.Commands = append(state.Commands, conversation.Command(c))
			}
		})
		r.inMode(can.Mode)
		go r.readWhatChanges(patience)
	})
}

// dangerous is true for what Claude warns about. A command of several parts has
// another reason type, but only dangerous requests have the second mark at all.
func (q *request) dangerous() bool {
	return q.ReasonType == "safetyCheck" || q.Approvable != nil
}

// describe is nil for what cannot be shown and answered.
func (q *request) describe() *conversation.Request {
	if q.Subtype != "can_use_tool" {
		return nil
	}
	card := q.describeTool()
	if card != nil && q.dangerous() {
		card.Warning = cmp.Or(q.Reason, noReason)
	}
	return card
}

func (q *request) describeTool() *conversation.Request {
	// Not a struct, for which names in capitals would count too: the user could
	// be shown another command than the one that Claude runs.
	var in map[string]json.RawMessage
	json.Unmarshal(q.Input, &in)
	// texts is nil unless all of these fields are there and are text.
	texts := func(names ...string) []string {
		values := make([]string, len(names))
		for i, name := range names {
			text, ok := conversation.Text(in[name])
			if !ok {
				return nil
			}
			values[i] = text
		}
		return values
	}
	switch q.Tool {
	case questionTool:
		return describeQuestions(in["questions"])
	case planTool:
		plan := texts("plan")
		if plan == nil || strings.TrimSpace(plan[0]) == "" {
			return nil
		}
		return &conversation.Request{
			Ask: "plan", Title: "Claude has a plan",
			Text: conversation.Paragraphs(plan[0], conversation.Others(in, "plan", "planFilePath")),
			Choices: []conversation.Choice{
				{ID: "edits", Label: "Yes, and allow edits"},
				{ID: "ask", Label: "Yes, and ask before each edit"},
				{ID: "keep", Label: "Keep planning"},
			},
		}
	}

	card := &conversation.Request{}
	var notes string
	command := texts("command")
	edit := texts("file_path", "old_string", "new_string")
	write := texts("file_path", "content")
	switch {
	case q.Tool == "Bash" && command != nil && command[0] != "":
		card.Ask, card.Title, card.Command = "command", "Claude wants to run a command", command[0]
		notes = conversation.Others(in, "command", "description", "timeout")
	case q.Tool == "Edit" && edit != nil && edit[0] != "":
		card.Ask, card.Title = "edit", "Claude wants to change a file"
		card.Changes = []conversation.Change{{Path: edit[0], Diff: replacement(edit[1], edit[2])}}
		shown := []string{"file_path", "old_string", "new_string"}
		switch string(in["replace_all"]) {
		case "true":
			notes = "Everywhere in the file."
			shown = append(shown, "replace_all")
		case "false":
			shown = append(shown, "replace_all")
		}
		notes = conversation.Paragraphs(notes, conversation.Others(in, shown...))
	case q.Tool == "Write" && write != nil && write[0] != "":
		card.Ask, card.Title = "edit", "Claude wants to write a file"
		card.Changes = []conversation.Change{{Path: write[0], Diff: conversation.WholeFile("+", write[1])}}
		if write[1] == "" {
			notes = "The file will be empty."
		}
		notes = conversation.Paragraphs(notes, conversation.Others(in, "file_path", "content"))
	default:
		var input bytes.Buffer
		json.Indent(&input, q.Input, "", "  ")
		card.Ask, card.Title, card.Command = "tool", "Claude wants to use "+q.Tool, input.String()
	}
	reason := q.Reason
	if q.dangerous() {
		reason = "" // it is the warning
	}
	card.Text = conversation.Paragraphs(q.Description, reason, notes)
	card.Choices = []conversation.Choice{{ID: "allow", Label: "Allow"}}
	if wider, _ := q.wider(); wider != nil {
		card.Choices = append(card.Choices, *wider)
	}
	card.Choices = append(card.Choices, conversation.Choice{ID: "deny", Label: "Don't allow"})
	return card
}

func describeQuestions(list json.RawMessage) *conversation.Request {
	var questions []question
	if json.Unmarshal(list, &questions) != nil || len(questions) == 0 {
		return nil
	}
	card := &conversation.Request{Ask: "question", Title: "Claude has a question"}
	if len(questions) > 1 {
		card.Title = "Claude has questions"
	}
	for _, q := range questions {
		options := []conversation.Option{}
		for _, o := range q.Options {
			options = append(options, conversation.Option(o))
		}
		card.Questions = append(card.Questions, conversation.Question{Title: q.Title, Text: q.Text, Options: options, Several: q.Several})
	}
	return card
}

// suggestion is one of those that Claude makes for what to allow from now on.
type suggestion struct {
	Type        string `json:"type"`
	Destination string `json:"destination"`
	Behavior    string `json:"behavior"`
	Mode        string `json:"mode"`
	Rules       []struct {
		Tool    string `json:"toolName"`
		Content string `json:"ruleContent"`
	} `json:"rules"`
	Folders []string `json:"directories"`
}

// wider is the button for Claude's first suggestion, and what Claude is told with
// it. Both are nil when the label could not say how far the suggestion reaches.
func (q *request) wider() (*conversation.Choice, []any) {
	if q.dangerous() || q.NoRule || len(q.Suggestions) == 0 {
		return nil, nil
	}
	var s suggestion
	if json.Unmarshal(q.Suggestions[0], &s) != nil {
		return nil, nil
	}
	permissions := []any{q.Suggestions[0]}
	var outside []string
	for _, other := range q.Suggestions[1:] {
		var folder suggestion
		if json.Unmarshal(other, &folder) != nil || folder.Type != "addDirectories" || folder.Destination != "session" {
			continue
		}
		// Without it Claude asks again, as the path is outside of the project. It
		// lasts for the conversation, so a rule must not promise more.
		for _, path := range folder.Folders {
			outside = append(outside, "the folder "+path)
		}
		permissions = append(permissions, other)
		if s.Type == "addRules" {
			var rule map[string]any
			json.Unmarshal(q.Suggestions[0], &rule)
			s.Destination, rule["destination"] = "session", "session"
			permissions[0] = rule
		}
	}
	var label string
	var reach []string
	switch {
	case s.Type == "addRules" && s.Behavior == "allow" && len(s.Rules) > 0:
		label = map[string]string{
			"localSettings":   "Always allow in this project",
			"projectSettings": "Always allow in this project",
			"userSettings":    "Always allow everywhere",
			"session":         "Allow for this conversation",
		}[s.Destination]
		for _, rule := range s.Rules {
			switch {
			case rule.Content == "":
				reach = append(reach, rule.Tool)
			case rule.Tool == q.Tool:
				reach = append(reach, rule.Content)
			default:
				reach = append(reach, rule.Tool+"("+rule.Content+")")
			}
		}
	case s.Type == "setMode" && s.Mode == editsFreely && s.Destination == "session":
		label = "Allow all edits in this conversation"
	case s.Type == "addDirectories" && len(s.Folders) > 0:
		label = map[string]string{
			"localSettings":   "Allow this folder in this project",
			"projectSettings": "Allow this folder in this project",
			"session":         "Allow this folder for this conversation",
		}[s.Destination]
		reach = s.Folders
	}
	if label == "" {
		return nil, nil
	}
	return &conversation.Choice{ID: "always", Label: label, Detail: strings.Join(append(reach, outside...), ", ")}, permissions
}

func (q *request) answer(a conversation.Answer) (answer map[string]any, outcome string, err error) {
	if a.Choice == "refuse" {
		return deny("The user sent a message instead."), "refused", nil
	}
	if q.card == nil {
		return nil, "", conversation.ErrNoChoice
	}
	if q.Tool == questionTool {
		if a.Choice != "" {
			return nil, "", conversation.ErrNoChoice
		}
		input, err := q.answered(a.Answers)
		return allow(input), "answered", err
	}
	if !q.card.Offers(a.Choice) {
		return nil, "", conversation.ErrNoChoice
	}
	switch a.Choice {
	case "allow":
		answer = allow(q.Input)
	case "always":
		_, permissions := q.wider()
		answer = allow(q.Input, permissions...)
	case "edits":
		answer = allow(q.Input, modeForSession(editsFreely))
	case "ask":
		answer = allow(q.Input, modeForSession(AsksFirst))
	case "keep":
		answer = deny("The user wants you to keep planning.")
	default:
		answer = deny("The user does not allow this.")
	}
	return answer, a.Choice, nil
}

// answered is the input of a question with the answers, by the question's text.
func (q *request) answered(answers [][]string) (json.RawMessage, error) {
	if err := conversation.CheckAnswers(q.card.Questions, answers); err != nil {
		return nil, err
	}
	byText := map[string]string{}
	for i, answer := range answers {
		byText[q.card.Questions[i].Text] = strings.Join(answer, ", ")
	}
	var input map[string]json.RawMessage
	if err := json.Unmarshal(q.Input, &input); err != nil {
		return nil, err
	}
	var err error
	input["answers"], err = conversation.EncodeJSON(byText)
	if err != nil {
		return nil, err
	}
	return conversation.EncodeJSON(input)
}

func allow(input json.RawMessage, permissions ...any) map[string]any {
	answer := map[string]any{"behavior": "allow", "updatedInput": input}
	if len(permissions) > 0 {
		answer["updatedPermissions"] = permissions
	}
	return answer
}

func deny(message string) map[string]any {
	return map[string]any{"behavior": "deny", "message": message}
}

// modeForSession goes with the answer to a plan, so that Claude does not go on
// in another mode first.
func modeForSession(id string) map[string]any {
	return map[string]any{"type": "setMode", "mode": id, "destination": "session"}
}

// replacement is a hunk that counts its lines from 1, as Claude does not say
// where in the file they are.
func replacement(before, after string) string {
	old, new := lines(before), lines(after)
	top := 0
	for top < min(len(old), len(new)) && old[top] == new[top] {
		top++
	}
	bottom := 0
	for bottom < min(len(old), len(new))-top && old[len(old)-1-bottom] == new[len(new)-1-bottom] {
		bottom++
	}
	var diff strings.Builder
	fmt.Fprintf(&diff, "@@ -%d,%d +%d,%d @@\n", min(1, len(old)), len(old), min(1, len(new)), len(new))
	write := func(mark string, lines []string) {
		for _, line := range lines {
			diff.WriteString(mark + line + "\n")
		}
	}
	write(" ", old[:top])
	write("-", old[top:len(old)-bottom])
	write("+", new[top:len(new)-bottom])
	write(" ", old[len(old)-bottom:])
	return diff.String()
}

// lines keeps the empty one after a last line break, which may be all that
// differs.
func lines(text string) []string {
	if text == "" {
		return nil
	}
	return strings.Split(text, "\n")
}
