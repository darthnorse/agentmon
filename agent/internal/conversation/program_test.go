package conversation

import (
	"context"
	"os"
	"os/exec"
	"slices"
	"strings"
	"syscall"
	"testing"
	"testing/synctest"
	"time"

	"agentmon/agent/internal/tmux"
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

func TestPaneCommand(t *testing.T) {
	mark := tmux.Mark{Agent: "claude", Socket: "/s/1.sock"}
	for want, got := range map[string]string{
		`--agent claude --socket /s/1.sock --folder /it's here`: PaneCommand("echo", mark, Start{Folder: "/it's here"}, nil),
		`--agent claude --socket /s/1.sock --id 1-2 --folder /w --model opus[1m] --mode plan --effort high --after 12,34`: PaneCommand("echo", mark,
			Start{ID: "1-2", Folder: "/w", Model: "opus[1m]", Mode: "plan", Effort: "high"}, []int{12, 34}),
	} {
		cmd := exec.Command("bash", "-c", got)
		cmd.Env = []string{"HOME=" + t.TempDir(), "SHELL=/bin/bash", "PATH=/usr/bin:/bin"}
		// A system-wide profile may print a greeting before the command.
		if out, err := cmd.Output(); err != nil || !strings.HasSuffix("\n"+string(out), "\nconversation "+want+"\n") {
			t.Errorf("%s runs %q, %v; want %q", got, out, err, want)
		}
	}
}
