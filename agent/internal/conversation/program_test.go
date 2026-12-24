package conversation

import (
	"context"
	"os"
	"slices"
	"syscall"
	"testing"
	"testing/synctest"
	"time"
)

func TestOnlyWhatHasNotEndedIsKilled(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var killed []int
		waitFor(t.Context(), []int{1, 2, 3}, func(pid int, signal syscall.Signal) error {
			if signal == syscall.SIGKILL {
				killed = append(killed, pid)
			} else if pid == 1 || slices.Contains(killed, pid) {
				return syscall.ESRCH
			}
			return nil
		})
		if want := []int{2, 3}; !slices.Equal(killed, want) {
			t.Errorf("killed %v, want %v", killed, want)
		}
	})
}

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
