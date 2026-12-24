package conversation

import (
	"strings"
	"sync"
	"testing"
	"time"
)

type pane struct {
	sync.Mutex
	text strings.Builder
}

func (p *pane) Write(data []byte) (int, error) {
	p.Lock()
	defer p.Unlock()
	return p.text.Write(data)
}

func TestPrint(t *testing.T) {
	c := New("claude", time.Now)
	p := &pane{}
	go Print(p, c)
	shown := heading
	shows := func(more string) {
		t.Helper()
		shown += more
		eventually(t, more, func() bool {
			p.Lock()
			defer p.Unlock()
			return len(p.text.String()) >= len(shown)
		})
		p.Lock()
		defer p.Unlock()
		if got := p.text.String(); got != shown {
			t.Fatalf("got\n%q\nwant\n%q", got, shown)
		}
	}
	shows("")

	c.Put(Item{ID: "u1", Kind: "user", Text: "look\nhere", Unread: true})
	shows("\n> look\nhere")
	c.Put(Item{ID: "u1", Kind: "user", Text: "look\nhere"})

	c.Put(Item{ID: "t1", Kind: "text", Text: "I "})
	c.Append("t1", "\x1b[1;31mwill\x1b[0m")
	shows("\nI will")
	c.Put(Item{ID: "u2", Kind: "user", Text: "and there"})
	c.Append("t1", ", at once.")
	shows("\n> and there\n, at once.")
	c.Put(Item{ID: "t1", Kind: "text", Text: "I \x1b[1;31mwill\x1b[0m, at once."})

	step := Step{Verb: "run", Title: "\x1b]0;title\x07npm\r test\b", State: StepRunning}
	c.Put(Item{ID: "s1", Kind: "step", Step: &step})
	step.State, step.Output = StepDone, "all passed"
	c.Put(Item{ID: "s1", Kind: "step", Step: &step})
	shows("\n- npm test")

	c.Put(Item{ID: "r1", Kind: "request", Request: &Request{Ask: "command", Title: "Claude wants to run a command", Command: "rm x", Text: "It is old"}})
	c.Resolve("r1", "allow")
	shows("\nClaude wants to run a command\nrm x\nIt is old")
	c.Put(Item{ID: "r2", Kind: "request", Request: &Request{Ask: "question", Title: "2 questions", Questions: []Question{{Text: "Which?"}, {Text: "When?"}}}})
	shows("\n2 questions\nWhich?\nWhen?")

	c.PutTask(Task{ID: "b1", Kind: "shell", Title: "a server", State: TaskRunning})
	c.Restore([]Item{{ID: "u1", Kind: "user", Text: "look\nhere"}, {ID: "t1", Kind: "text", Text: "I \x1b[1;31mwill\x1b[0m, at once."}})
	c.Put(Item{ID: "n1", Kind: "notice", Text: "Stopped"})
	shows("\nStopped")

	ends := func(reason string) {
		c.Update(func(s *State) { s.EndedBecause = reason })
		c.SetStatus(StatusEnded)
	}
	ends("claude was not found on this host")
	shows("\nclaude was not found on this host")
	c.SetStatus(StatusIdle)
	c.Put(Item{ID: "n2", Kind: "notice", Text: "Claude ended: out of memory"})
	ends("out of memory")
	c.Put(Item{ID: "n3", Kind: "notice", Text: "the end"})
	shows("\nClaude ended: out of memory\nthe end")
}
