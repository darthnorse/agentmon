package codex

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"
	"time"

	"agentmon/agent/internal/conversation"
)

const (
	asksCommand = "item/commandExecution/requestApproval"
	asksEdit    = "item/fileChange/requestApproval"
	asksUser    = "item/tool/requestUserInput"
)

const (
	doesNotKnow   = "Codex asked for something this version of AgentMon doesn't know."
	answersHeader = "Answers to your questions:\n\n"
	implement     = "Implement the plan."
)

// noMethod is the JSON-RPC error for a request that the receiver does not know.
var noMethod = map[string]any{"code": -32601, "message": "AgentMon does not answer this."}

// noAnswers is the answer to questions that the user did not answer.
var noAnswers = map[string]any{"answers": map[string]any{}}

// request is something that waits for the user.
type request struct {
	id        json.RawMessage // nil if Codex has ended its turn or goes on, and only a message answers it
	method    string
	card      *conversation.Request // nil if this version does not know what it asks
	item      string
	questions []string // their ids
	answering bool     // Codex has been answered, or is about to be
}

// asks shows a request, and leaves it waiting whether or not it is known.
func (r *run) asks(m message) {
	if m.Method == "account/chatgptAuthTokens/refresh" || m.Method == "attestation/generate" {
		go r.process.Write(time.Second, map[string]any{"id": m.ID, "error": noMethod})
		return
	}
	// Not a struct, for which names in capitals would count too: the user could
	// be shown something else than what Codex does.
	var in map[string]json.RawMessage
	json.Unmarshal(m.Params, &in)
	for name, value := range in {
		if string(value) == "null" {
			delete(in, name)
		}
	}
	// The ids of requests begin again with every process.
	q := &request{id: m.ID, method: m.Method, item: conversation.CardID(conversation.NewID())}
	switch m.Method {
	case asksCommand:
		q.card = commandCard(in, r.c.State().Folder)
	case asksEdit:
		thread, _ := conversation.Text(in["threadId"])
		item, _ := conversation.Text(in["itemId"])
		q.card = editCard(in, r.files[[2]string{thread, item}])
	case asksUser:
		q.card, q.questions = questionsCard(in["questions"])
	}
	r.ask(q)
}

func (r *run) ask(q *request) {
	item := conversation.Item{ID: q.item, Kind: "request", Request: q.card}
	if q.card == nil {
		item.Kind, item.Text, item.Offer = "notice", doesNotKnow, "terminal"
	}
	r.steps.CloseGroup()
	r.asked.Ask(item, q)
}

// asksQuestions is for questions in a message. Codex goes on, or sleeps, until
// it gets another message.
func (r *run) asksQuestions(i item) {
	card := &conversation.Request{Ask: "question", Title: questionsTitle(len(i.Questions))}
	for _, q := range i.Questions {
		if strings.TrimSpace(q.Title) == "" {
			card = nil
			break
		}
		options := []conversation.Option{}
		for _, label := range q.Options {
			options = append(options, conversation.Option{Label: label})
		}
		card.Questions = append(card.Questions, conversation.Question{Text: q.Title, Options: options})
	}
	if len(i.Questions) == 0 {
		card = nil
	}
	r.ask(&request{item: conversation.CardID(i.ID), card: card})
}

// asksAboutPlan only shows the plan if its turn did not finish.
func (r *run) asksAboutPlan(i item, finished bool) {
	switch {
	case strings.TrimSpace(i.Text) == "":
	case !finished:
		r.put(conversation.Item{ID: conversation.CardID(i.ID), Kind: "text", Text: i.Text})
	default:
		r.ask(&request{item: conversation.CardID(i.ID), card: &conversation.Request{
			Ask: "plan", Title: "Codex has a plan", Text: i.Text,
			Choices: []conversation.Choice{
				{ID: "yes", Label: "Yes, implement this plan"},
				{ID: "keep", Label: "Keep planning"},
			},
		}})
	}
}

// withdrawn is for a request that Codex no longer waits with. It also reports
// this about one that has just been answered.
func (r *run) withdrawn(id json.RawMessage) {
	for item, q := range r.asked.All() {
		if q.id != nil && string(q.id) == string(id) && !q.answering {
			r.asked.Settle(item, "cancelled")
		}
	}
}

func (r *run) settle(q *request, outcome string, answers ...[]string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.asked.Settle(q.item, outcome, answers...)
}

// askAgain is for an answer that Codex turned down after it was shown as given.
func (r *run) askAgain(q *request) {
	r.mu.Lock()
	defer r.mu.Unlock()
	q.answering = false
	r.ask(q)
}

func (r *run) answer(item string, a conversation.Answer, patience time.Duration) error {
	r.mu.Lock()
	q, waiting := r.asked.Get(item)
	r.mu.Unlock()
	if !waiting {
		return conversation.ErrNotWaiting
	}
	if a.Choice == "refuse" {
		if err := r.refuse(q, patience); err != nil {
			return err
		}
		r.settle(q, "refused")
		return nil
	}
	switch {
	case q.card == nil:
		return conversation.ErrNoChoice
	case q.card.Ask == "question":
		return r.answerQuestions(q, a, patience)
	case !q.card.Offers(a.Choice):
		return conversation.ErrNoChoice
	case q.card.Ask == "plan":
		return r.answerPlan(q, a.Choice, patience)
	}
	decision := map[string]string{"allow": "accept", "always": "acceptForSession", "deny": "decline"}[a.Choice]
	if err := r.respond(q, map[string]any{"decision": decision}, patience); err != nil {
		return err
	}
	r.settle(q, a.Choice)
	return nil
}

func (r *run) answerQuestions(q *request, a conversation.Answer, patience time.Duration) error {
	if a.Choice != "" {
		return conversation.ErrNoChoice
	}
	if err := conversation.CheckAnswers(q.card.Questions, a.Answers); err != nil {
		return err
	}
	var err error
	if q.id == nil {
		var texts []string
		for i, answer := range a.Answers {
			texts = append(texts, q.card.Questions[i].Text+"\n"+strings.Join(answer, ", "))
		}
		err = r.deliver(&said{id: q.item, text: answersHeader + strings.Join(texts, "\n\n")}, []*request{q}, patience, func() { r.askAgain(q) })
	} else {
		answers := map[string]any{}
		for i, answer := range a.Answers {
			answers[q.questions[i]] = map[string]any{"answers": answer}
		}
		err = r.respond(q, map[string]any{"answers": answers}, patience)
	}
	if err != nil {
		return err
	}
	r.settle(q, "answered", a.Answers...)
	return nil
}

func (r *run) answerPlan(q *request, choice string, patience time.Duration) error {
	if choice == "yes" {
		r.mu.Lock()
		before := r.plans
		r.choose(r.unplanned)
		r.mu.Unlock()
		undo := func() {
			r.mu.Lock()
			defer r.mu.Unlock()
			r.plans = before
			r.showMode()
		}
		err := r.deliver(&said{id: q.item, text: implement}, []*request{q}, patience, func() {
			undo()
			r.askAgain(q)
		})
		if err != nil {
			undo()
			return err
		}
	}
	r.settle(q, choice)
	return nil
}

// stop ends the turn and the commands that it waits for, which Codex leaves
// running, and refuses what waits.
func (r *run) stop(patience time.Duration) error {
	r.mu.Lock()
	turn := r.turn
	r.stopped = turn
	waiting := r.asked.All()
	r.mu.Unlock()
	if turn != "" {
		if err := r.post(patience, "turn/interrupt", map[string]any{"threadId": r.thread, "turnId": turn}, ignored); err != nil {
			return err
		}
	}
	processes, unknown := r.processes(turn)
	if unknown {
		if err := r.findProcesses(patience); err != nil {
			return err
		}
		processes, _ = r.processes(turn)
	}
	for _, process := range processes {
		if err := r.terminate(process, patience); err != nil {
			return err
		}
	}
	for _, q := range waiting {
		if err := r.refuse(q, patience); err != nil {
			return err
		}
		r.settle(q, "cancelled")
	}
	return nil
}

// processes are those of the commands that a turn waits for.
func (r *run) processes(turn string) (ids []string, unknown bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	for id, c := range r.commands {
		if _, isTask := r.c.Task(id); isTask || c.turn != turn {
			continue
		}
		if c.process == "" {
			unknown = true
		} else {
			ids = append(ids, c.process)
		}
	}
	return ids, unknown
}

func (r *run) terminate(process string, patience time.Duration) error {
	return r.post(patience, "thread/backgroundTerminals/terminate", map[string]any{"threadId": r.thread, "processId": process}, ignored)
}

func ignored(json.RawMessage, error) {}

func (r *run) refuse(q *request, patience time.Duration) error {
	r.mu.Lock()
	over := q.id == nil || q.answering
	r.mu.Unlock()
	switch {
	case over:
		return nil
	case q.card == nil:
		return r.process.Write(patience, map[string]any{"id": q.id, "error": noMethod})
	case q.method == asksUser:
		return r.respond(q, noAnswers, patience)
	}
	return r.respond(q, map[string]any{"decision": "decline"}, patience)
}

func (r *run) respond(q *request, result map[string]any, patience time.Duration) error {
	r.mu.Lock()
	q.answering = true
	r.mu.Unlock()
	return r.process.Write(patience, map[string]any{"id": q.id, "result": result})
}

// commandCard is nil if there is nothing that says what would be allowed.
func commandCard(in map[string]json.RawMessage, folder string) *conversation.Request {
	// Ids, and what an answer other than these choices would allow. The actions
	// are how Codex understands the command.
	shown := []string{
		"threadId", "turnId", "itemId", "approvalId", "startedAtMs", "commandActions", "availableDecisions",
		"proposedExecpolicyAmendment", "proposedNetworkPolicyAmendments",
	}
	if environment, _ := conversation.Text(in["environmentId"]); environment == "local" {
		shown = append(shown, "environmentId")
	}
	kind, _ := conversation.Text(in["kind"])
	if kind == "command" {
		shown = append(shown, "kind")
	}
	reason, ok := conversation.Text(in["reason"])
	if ok {
		shown = append(shown, "reason")
	}
	card := &conversation.Request{}
	command, _ := conversation.Text(in["command"])
	if command != "" && (kind == "command" || in["kind"] == nil) {
		where := ""
		if cwd, ok := conversation.Text(in["cwd"]); ok {
			shown = append(shown, "cwd")
			if cwd != folder {
				where = "In " + cwd
			}
		}
		card.Ask, card.Title, card.Command = "command", "Codex wants to run a command", unwrapped(command)
		card.Choices = choices(in["availableDecisions"], "this command")
		card.Text = conversation.Paragraphs(reason, where, conversation.Others(in, append(shown, "command")...))
		return card
	}
	what := conversation.Others(in, shown...)
	if what == "" {
		return nil
	}
	card.Ask, card.Title, card.Command, card.Text = "tool", "Codex wants your approval", what, reason
	card.Choices = choices(in["availableDecisions"], "")
	if in["networkApprovalContext"] != nil && command == "" {
		card.Title = "Codex wants to use the network"
	}
	return card
}

// editCard is nil for changes that Codex has not shown, or that this version
// does not know.
func editCard(in map[string]json.RawMessage, changes []change) *conversation.Request {
	known := func(c change) bool {
		return c.Path != "" && slices.Contains([]string{"add", "delete", "update"}, c.Kind.Type)
	}
	if len(changes) == 0 || slices.ContainsFunc(changes, func(c change) bool { return !known(c) }) {
		return nil
	}
	card := &conversation.Request{Ask: "edit", Title: "Codex wants to change a file", Choices: choices(nil, "changes to these files")}
	if len(changes) > 1 {
		card.Title = fmt.Sprintf("Codex wants to change %d files", len(changes))
	}
	reason, ok := conversation.Text(in["reason"])
	texts := []string{reason}
	for _, c := range changes {
		card.Changes = append(card.Changes, c.shown())
		texts = append(texts, c.note())
	}
	shown := []string{"threadId", "turnId", "itemId", "startedAtMs"}
	if ok {
		shown = append(shown, "reason")
	}
	card.Text = conversation.Paragraphs(append(texts, conversation.Others(in, shown...))...)
	return card
}

// choices leaves out what Codex does not take here, where it says so. It offers
// wider ones too, such as rules for later commands, which have no button. The
// reach is what is allowed for the conversation, and is empty where that cannot
// be said.
func choices(available json.RawMessage, reach string) (out []conversation.Choice) {
	var decisions []any
	json.Unmarshal(available, &decisions)
	takes := func(decision string) bool { return available == nil || slices.Contains(decisions, any(decision)) }
	if takes("accept") {
		out = append(out, conversation.Choice{ID: "allow", Label: "Allow"})
	}
	if reach != "" && takes("acceptForSession") {
		out = append(out, conversation.Choice{ID: "always", Label: "Allow for this conversation", Detail: reach})
	}
	return append(out, conversation.Choice{ID: "deny", Label: "Don't allow"})
}

func questionsTitle(n int) string {
	if n > 1 {
		return "Codex has questions"
	}
	return "Codex has a question"
}

// questionsCard is nil for a secret, which would stay in the conversation.
func questionsCard(list json.RawMessage) (card *conversation.Request, ids []string) {
	var questions []struct {
		ID      string `json:"id"`
		Title   string `json:"header"`
		Text    string `json:"question"`
		Secret  bool   `json:"isSecret"`
		Options []struct {
			Label  string `json:"label"`
			Detail string `json:"description"`
		} `json:"options"`
	}
	if json.Unmarshal(list, &questions) != nil || len(questions) == 0 {
		return nil, nil
	}
	card = &conversation.Request{Ask: "question", Title: questionsTitle(len(questions))}
	for _, q := range questions {
		if q.Secret || q.ID == "" || strings.TrimSpace(q.Text) == "" {
			return nil, nil
		}
		options := []conversation.Option{}
		for _, o := range q.Options {
			options = append(options, conversation.Option(o))
		}
		card.Questions = append(card.Questions, conversation.Question{Title: q.Title, Text: q.Text, Options: options})
		ids = append(ids, q.ID)
	}
	return card, ids
}
