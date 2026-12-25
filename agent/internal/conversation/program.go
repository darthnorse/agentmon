package conversation

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"agentmon/agent/internal/tmux"
)

// Program is a conversation that runs in a terminal of its own.
type Program struct {
	Conversation *Conversation
	Adapter      Adapter
	Socket       string
	Start        Start
	After        []int // processes that may have the same conversation open
}

// Run returns once the terminal has closed or the program was told to end, and
// then nothing that it started is left. After a quit it stays, as the session
// would end with it before the agent has put something else in the pane.
func (p Program) Run(stdout io.Writer) error {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGHUP, syscall.SIGTERM)
	defer stop()
	// Caught instead of ignored: what this starts would ignore them as well.
	signal.Notify(make(chan os.Signal, 1), syscall.SIGINT, syscall.SIGQUIT, syscall.SIGTSTP)

	// On macOS, Ctrl+O would stop all output without -iexten.
	quiet := exec.Command("stty", "-echo", "-icanon", "-isig", "-ixon", "-iexten")
	quiet.Stdin = os.Stdin
	if out, err := quiet.CombinedOutput(); err != nil {
		return fmt.Errorf("stty: %w: %s", err, out)
	}
	go io.Copy(io.Discard, os.Stdin)
	go Print(stdout, p.Conversation)

	defer p.Adapter.Close()
	s := &server{c: p.Conversation, a: p.Adapter}
	return s.serve(ctx, p.Socket, func() { s.startAfter(p.After, p.Start) })
}

// PaneCommand is what a pane runs to be a conversation. agentmon is the path of
// the agent itself, and after is as in Program.
func PaneCommand(agentmon string, m tmux.Mark, s Start, after []int) string {
	processes := make([]string, len(after))
	for i, pid := range after {
		processes[i] = strconv.Itoa(pid)
	}
	args := []string{agentmon, "conversation", "--agent", m.Agent, "--socket", m.Socket}
	for _, option := range [][2]string{
		{"--id", s.ID}, {"--folder", s.Folder}, {"--model", s.Model}, {"--mode", s.Mode}, {"--effort", s.Effort},
		{"--after", strings.Join(processes, ",")},
	} {
		if option[1] != "" {
			args = append(args, option[:]...)
		}
	}
	return tmux.LoginShell(tmux.Quote(args...))
}

func (s *server) startAfter(processes []int, first Start) {
	s.unopened = first.ID
	waitFor(s.ctx, processes, syscall.Kill)
	s.over = s.ctx.Err() != nil
	if !s.over {
		s.start(first)
	}
}

// waitFor kills the processes that still run after 10 s. The id of one that has
// ended may be that of another by then.
func waitFor(ctx context.Context, processes []int, kill func(pid int, signal syscall.Signal) error) {
	patience := time.After(10 * time.Second)
	for i, pid := range processes {
		for kill(pid, 0) == nil {
			select {
			case <-ctx.Done():
				return
			case <-patience:
				for _, pid := range processes[i:] {
					kill(pid, syscall.SIGKILL)
				}
			case <-time.After(20 * time.Millisecond):
			}
		}
	}
}
