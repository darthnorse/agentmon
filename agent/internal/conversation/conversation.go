package conversation

import (
	"encoding/json"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	pageSize    = 100
	listedBytes = 4 << 10
	keptOutput  = 1 << 20
)

// Conversation is the list of items and the status, and tells every listener
// what changes. Its methods may be called from any goroutine.
type Conversation struct {
	now       func() time.Time
	textEvery time.Duration
	patience  time.Duration // how long a connection may take to read what waits for it

	mu        sync.Mutex
	state     State
	items     []Item
	index     map[string]int // by item id
	text      []TextMessage  // not sent yet, one per item
	textTimer bool
	listeners map[*listener]struct{}
}

type listener struct {
	c     *Conversation
	first int // index of the oldest item it has
	queue [][]byte
	wake  chan struct{}
}

func New(agent string, now func() time.Time) *Conversation {
	return &Conversation{
		now:       now,
		textEvery: 50 * time.Millisecond,
		patience:  10 * time.Second,
		state:     State{Version: version, Agent: agent, Status: StatusIdle, Since: now().Unix()},
		index:     map[string]int{},
		listeners: map[*listener]struct{}{},
	}
}

// Put adds an item, or replaces the one with its id.
func (c *Conversation) Put(item Item) {
	item = item.kept()
	c.mu.Lock()
	defer c.mu.Unlock()
	c.flushText()
	i, known := c.index[item.ID]
	if known {
		c.items[i] = item
	} else {
		i = len(c.items)
		c.index[item.ID] = i
		c.items = append(c.items, item)
	}
	c.tellItem(i)
}

// Restore puts all items of the program's history, which sets the order. An
// item that only the list has stays before the one that followed it.
func (c *Conversation) Restore(history []Item) {
	stored := map[string]bool{}
	for _, item := range history {
		stored[item.ID] = true
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.flushText()
	unstored := map[string][]Item{} // by the id of the item that followed them
	var latest []Item
	for _, item := range c.items {
		if stored[item.ID] {
			unstored[item.ID], latest = latest, nil
		} else {
			latest = append(latest, item)
		}
	}
	c.items = nil
	for _, item := range history {
		c.items = append(append(c.items, unstored[item.ID]...), item.kept())
	}
	c.items = append(c.items, latest...)
	for i, item := range c.items {
		c.index[item.ID] = i
	}
	for l := range c.listeners {
		c.tellEverything(l)
	}
}

// Remove takes back an item, such as a message that could not be sent.
func (c *Conversation) Remove(id string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	i, known := c.index[id]
	if !known {
		return
	}
	c.flushText()
	c.items = slices.Delete(c.items, i, i+1)
	delete(c.index, id)
	for ; i < len(c.items); i++ {
		c.index[c.items[i].ID] = i
	}
	for l := range c.listeners {
		c.tellEverything(l)
	}
}

// NotSent shows a message that the program refused, and that was taken back.
func (c *Conversation) NotSent(text string, why error) {
	c.Put(Item{ID: NewID(), Kind: "notice", Text: Paragraphs(why.Error(), "This was not sent:", text)})
}

// Append adds to the text of an item that has been Put.
func (c *Conversation) Append(id, text string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	i, known := c.index[id]
	if !known {
		return
	}
	c.items[i].Text += text

	waiting := false
	for j := range c.text {
		if c.text[j].ID == id {
			c.text[j].Text += text
			waiting = true
		}
	}
	if !waiting {
		c.text = append(c.text, TextMessage{T: "text", ID: id, Text: text})
	}
	if !c.textTimer {
		c.textTimer = true
		time.AfterFunc(c.textEvery, func() {
			c.mu.Lock()
			defer c.mu.Unlock()
			c.textTimer = false
			c.flushText()
		})
	}
}

// SetStatus counts a change when the status is a new one, and a turn when that
// is "done", or "ended" while working. Ending stops every running task.
func (c *Conversation) SetStatus(status string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.flushText()
	before := c.state.Status
	if status == before {
		return
	}
	c.state.EndedWorking = status == StatusEnded && before == StatusWorking
	if status == StatusDone || c.state.EndedWorking {
		c.state.Turns++
	}
	if status == StatusEnded {
		c.endTasks()
	} else {
		c.state.EndedBecause = ""
	}
	c.state.Status = status
	c.state.Since = c.now().Unix()
	c.state.Changes++
	c.tellState()
}

// Update changes anything in the state but the status, which SetStatus counts.
// The function must not call the conversation.
func (c *Conversation) Update(change func(*State)) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.flushText()
	change(&c.state)
	c.tellState()
}

func (c *Conversation) State() State {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.state
}

// Resolve gives a waiting request its outcome, and with "answered" the answers to
// its questions. The first outcome stays.
func (c *Conversation) Resolve(id, outcome string, answers ...[]string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	i, known := c.index[id]
	if !known || !c.items[i].waits() {
		return
	}
	c.flushText()
	request := *c.items[i].Request
	request.Outcome, request.Answers = outcome, answers
	c.items[i].Request = &request
	c.tellItem(i)
}

// Waiting returns the requests without an outcome, oldest first.
func (c *Conversation) Waiting() []Item {
	c.mu.Lock()
	defer c.mu.Unlock()
	var out []Item
	for _, item := range c.items {
		if item.waits() {
			out = append(out, item)
		}
	}
	return out
}

func (c *Conversation) has(id string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	_, known := c.index[id]
	return known
}

func (c *Conversation) isWaiting(id string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	i, known := c.index[id]
	return known && c.items[i].waits()
}

// busy includes a message the agent has not read: the status follows what the
// program reports, so it still says idle just after a message was sent.
func (c *Conversation) busy() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	switch c.state.Status {
	case StatusWorking, StatusWaiting:
		return true
	case StatusEnded:
		return false
	}
	return slices.ContainsFunc(c.items, func(item Item) bool { return item.Unread })
}

// begun is false while the program has no message, not even in its history: it
// stores nothing then that it could resume.
func (c *Conversation) begun() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return slices.ContainsFunc(c.items, func(item Item) bool { return item.Kind == "user" && !item.Unread })
}

func (c *Conversation) unread() []Item {
	c.mu.Lock()
	defer c.mu.Unlock()
	var out []Item
	for _, item := range c.items {
		if item.Unread {
			out = append(out, item)
		}
	}
	return out
}

// listen returns a listener whose first message is the whole state.
func (c *Conversation) listen() *listener {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.flushText()
	l := &listener{c: c, wake: make(chan struct{}, 1)}
	c.tellEverything(l)
	c.listeners[l] = struct{}{}
	return l
}

func (c *Conversation) tellEverything(l *listener) {
	first := max(0, len(c.items)-pageSize)
	for i := range first {
		if c.items[i].waits() {
			first = i
			break
		}
	}
	l.first = first
	earlier := first > 0
	l.tell(StateMessage{T: "state", State: c.listedState(), Items: listed(c.items[first:]), Earlier: &earlier})
}

func (c *Conversation) leave(l *listener) {
	c.mu.Lock()
	defer c.mu.Unlock()
	delete(c.listeners, l)
}

func (c *Conversation) older(l *listener, before string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	end, known := c.index[before]
	if !known {
		l.tell(RefusedMessage{T: "refused", ID: before, Reason: notHere})
		return
	}
	c.flushText()
	start := max(0, end-pageSize)
	l.first = min(l.first, start)
	l.tell(OlderMessage{T: "older", Items: listed(c.items[start:end]), Earlier: start > 0})
}

func (c *Conversation) open(l *listener, id string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	i, known := c.index[id]
	if !known {
		l.tell(RefusedMessage{T: "refused", ID: id, Reason: notHere})
		return
	}
	c.flushText()
	l.tell(ItemMessage{T: "full", Item: c.items[i]})
}

const notHere = "This is not in the conversation."

func (c *Conversation) reply(l *listener, message any) {
	c.mu.Lock()
	defer c.mu.Unlock()
	l.tell(message)
}

func (c *Conversation) flushText() {
	for _, m := range c.text {
		c.tellAbout(c.index[m.ID], m)
	}
	c.text = nil
}

func (c *Conversation) tellItem(i int) {
	c.tellAbout(i, ItemMessage{T: "item", Item: c.items[i].listed()})
}

// tellAbout skips listeners that do not have item i, as they would take it for
// a new one.
func (c *Conversation) tellAbout(i int, message any) {
	data := encode(message)
	for l := range c.listeners {
		if i >= l.first {
			l.push(data)
		}
	}
}

func (c *Conversation) tellState() {
	data := encode(StateMessage{T: "state", State: c.listedState()})
	for l := range c.listeners {
		l.push(data)
	}
}

func (c *Conversation) listedState() State {
	s := c.state
	if s.Models == nil {
		s.Models = []Model{}
	}
	if s.Modes == nil {
		s.Modes = []Mode{}
	}
	if s.Commands == nil {
		s.Commands = []Command{}
	}
	if s.Tasks == nil {
		s.Tasks = []Task{}
	}
	return s
}

func (l *listener) tell(message any) { l.push(encode(message)) }

func (l *listener) push(data []byte) {
	l.queue = append(l.queue, data)
	select {
	case l.wake <- struct{}{}:
	default:
	}
}

// take returns the messages since the last call. wake says when there are any.
func (l *listener) take() [][]byte {
	l.c.mu.Lock()
	defer l.c.mu.Unlock()
	queue := l.queue
	l.queue = nil
	return queue
}

func (item Item) waits() bool {
	return item.Request != nil && item.Request.Outcome == ""
}

// kept is a copy that the caller of Put cannot change.
func (item Item) kept() Item {
	if item.Step != nil {
		step := *item.Step
		if len(step.Output) > keptOutput {
			step.Output = strings.Clone(cut(step.Output, keptOutput)) // or all of it would stay in memory
		}
		item.Step = &step
	}
	if item.Request != nil {
		request := *item.Request
		item.Request = &request
	}
	return item
}

func (item Item) listed() Item {
	if item.Step == nil {
		return item
	}
	step := *item.Step
	step.Output = cut(step.Output, listedBytes)
	step.Cut = len(step.Output) < len(item.Step.Output)
	step.Changes = slices.Clone(step.Changes)
	for i, change := range step.Changes {
		step.Changes[i].Diff = cut(change.Diff, listedBytes)
		step.Cut = step.Cut || len(step.Changes[i].Diff) < len(change.Diff)
	}
	item.Step = &step
	return item
}

func listed(items []Item) []Item {
	out := make([]Item, len(items))
	for i, item := range items {
		out[i] = item.listed()
	}
	return out
}

func cut(s string, limit int) string {
	if len(s) <= limit {
		return s
	}
	for limit > 0 && !utf8.RuneStart(s[limit]) {
		limit--
	}
	return s[:limit]
}

func encode(message any) []byte {
	data, err := json.Marshal(message)
	if err != nil {
		panic(err) // the format has only strings, numbers and lists of them
	}
	return data
}
