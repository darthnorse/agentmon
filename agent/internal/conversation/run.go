package conversation

import (
	"context"
	"encoding/json"
	"sync"
	"time"
)

// Run is a program from its start to its end. An adapter embeds it in what it
// keeps about the program, and guards both with one lock.
type Run struct {
	Opened bool          // the start has succeeded, so that the user is told of the end
	Reason string        // why it ended by itself, for after Gone
	Gone   chan struct{} // closed once it says nothing more to the conversation

	c       *Conversation
	process *Process
	mu      *sync.Mutex
	closing bool
}

func NewRun(c *Conversation, process *Process, mu *sync.Mutex) *Run {
	return &Run{Gone: make(chan struct{}), c: c, process: process, mu: mu}
}

// Listen gives handle every message until Close, and calls end when the program
// has gone, both with the lock held. It closes the program when ctx ends.
func Listen[M any](ctx context.Context, r *Run, patience time.Duration, handle func(M), end func()) {
	forget := context.AfterFunc(ctx, func() { r.Close(patience) })
	go func() {
		defer close(r.Gone)
		defer forget()
		reason := r.process.Read(func(line []byte) {
			// An error is ignored: a field of an unexpected type stays empty while
			// the others are read, and what is not JSON gives an empty message.
			var m M
			json.Unmarshal(line, &m)
			r.mu.Lock()
			defer r.mu.Unlock()
			if !r.closing {
				handle(m)
			}
		})
		r.mu.Lock()
		defer r.mu.Unlock()
		end()
		if r.closing {
			return
		}
		r.Reason = reason
		if r.Opened {
			r.c.Put(Item{ID: NewID(), Kind: "notice", Text: r.process.name + " ended: " + reason, Offer: "restart"})
			r.c.Update(func(state *State) { state.EndedBecause = reason })
			r.c.SetStatus(StatusEnded)
		}
	}()
}

func (r *Run) Close(patience time.Duration) {
	r.mu.Lock()
	r.closing = true
	r.mu.Unlock()
	r.process.Close(patience, r.Gone)
}
