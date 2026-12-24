package conversation

import (
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
	"testing"
	"testing/synctest"
	"time"
	"unicode/utf8"
)

// message can hold any message to the app.
type message struct {
	T            string   `json:"t"`
	ID           string   `json:"id"`
	Text         string   `json:"text"`
	Reason       string   `json:"reason"`
	Item         Item     `json:"item"`
	Items        []Item   `json:"items"`
	Earlier      *bool    `json:"earlier"`
	Version      int      `json:"version"`
	Agent        string   `json:"agent"`
	Folder       string   `json:"folder"`
	Status       string   `json:"status"`
	Since        int64    `json:"since"`
	Turns        uint64   `json:"turns"`
	Changes      uint64   `json:"changes"`
	EndedBecause string   `json:"endedBecause"`
	Model        string   `json:"model"`
	Mode         string   `json:"mode"`
	Models       *[]Model `json:"models"`
}

func decode(t *testing.T, data []byte) message {
	t.Helper()
	var m message
	if err := json.Unmarshal(data, &m); err != nil {
		t.Fatalf("message is not JSON: %v\n%s", err, data)
	}
	return m
}

func received(t *testing.T, l *listener) []message {
	t.Helper()
	var out []message
	for _, data := range l.take() {
		out = append(out, decode(t, data))
	}
	return out
}

func only(t *testing.T, l *listener) message {
	t.Helper()
	ms := received(t, l)
	if len(ms) != 1 {
		t.Fatalf("got %d messages, want 1: %+v", len(ms), ms)
	}
	return ms[0]
}

func kinds(ms []message) string {
	var out []string
	for _, m := range ms {
		out = append(out, m.T)
	}
	return strings.Join(out, " ")
}

func ids(items []Item) string {
	if len(items) == 0 {
		return ""
	}
	return fmt.Sprintf("%s..%s (%d)", items[0].ID, items[len(items)-1].ID, len(items))
}

func fill(c *Conversation, from, to int) {
	for i := from; i <= to; i++ {
		c.Put(Item{ID: fmt.Sprint(i), Kind: "text", Text: "text"})
	}
}

func command(id string) Item {
	return Item{ID: id, Kind: "request", Request: &Request{Ask: "command", Title: "Run", Command: "ls"}}
}

func TestStateStartsWithTheLatestItems(t *testing.T) {
	c := New("claude", time.Now)
	fill(c, 1, 150)
	l := c.listen()

	first := only(t, l)
	if first.T != "state" || first.Version != 1 || first.Agent != "claude" || first.Status != StatusIdle {
		t.Errorf("unexpected state: %+v", first)
	}
	if got := ids(first.Items); got != "51..150 (100)" {
		t.Errorf("items = %s", got)
	}
	if first.Earlier == nil || !*first.Earlier {
		t.Errorf("earlier = %v, want true", first.Earlier)
	}

	c.older(l, "51")
	older := only(t, l)
	if older.T != "older" || ids(older.Items) != "1..50 (50)" || older.Earlier == nil || *older.Earlier {
		t.Errorf("older = %s %s %v", older.T, ids(older.Items), older.Earlier)
	}
}

func TestOlderGivesAtMostOnePage(t *testing.T) {
	c := New("claude", time.Now)
	fill(c, 1, 350)
	l := c.listen()
	l.take()
	c.older(l, "251")
	if m := only(t, l); ids(m.Items) != "151..250 (100)" || !*m.Earlier {
		t.Errorf("older = %s %v", ids(m.Items), *m.Earlier)
	}
}

func TestOlderBeforeAnUnknownItemIsRefused(t *testing.T) {
	c := New("claude", time.Now)
	l := c.listen()
	l.take()
	c.older(l, "nope")
	if m := only(t, l); m.T != "refused" || m.ID != "nope" || m.Reason == "" {
		t.Errorf("got %+v", m)
	}
}

func TestEmptyStateStillHasItsLists(t *testing.T) {
	data := string(New("codex", time.Now).listen().take()[0])
	for _, want := range []string{`"items":[]`, `"earlier":false`, `"models":[]`, `"modes":[]`, `"commands":[]`} {
		if !strings.Contains(data, want) {
			t.Errorf("no %s in %s", want, data)
		}
	}
}

func TestStateReachesBackToAWaitingRequest(t *testing.T) {
	c := New("claude", time.Now)
	fill(c, 1, 9)
	c.Put(command("10"))
	fill(c, 11, 150)

	if m := only(t, c.listen()); ids(m.Items) != "10..150 (141)" || !*m.Earlier {
		t.Errorf("items = %s, earlier %v", ids(m.Items), *m.Earlier)
	}
	c.Resolve("10", "allow")
	if m := only(t, c.listen()); ids(m.Items) != "51..150 (100)" {
		t.Errorf("after the answer, items = %s", ids(m.Items))
	}
}

func TestChangesToItemsAListenerDoesNotHaveAreKeptFromIt(t *testing.T) {
	c := New("claude", time.Now)
	fill(c, 1, 150)
	l := c.listen()
	l.take()

	c.Put(Item{ID: "5", Kind: "text", Text: "changed"})
	if ms := received(t, l); len(ms) != 0 {
		t.Errorf("got an item it would show as new: %+v", ms)
	}
	c.older(l, "51")
	if m := only(t, l); m.Items[4].Text != "changed" {
		t.Errorf("older has the old text %q", m.Items[4].Text)
	}
	c.Put(Item{ID: "5", Kind: "text", Text: "again"})
	if m := only(t, l); m.T != "item" || m.Item.Text != "again" {
		t.Errorf("got %+v", m)
	}
}

func TestLongOutputIsCutUntilOpened(t *testing.T) {
	c := New("claude", time.Now)
	asker, other := c.listen(), c.listen()
	asker.take()
	other.take()

	output := "a" + strings.Repeat("é", 4999) + "z"
	c.Put(Item{ID: "run", Kind: "step", Step: &Step{Verb: "run", Title: "make", State: "done", Output: output}})

	listed := only(t, asker).Item.Step
	if len(listed.Output) > 4096 || len(listed.Output) < 4090 || !listed.Cut {
		t.Errorf("listed %d bytes, cut %v", len(listed.Output), listed.Cut)
	}
	if !utf8.ValidString(listed.Output) || strings.ContainsRune(listed.Output, utf8.RuneError) {
		t.Error("the cut broke a character")
	}
	if s := only(t, c.listen()).Items[0].Step; len(s.Output) > 4096 || !s.Cut {
		t.Errorf("state has %d bytes, cut %v", len(s.Output), s.Cut)
	}
	other.take()

	c.open(asker, "run")
	if m := only(t, asker); m.T != "full" || m.Item.Step.Output != output || m.Item.Step.Cut {
		t.Errorf("full: %s, %d bytes, cut %v", m.T, len(m.Item.Step.Output), m.Item.Step.Cut)
	}
	if ms := received(t, other); len(ms) != 0 {
		t.Errorf("the other listener got %+v", ms)
	}

	c.open(asker, "nope")
	if m := only(t, asker); m.T != "refused" || m.ID != "nope" {
		t.Errorf("got %+v", m)
	}
}

func TestLongDiffsAreCutInStepsButNotInRequests(t *testing.T) {
	c := New("claude", time.Now)
	long := "+" + strings.Repeat("é", 5000)
	changes := []Change{{Path: "a", Diff: long}, {Path: "b", Diff: "+short"}}
	l := c.listen()
	l.take()

	c.Put(Item{ID: "edit", Kind: "step", Step: &Step{Verb: "edit", Changes: changes}})
	step := only(t, l).Item.Step
	if n := len(step.Changes[0].Diff); n > 4096 || n < 4090 || !step.Cut {
		t.Errorf("listed %d bytes, cut %v", n, step.Cut)
	}
	if strings.ContainsRune(step.Changes[0].Diff, utf8.RuneError) {
		t.Error("the cut broke a character")
	}
	if step.Changes[1].Diff != "+short" {
		t.Errorf("the short diff is %q", step.Changes[1].Diff)
	}
	c.open(l, "edit")
	if s := only(t, l).Item.Step; s.Changes[0].Diff != long || s.Cut {
		t.Errorf("full has %d bytes, cut %v", len(s.Changes[0].Diff), s.Cut)
	}

	c.Put(Item{ID: "ask", Kind: "request", Request: &Request{Ask: "edit", Changes: changes}})
	if r := only(t, l).Item.Request; r.Changes[0].Diff != long {
		t.Errorf("the request has %d bytes", len(r.Changes[0].Diff))
	}
}

func TestOutputIsKeptUpToOneMebibyte(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(Item{ID: "run", Kind: "step", Step: &Step{Output: strings.Repeat("x", 1<<20+500)}})
	l := c.listen()
	l.take()
	c.open(l, "run")
	if n := len(only(t, l).Item.Step.Output); n != 1<<20 {
		t.Errorf("kept %d bytes", n)
	}
}

func TestPutKeepsItsOwnCopy(t *testing.T) {
	c := New("claude", time.Now)
	step := &Step{Verb: "run", State: "running"}
	c.Put(Item{ID: "run", Kind: "step", Step: step})
	step.State = "done"
	if got := only(t, c.listen()).Items[0].Step.State; got != "running" {
		t.Errorf("state = %q", got)
	}
}

func TestTextIsSentInBatches(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		c := New("claude", time.Now)
		c.Put(Item{ID: "a", Kind: "text"})
		l := c.listen()
		l.take()

		var want strings.Builder
		for i := range 100 {
			piece := fmt.Sprint(i, " ")
			want.WriteString(piece)
			c.Append("a", piece)
			time.Sleep(400 * time.Microsecond)
		}
		time.Sleep(time.Second)

		var got strings.Builder
		ms := received(t, l)
		for _, m := range ms {
			if m.T != "text" || m.ID != "a" {
				t.Errorf("got %+v", m)
			}
			got.WriteString(m.Text)
		}
		if len(ms) == 0 || len(ms) > 2 {
			t.Errorf("%d messages, want 1 or 2", len(ms))
		}
		if got.String() != want.String() {
			t.Errorf("text = %q", got.String())
		}
	})
}

func TestTextOfTwoItemsStaysWithinTheRate(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		c := New("claude", time.Now)
		c.Put(Item{ID: "a", Kind: "text"})
		c.Put(Item{ID: "b", Kind: "text"})
		l := c.listen()
		l.take()
		for range 20 {
			c.Append("a", "a")
			c.Append("b", "b")
		}
		time.Sleep(time.Second)
		ms := received(t, l)
		if len(ms) != 2 || ms[0].Text != strings.Repeat("a", 20) || ms[1].Text != strings.Repeat("b", 20) {
			t.Errorf("got %+v", ms)
		}
	})
}

func TestWaitingTextGoesBeforeOtherChanges(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		for name, change := range map[string]func(*Conversation){
			"put":    func(c *Conversation) { c.Put(Item{ID: "b", Kind: "text"}) },
			"status": func(c *Conversation) { c.SetStatus(StatusWorking) },
		} {
			c := New("claude", time.Now)
			c.Put(Item{ID: "a", Kind: "text"})
			l := c.listen()
			l.take()
			c.Append("a", "hello")
			change(c)
			ms := received(t, l)
			if len(ms) != 2 || ms[0].T != "text" || ms[0].Text != "hello" {
				t.Errorf("%s: got %s", name, kinds(ms))
			}
			time.Sleep(time.Second)
			if ms := received(t, l); len(ms) != 0 {
				t.Errorf("%s: text was sent again: %+v", name, ms)
			}
		}
	})
}

func TestAListenerThatJoinsMidTextGetsItOnce(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		c := New("claude", time.Now)
		c.Put(Item{ID: "a", Kind: "text"})
		first := c.listen()
		first.take()
		c.Append("a", "hello")
		second := c.listen()
		time.Sleep(time.Second)

		if m := only(t, first); m.Text != "hello" {
			t.Errorf("first got %+v", m)
		}
		if m := only(t, second); m.T != "state" || m.Items[0].Text != "hello" {
			t.Errorf("second got %+v", m)
		}
	})
}

func TestStatusCountsChangesAndTurns(t *testing.T) {
	now := time.Unix(1000, 0)
	c := New("claude", func() time.Time { return now })
	l := c.listen()
	l.take()

	now = time.Unix(2000, 0)
	c.SetStatus(StatusWorking)
	now = time.Unix(3000, 0)
	c.SetStatus(StatusWorking)
	m := only(t, l)
	if m.T != "state" || m.Status != "working" || m.Changes != 1 || m.Turns != 0 || m.Since != 2000 {
		t.Errorf("working: %+v", m)
	}
	if m.Items != nil || m.Earlier != nil {
		t.Error("a later state repeats the items")
	}

	c.SetStatus(StatusDone)
	c.SetStatus(StatusDone)
	if m := only(t, l); m.Changes != 2 || m.Turns != 1 || m.Since != 3000 {
		t.Errorf("done: %+v", m)
	}
	c.SetStatus(StatusWorking)
	c.SetStatus(StatusIdle)
	if s := c.State(); s.Turns != 1 || s.Changes != 4 {
		t.Errorf("a stop: %+v", s)
	}
}

func TestEndingWhileWorkingCountsATurn(t *testing.T) {
	c := New("claude", time.Now)
	c.SetStatus(StatusEnded)
	if n := c.State().Turns; n != 0 {
		t.Errorf("ended while idle: %d turns", n)
	}
	c.SetStatus(StatusWorking)
	c.SetStatus(StatusEnded)
	if n := c.State().Turns; n != 1 {
		t.Errorf("ended while working: %d turns", n)
	}
}

func TestEndedWorkingIsOnlyAboutTheLastEnd(t *testing.T) {
	c := New("claude", time.Now)
	for i, step := range []struct {
		status string
		want   bool
	}{
		{StatusEnded, false},
		{StatusIdle, false},
		{StatusWorking, false},
		{StatusEnded, true},
		{StatusIdle, false},
		{StatusEnded, false},
	} {
		c.SetStatus(step.status)
		if got := c.State().EndedWorking; got != step.want {
			t.Errorf("step %d, %s: %v", i, step.status, got)
		}
	}
}

func TestEndingCancelsWhatWaits(t *testing.T) {
	c := New("claude", time.Now)
	asked := NewAsked[string](c)
	asked.Ask(command("a"), "")
	asked.Ask(command("b"), "")
	asked.Settle("a", "allow")
	asked.End()
	if w := c.Waiting(); len(w) != 0 {
		t.Errorf("still waiting: %+v", w)
	}
	items := only(t, c.listen()).Items
	if items[0].Request.Outcome != "allow" || items[1].Request.Outcome != "cancelled" {
		t.Errorf("outcomes %q, %q", items[0].Request.Outcome, items[1].Request.Outcome)
	}
}

func TestStartingAgainClearsTheReason(t *testing.T) {
	c := New("claude", time.Now)
	c.Update(func(s *State) { s.EndedBecause = "it crashed" })
	c.SetStatus(StatusEnded)
	if got := c.State().EndedBecause; got != "it crashed" {
		t.Errorf("reason = %q", got)
	}
	c.SetStatus(StatusIdle)
	if got := c.State().EndedBecause; got != "" {
		t.Errorf("reason = %q", got)
	}
}

func TestUpdateIsPassedOn(t *testing.T) {
	c := New("claude", time.Now)
	l := c.listen()
	l.take()
	c.Update(func(s *State) {
		s.Model = "opus"
		s.Models = []Model{{ID: "opus", Name: "Opus"}}
	})
	if m := only(t, l); m.T != "state" || m.Model != "opus" || len(*m.Models) != 1 || m.Changes != 0 {
		t.Errorf("got %+v", m)
	}
}

func TestOnlyTheFirstOutcomeCounts(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(command("a"))
	c.Put(command("b"))
	l := c.listen()
	l.take()

	c.Resolve("a", "allow")
	c.Resolve("a", "cancelled")
	c.Resolve("nope", "allow")
	if m := only(t, l); m.T != "item" || m.Item.ID != "a" || m.Item.Request.Outcome != "allow" {
		t.Errorf("got %+v", m)
	}
	if w := c.Waiting(); len(w) != 1 || w[0].ID != "b" {
		t.Errorf("waiting = %+v", w)
	}
}

func TestAnswersComeWithTheOutcome(t *testing.T) {
	c := New("claude", time.Now)
	c.Put(command("a"))
	l := c.listen()
	l.take()

	c.Resolve("a", "answered", []string{"Blue"}, []string{"Home", "Menu"})
	want := [][]string{{"Blue"}, {"Home", "Menu"}}
	if m := only(t, l); m.Item.Request.Outcome != "answered" || !reflect.DeepEqual(m.Item.Request.Answers, want) {
		t.Errorf("got %+v", m.Item.Request)
	}
}

func TestRemovingAnItemStartsListenersAfresh(t *testing.T) {
	c := New("claude", time.Now)
	fill(c, 1, 150)
	l := c.listen()
	l.take()

	c.Remove("nope")
	c.Remove("149")
	m := only(t, l)
	if m.T != "state" || ids(m.Items) != "50..150 (100)" || m.Earlier == nil || !*m.Earlier {
		t.Errorf("got %s %s %v", m.T, ids(m.Items), m.Earlier)
	}
	c.Put(Item{ID: "150", Kind: "text", Text: "changed"})
	c.Put(Item{ID: "149", Kind: "text", Text: "again"})
	l.take()
	if items := only(t, c.listen()).Items; items[98].Text != "changed" || items[99].Text != "again" || len(items) != 100 {
		t.Errorf("the list ends with %+v", items[len(items)-2:])
	}
}

func TestTheHistorySetsTheOrder(t *testing.T) {
	c := New("claude", time.Now)
	for _, id := range []string{"notice 0", "a", "message", "b", "notice 1", "c", "notice 2", "unread"} {
		c.Put(Item{ID: id, Text: "live"})
	}
	l := c.listen()
	l.take()
	c.Append("a", " text")
	var history []Item
	for _, id := range []string{"a", "missed", "b", "message", "c", "last"} {
		history = append(history, Item{ID: id, Text: "stored"})
	}
	c.Restore(history)

	all := received(t, l)
	m := all[len(all)-1]
	var got []string
	for _, item := range m.Items {
		got = append(got, item.ID+" "+item.Text)
	}
	want := "notice 0 live, a stored, missed stored, b stored, message stored, notice 1 live, c stored, last stored, notice 2 live, unread live"
	if m.T != "state" || strings.Join(got, ", ") != want {
		t.Errorf("%s with\n%s\nwant\n%s", m.T, strings.Join(got, ", "), want)
	}
	c.Append("last", " and more")
	c.open(l, "last")
	all = received(t, l)
	if m := all[len(all)-1]; m.Item.Text != "stored and more" {
		t.Errorf("the last item is %+v", m.Item)
	}
}

func TestAListenerThatLeftGetsNothing(t *testing.T) {
	c := New("claude", time.Now)
	l := c.listen()
	l.take()
	c.leave(l)
	fill(c, 1, 3)
	if ms := received(t, l); len(ms) != 0 {
		t.Errorf("got %+v", ms)
	}
}
