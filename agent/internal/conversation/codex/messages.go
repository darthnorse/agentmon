package codex

import (
	"cmp"
	"encoding/json"
	"errors"
	"math"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"

	"agentmon/agent/internal/conversation"
)

// said is a message for Codex, until Codex reports it as read. The id is that of
// the user's item, or of a card for the answer that it gets.
type said struct {
	id, text string
	turn     string // that has it
	steered  bool   // it was sent while the turn ran
}

func (m *said) clears() bool { return strings.TrimSpace(m.text) == "/clear" }

// post sends a request. What answered gets is the answer, or nil if Codex refused.
func (r *run) post(patience time.Duration, method string, params any, answered func(result json.RawMessage, err error)) error {
	r.mu.Lock()
	r.calls++
	id := r.calls
	r.sent[strconv.Itoa(id)] = func(m message) {
		if m.Error != nil {
			answered(nil, conversation.Refusal(cmp.Or(m.Error.Message, "Codex refused this.")))
			return
		}
		answered(m.Result, nil)
	}
	r.mu.Unlock()
	return r.process.Write(patience, map[string]any{"id": id, "method": method, "params": params})
}

// call waits for the answer. What Codex answers later than that still counts.
func (r *run) call(toWrite, toAnswer time.Duration, method string, params any, accepted func(result json.RawMessage)) error {
	done := make(chan error, 1)
	err := r.post(toWrite, method, params, func(result json.RawMessage, err error) {
		if err == nil {
			accepted(result)
		}
		done <- err
	})
	if err != nil {
		return err
	}
	select {
	case err := <-done:
		return err
	case <-r.Gone:
		select {
		case err := <-done:
			return err
		default:
			return errNoAnswer
		}
	case <-time.After(toAnswer):
		return errNoAnswer
	}
}

func (r *run) send(id, text string, patience time.Duration) error {
	r.mu.Lock()
	r.put(conversation.Item{ID: id, Kind: "user", Text: text, Unread: true})
	var asked, cards []*request
	for _, q := range r.asked.All() {
		if q.id == nil {
			cards = append(cards, q)
		} else if q.method == asksUser && q.card != nil {
			// Codex reads no message while its tool waits.
			q.answering = true
			asked = append(asked, q)
		}
	}
	r.mu.Unlock()
	for _, q := range asked {
		if err := r.respond(q, noAnswers, patience); err != nil {
			r.c.Remove(id)
			return err
		}
	}
	err := r.deliver(&said{id: id, text: text}, cards, patience, func() { r.c.Remove(id) })
	if err != nil {
		r.c.Remove(id)
		for _, q := range asked {
			r.settle(q, "refused")
		}
	}
	return err
}

// deliver counts a message that Codex took as delivered, also when it does not
// say so in time. If it refuses the message later, undo is called. The answered
// are requests that wait for this message, and are settled after it.
func (r *run) deliver(m *said, answered []*request, patience time.Duration, undo func()) error {
	r.mark(answered, true)
	enough := 2 * patience // to take it, and to answer
	r.mu.Lock()
	r.clearing = r.clearing || m.clears() && r.turn != ""
	if r.clearing {
		enough = 0
	}
	r.mu.Unlock()
	done := r.bring(m, patience)
	select {
	case err := <-done:
		if err != nil {
			r.mark(answered, false)
		}
		return err
	case <-time.After(enough):
	}
	go func() { r.unlessTaken(m, <-done, undo) }()
	return nil
}

func (r *run) mark(requests []*request, answering bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	for _, q := range requests {
		q.answering = answering
	}
}

func (r *run) unlessTaken(m *said, err error, undo func()) {
	if errors.As(err, new(conversation.Refusal)) {
		undo()
		r.c.NotSent(m.text, err)
	}
}

// bring gives a message its place after those before it, as they can wait long for
// a /clear.
func (r *run) bring(m *said, patience time.Duration) <-chan error {
	done, brought := make(chan error, 1), make(chan struct{})
	r.mu.Lock()
	before := r.brought
	r.brought = brought
	r.mu.Unlock()
	go func() {
		if before != nil {
			<-before
		}
		done <- r.bringNow(m, patience)
		close(brought)
	}()
	return done
}

// bringNow takes a message to the running turn, or else starts one with it. It
// waits for the answer until Codex has gone. A message without one stays unread,
// and is sent after a restart.
func (r *run) bringNow(m *said, patience time.Duration) error {
	r.mu.Lock()
	turn := r.turn
	r.unread = append(r.unread, m)
	r.mu.Unlock()
	err := errTurnOver
	if m.clears() {
		err = r.clear(m, patience)
	} else if turn != "" {
		err = r.steer(m, turn, patience)
	}
	if err == errTurnOver {
		err = r.begin(m, patience)
	}
	if err == errNoAnswer {
		return nil
	}
	if err != nil {
		r.mu.Lock()
		r.read(m.id)
		r.mu.Unlock()
	}
	return err
}

const noLimit = math.MaxInt64

var errTurnOver = errors.New("the turn is over")

func (r *run) steer(m *said, turn string, patience time.Duration) error {
	over := false
	err := r.call(patience, noLimit, "turn/steer", map[string]any{
		"threadId": r.thread, "expectedTurnId": turn, "clientUserMessageId": m.id, "input": r.input(m.text),
	}, func(json.RawMessage) {
		m.turn, m.steered = turn, true
		over = r.turn != turn && slices.Contains(r.unread, m)
	})
	refused := errors.As(err, new(conversation.Refusal))
	if over || refused && (strings.Contains(err.Error(), "no active turn") || strings.Contains(err.Error(), "expected active turn")) {
		return errTurnOver
	}
	return err
}

// clear goes on in a new thread, after the turn that runs. Messages that are sent
// while it waits come after it.
func (r *run) clear(m *said, patience time.Duration) error {
	r.mu.Lock()
	for r.turn != "" {
		over := make(chan struct{})
		r.over = over
		r.mu.Unlock()
		select {
		case <-over:
		case <-r.Gone:
			return errNoAnswer
		}
		r.mu.Lock()
	}
	r.clearing = false
	r.mu.Unlock()
	s := r.c.State().Start
	s.ID = ""
	if _, err := r.openThread(s, patience, noLimit); err != nil {
		return err
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	r.read(m.id)
	r.user(m.id, m.text)
	for id, q := range r.asked.All() {
		if !q.answering { // or this message has just answered it
			r.asked.Settle(id, "cancelled")
		}
	}
	r.c.Update(func(state *conversation.State) { state.ID = "" })
	return nil
}

func (r *run) begin(m *said, patience time.Duration) error {
	message := map[string]any{"threadId": r.thread, "clientUserMessageId": m.id, "input": r.input(m.text)}
	r.mu.Lock()
	chosen, planned := r.chosen, r.planning
	r.chosen = chosenSettings{}
	r.override(message, chosen)
	r.planning = r.plans
	r.mu.Unlock()
	err := r.call(patience, noLimit, "turn/start", message, func(result json.RawMessage) {
		var p params
		json.Unmarshal(result, &p)
		m.turn, m.steered = p.Turn.ID, false
		if p.Turn.ID != r.last { // or it has ended before this answer
			r.turn = p.Turn.ID
		}
	})
	if err != nil {
		r.mu.Lock()
		r.planning = planned
		r.chosen.mode = cmp.Or(r.chosen.mode, chosen.mode)
		r.chosen.model = cmp.Or(r.chosen.model, chosen.model)
		r.chosen.effort = cmp.Or(r.chosen.effort, chosen.effort)
		r.mu.Unlock()
	}
	return err
}

// input names a skill beside the text, as Codex finds one in the text only when
// it is written with a dollar sign.
func (r *run) input(text string) []any {
	input := []any{map[string]any{"type": "text", "text": text, "text_elements": []any{}}}
	name, isCommand := strings.CutPrefix(text, "/")
	if end := strings.IndexFunc(name, unicode.IsSpace); end >= 0 {
		name = name[:end]
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if isCommand && r.skills[name] != "" {
		input = append(input, map[string]any{"type": "skill", "name": name, "path": r.skills[name]})
	}
	return input
}

// read takes a message off the list of those that Codex has not read.
func (r *run) read(id string) {
	r.unread = slices.DeleteFunc(r.unread, func(m *said) bool { return m.id == id })
}

// sendLost is for what Codex took into a turn that ended before the model saw
// it. What the turn began with is not sent again: the user may have stopped it.
func (r *run) sendLost(turn string) {
	var lost []*said
	for _, m := range slices.Clone(r.unread) {
		if m.turn != turn {
			continue
		}
		r.read(m.id)
		if m.steered {
			lost = append(lost, &said{id: m.id, text: m.text})
		} else {
			r.user(m.id, m.text)
		}
	}
	if len(lost) == 0 {
		return
	}
	go func() {
		for _, m := range lost {
			r.unlessTaken(m, <-r.bring(m, 5*time.Second), func() { r.c.Remove(m.id) })
		}
	}()
}
