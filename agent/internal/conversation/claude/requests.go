package claude

import (
	"bytes"
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"slices"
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
	errNotWaiting  = errors.New("This no longer waits for an answer.")
	errNoChoice    = errors.New("This is not one of the choices.")
	errNotAnswered = errors.New("Every question needs an answer.")
	errNoAnswer    = errors.New("Claude did not answer.")
	errRefused     = errors.New("Claude refused this.")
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

// cardID cannot be the id of a message or a step.
func cardID(id string) string { return "request/" + id }

// asks shows a request, and leaves it waiting whether or not it is known.
func (r *run) asks(id string, q request) {
	q.id, q.card = id, q.describe()
	item := conversation.Item{ID: cardID(id), Kind: "request", Request: q.card}
	switch {
	case q.card == nil:
		item.Kind, item.Text, item.Offer = "notice", doesNotKnow, "terminal"
	case (q.Tool == questionTool || q.Tool == planTool) && q.ToolUseID != "":
		// In the history the call has this id too, so it takes the card's place.
		item.ID = cardID(q.ToolUseID)
	}
	r.asked[item.ID] = q
	r.c.Put(item)
	r.showStatus()
}

// withdrawn is for a request that Claude no longer waits with.
func (r *run) withdrawn(id string) {
	for item, q := range r.asked {
		if q.id == id {
			r.settle(item, "cancelled")
		}
	}
}

func (r *run) settle(item, outcome string, answers ...[]string) {
	if _, waiting := r.asked[item]; !waiting {
		return
	}
	delete(r.asked, item)
	r.c.Resolve(item, outcome, answers...)
	r.showStatus()
}

// showStatus is called when the turn or what waits has changed. A finished turn
// counts when it is shown as done, so that is done once: a helper in the
// background can still ask something after it.
func (r *run) showStatus() {
	if len(r.asked) > 0 {
		r.c.SetStatus(conversation.StatusWaiting)
		return
	}
	r.c.SetStatus(r.turn)
	if r.turn == conversation.StatusDone {
		r.turn = conversation.StatusIdle
	}
}

func (r *run) answer(item string, a conversation.Answer, patience time.Duration) error {
	r.mu.Lock()
	q, waiting := r.asked[item]
	r.mu.Unlock()
	if !waiting {
		return errNotWaiting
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
		r.settle(item, outcome, a.Answers...)
	} else {
		r.settle(item, outcome)
	}
	return nil
}

// stop also refuses what waits, and Claude ignores a refusal of what it has
// withdrawn itself. Whether it withdraws the request of a helper in the
// background was not tried. If it does not, that helper would wait for ever with
// one that is shown as cancelled.
func (r *run) stop(patience time.Duration) error {
	if err := r.interrupt(patience); err != nil {
		return err
	}
	r.mu.Lock()
	waiting := maps.Clone(r.asked)
	r.mu.Unlock()
	for item, q := range waiting {
		if err := r.respond(q, deny("The user stopped this."), patience); err != nil {
			return err
		}
		r.mu.Lock()
		r.settle(item, "cancelled")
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
	return r.write(patience, map[string]any{"type": "control_response", "response": response})
}

// change asks Claude for something, and waits until it has confirmed or refused
// it. What it confirms later than that still counts.
func (r *run) change(patience time.Duration, request map[string]any, confirmed func(json.RawMessage)) error {
	id, answered := conversation.NewID(), make(chan error, 1)
	r.mu.Lock()
	r.sent[id] = func(answer response) {
		if answer.Subtype == "success" {
			confirmed(answer.Response)
			answered <- nil
		} else if answer.Error != "" {
			answered <- errors.New(answer.Error)
		} else {
			answered <- errRefused
		}
	}
	r.mu.Unlock()
	if err := r.write(patience, map[string]any{"type": "control_request", "request_id": id, "request": request}); err != nil {
		return err
	}
	select {
	case err := <-answered:
		return err
	case <-r.gone:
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
	return r.change(patience, map[string]any{"subtype": "set_model", "model": id}, func(json.RawMessage) {
		r.model = ""
		r.c.Update(func(state *conversation.State) { state.Model = id })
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
	id := conversation.NewID()
	r.mu.Lock()
	r.sent[id] = func(answer response) {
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
				state.Models = append(state.Models, conversation.Model(m))
			}
			for _, c := range can.Commands {
				state.Commands = append(state.Commands, conversation.Command(c))
			}
		})
		r.inMode(can.Mode)
	}
	r.mu.Unlock()
	// If this fails Claude has ended, and listen says why.
	r.write(patience, map[string]any{"type": "control_request", "request_id": id, "request": map[string]any{"subtype": "initialize"}})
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
			if !bytes.HasPrefix(in[name], []byte(`"`)) || json.Unmarshal(in[name], &values[i]) != nil {
				return nil
			}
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
			Text: paragraphs(plan[0], others(in, "plan", "planFilePath")),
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
		notes = others(in, "command", "description", "timeout")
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
		notes = paragraphs(notes, others(in, shown...))
	case q.Tool == "Write" && write != nil && write[0] != "":
		card.Ask, card.Title = "edit", "Claude wants to write a file"
		card.Changes = []conversation.Change{{Path: write[0], Diff: replacement("", write[1])}}
		if write[1] == "" {
			notes = "The file will be empty."
		}
		notes = paragraphs(notes, others(in, "file_path", "content"))
	default:
		var input bytes.Buffer
		json.Indent(&input, q.Input, "", "  ")
		card.Ask, card.Title, card.Command = "tool", "Claude wants to use "+q.Tool, input.String()
	}
	reason := q.Reason
	if q.dangerous() {
		reason = "" // it is the warning
	}
	card.Text = paragraphs(q.Description, reason, notes)
	card.Choices = []conversation.Choice{{ID: "allow", Label: "Allow"}}
	if wider := q.wider(); wider != nil {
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

// wider is the button for Claude's first suggestion. It is nil when its label
// could not say how far the suggestion reaches.
func (q *request) wider() *conversation.Choice {
	if q.dangerous() || q.NoRule || len(q.Suggestions) == 0 {
		return nil
	}
	var s struct {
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
	if json.Unmarshal(q.Suggestions[0], &s) != nil {
		return nil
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
		return nil
	}
	return &conversation.Choice{ID: "always", Label: label, Detail: strings.Join(reach, ", ")}
}

// answer gives what Claude is told, and the outcome.
func (q *request) answer(a conversation.Answer) (answer map[string]any, outcome string, err error) {
	if a.Choice == "refuse" {
		return deny("The user sent a message instead."), "refused", nil
	}
	if q.card == nil {
		return nil, "", errNoChoice
	}
	if q.Tool == questionTool {
		if a.Choice != "" {
			return nil, "", errNoChoice
		}
		input, err := q.answered(a.Answers)
		return allow(input), "answered", err
	}
	if !slices.ContainsFunc(q.card.Choices, func(c conversation.Choice) bool { return c.ID == a.Choice }) {
		return nil, "", errNoChoice
	}
	switch a.Choice {
	case "allow":
		answer = allow(q.Input)
	case "always":
		answer = allow(q.Input, q.Suggestions[0])
	case "edits":
		answer = allow(q.Input, modeForSession(editsFreely))
	case "ask":
		answer = allow(q.Input, modeForSession(asksFirst))
	case "keep":
		answer = deny("The user wants you to keep planning.")
	default:
		answer = deny("The user does not allow this.")
	}
	return answer, a.Choice, nil
}

// answered is the input of a question with the answers, by the question's text.
func (q *request) answered(answers [][]string) (json.RawMessage, error) {
	if len(answers) != len(q.card.Questions) {
		return nil, errNotAnswered
	}
	byText := map[string]string{}
	for i, answer := range answers {
		empty := func(text string) bool { return strings.TrimSpace(text) == "" }
		if len(answer) == 0 || slices.ContainsFunc(answer, empty) {
			return nil, errNotAnswered
		}
		byText[q.card.Questions[i].Text] = strings.Join(answer, ", ")
	}
	var input map[string]json.RawMessage
	if err := json.Unmarshal(q.Input, &input); err != nil {
		return nil, err
	}
	var err error
	input["answers"], err = encode(byText)
	if err != nil {
		return nil, err
	}
	return encode(input)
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

// others is what the input has beside the named fields, so that nothing is
// allowed unseen.
func others(input map[string]json.RawMessage, shown ...string) string {
	rest := maps.Clone(input)
	for _, name := range shown {
		delete(rest, name)
	}
	if len(rest) == 0 {
		return ""
	}
	text, _ := encode(rest)
	return string(text)
}

func paragraphs(texts ...string) string {
	return strings.Join(slices.DeleteFunc(texts, func(text string) bool { return text == "" }), "\n\n")
}

// encode leaves <, > and & as they are, also in raw JSON.
func encode(value any) (json.RawMessage, error) {
	var out bytes.Buffer
	encoder := json.NewEncoder(&out)
	encoder.SetEscapeHTML(false)
	err := encoder.Encode(value)
	return bytes.TrimSpace(out.Bytes()), err
}
