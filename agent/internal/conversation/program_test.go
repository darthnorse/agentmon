package conversation

import (
	"context"
	"os"
	"testing"
	"time"
)

func TestNothingStartsOnceTheSessionIsKilled(t *testing.T) {
	c := New("claude", time.Now)
	a := &fakeAdapter{c: c}
	ctx, cancel := context.WithCancel(t.Context())
	s := &server{c: c, a: a}
	err := s.serve(ctx, socketPath(t), func() {
		cancel()
		s.startAfter([]int{os.Getpid()}, Start{})
	})
	if err != nil {
		t.Error(err)
	}
	wantCalls(t, a)
}
