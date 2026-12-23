package conversation

import (
	"bytes"
	"encoding/json"
	"errors"
	"maps"
	"slices"
	"strings"
)

// Shown to the user as they are.
var (
	ErrNotWaiting  = errors.New("This no longer waits for an answer.")
	ErrNoChoice    = errors.New("This is not one of the choices.")
	ErrNotAnswered = errors.New("Every question needs an answer.")
)

// Asked keeps the requests that wait for the user, and sets the status from
// them and from the turn. Q is what an adapter needs to answer one. The caller
// makes sure that its methods are called one at a time.
type Asked[Q any] struct {
	c     *Conversation
	turn  string // the status when nothing waits
	waits map[string]Q
}

func NewAsked[Q any](c *Conversation) Asked[Q] {
	return Asked[Q]{c: c, turn: StatusIdle, waits: map[string]Q{}}
}

// CardID is the id of the item for a request. It cannot be the id of a message
// or a step.
func CardID(id string) string { return "request/" + id }

// Ask shows a request. The item is not a request itself if this version does
// not know what is asked, but then it waits too.
func (a *Asked[Q]) Ask(item Item, q Q) {
	a.waits[item.ID] = q
	a.c.Put(item)
	a.show()
}

func (a *Asked[Q]) Get(id string) (q Q, waiting bool) {
	q, waiting = a.waits[id]
	return q, waiting
}

func (a *Asked[Q]) All() map[string]Q { return maps.Clone(a.waits) }

func (a *Asked[Q]) Settle(id, outcome string, answers ...[]string) {
	if _, waiting := a.waits[id]; !waiting {
		return
	}
	delete(a.waits, id)
	a.c.Resolve(id, outcome, answers...)
	a.show()
}

// End cancels everything because the program has gone, and leaves the status.
func (a *Asked[Q]) End() {
	for id := range a.waits {
		a.c.Resolve(id, "cancelled")
	}
	clear(a.waits)
}

// Turn sets the status that the program reports for its turn.
func (a *Asked[Q]) Turn(status string) {
	a.turn = status
	a.show()
}

// show counts a finished turn once, when it is shown as done: a helper in the
// background can still ask something after it.
func (a *Asked[Q]) show() {
	if len(a.waits) > 0 {
		a.c.SetStatus(StatusWaiting)
		return
	}
	a.c.SetStatus(a.turn)
	if a.turn == StatusDone {
		a.turn = StatusIdle
	}
}

// CheckAnswers returns ErrNotAnswered unless every question has an answer and
// none is blank.
func CheckAnswers(questions []Question, answers [][]string) error {
	blank := func(text string) bool { return strings.TrimSpace(text) == "" }
	unanswered := func(answer []string) bool { return len(answer) == 0 || slices.ContainsFunc(answer, blank) }
	if len(answers) != len(questions) || slices.ContainsFunc(answers, unanswered) {
		return ErrNotAnswered
	}
	return nil
}

// Offers says whether the user could press this choice.
func (r *Request) Offers(choice string) bool {
	return slices.ContainsFunc(r.Choices, func(c Choice) bool { return c.ID == choice })
}

// Others is what a request has beside the named fields, so that nothing is
// allowed unseen.
func Others(fields map[string]json.RawMessage, shown ...string) string {
	rest := maps.Clone(fields)
	for _, name := range shown {
		delete(rest, name)
	}
	if len(rest) == 0 {
		return ""
	}
	text, _ := EncodeJSON(rest)
	return string(text)
}

// Text reads a field that must be text. A null is none.
func Text(field json.RawMessage) (text string, ok bool) {
	ok = bytes.HasPrefix(field, []byte(`"`)) && json.Unmarshal(field, &text) == nil
	return text, ok
}

func Paragraphs(texts ...string) string {
	return strings.Join(slices.DeleteFunc(texts, func(text string) bool { return text == "" }), "\n\n")
}

// EncodeJSON leaves <, > and & as they are, also in raw JSON.
func EncodeJSON(value any) (json.RawMessage, error) {
	var out bytes.Buffer
	encoder := json.NewEncoder(&out)
	encoder.SetEscapeHTML(false)
	err := encoder.Encode(value)
	return bytes.TrimSuffix(out.Bytes(), []byte("\n")), err
}
