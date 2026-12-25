package tmux

import (
	"bytes"
	"context"
	"fmt"
	"os/exec"
	"strconv"
	"strings"
)

// Mark is what the agent keeps on a pane that is a conversation.
type Mark struct {
	Agent  string // claude or codex
	Socket string // full path of the socket that serves the conversation
}

const (
	agentOption  = "@agentmon_conversation"
	socketOption = "@agentmon_socket"
	knownOption  = "@agentmon_known"
)

// CreateConversation is CreateSession for a conversation. Its pane is never
// listed without the marks, as one tmux command creates it and sets them.
func CreateConversation(ctx context.Context, run Runner, socket, name, cwd, command string, m Mark) error {
	// Without "=" and ":" this could be another session whose name starts alike.
	pane := "=" + name + ":"
	args := with(socketArgs(socket), "new-session", "-d", "-s", name, "-c", literal(cwd), "--", command)
	return newSession(ctx, run, append(args, marking(pane, &m)...), command)
}

// marking continues a tmux command with those that mark a pane, or without a mark
// remove it.
func marking(pane string, m *Mark) []string {
	if m == nil {
		return []string{
			";", "set-option", "-p", "-u", "-t", pane, agentOption,
			";", "set-option", "-p", "-u", "-t", pane, socketOption,
		}
	}
	return []string{
		";", "set-option", "-p", "-t", pane, agentOption, m.Agent,
		";", "set-option", "-p", "-t", pane, socketOption, m.Socket,
	}
}

// Respawn ends what runs in a pane and starts a command there. A pane without a
// mark is a terminal.
func Respawn(ctx context.Context, run Runner, socket, pane, folder, command string, m *Mark) error {
	args := with(socketArgs(socket), "respawn-pane", "-k", "-t", pane, "-c", literal(folder), "--", command)
	_, err := run(ctx, append(args, marking(pane, m)...)...)
	return err
}

// Remember keeps a text on a pane for as long as there is the pane. An empty one
// removes it. Discovery gives it back.
func Remember(ctx context.Context, run Runner, socket, pane, known string) error {
	args := with(socketArgs(socket), "set-option", "-p", "-t", pane, knownOption, known)
	if known == "" {
		args = with(socketArgs(socket), "set-option", "-p", "-u", "-t", pane, knownOption)
	}
	_, err := run(ctx, args...)
	return err
}

// Foreground is the process group that has the terminal of a pane. A program that a
// shell starts there gets one of its own, so another one has another number.
func Foreground(ctx context.Context, run Runner, socket, pane string) (string, error) {
	groups, err := onTerminal(ctx, run, socket, pane, "tpgid=")
	if err != nil {
		return "", err
	}
	if len(groups) == 0 {
		return "", fmt.Errorf("no process in pane %s", pane)
	}
	return groups[0], nil
}

// onTerminal is what ps says of each process on the terminal of a pane.
func onTerminal(ctx context.Context, run Runner, socket, pane, field string) ([]string, error) {
	terminal, err := run(ctx, with(socketArgs(socket), "display-message", "-p", "-t", pane, "#{pane_tty}")...)
	if err != nil {
		return nil, err
	}
	list, err := exec.CommandContext(ctx, "ps", "-o", field, "-t", string(bytes.TrimSpace(terminal))).Output()
	if err != nil {
		return nil, fmt.Errorf("ps: %w", err)
	}
	return strings.Fields(string(list)), nil
}

// PaneProcesses lists the processes on the terminal of a pane.
func PaneProcesses(ctx context.Context, run Runner, socket, pane string) ([]int, error) {
	list, err := onTerminal(ctx, run, socket, pane, "pid=")
	if err != nil {
		return nil, err
	}
	var processes []int
	for _, field := range list {
		pid, err := strconv.Atoi(field)
		if err != nil {
			return nil, err
		}
		processes = append(processes, pid)
	}
	return processes, nil
}

// LoginShell wraps a command for a pane so that it finds the programs that one
// typed there would. tmux sets SHELL to its default-shell.
func LoginShell(command string) string {
	return `exec "$SHELL" -lic ` + Quote(command)
}

// Quote makes one shell command of a program and its arguments.
func Quote(args ...string) string {
	quoted := make([]string, len(args))
	for i, arg := range args {
		quoted[i] = "'" + strings.ReplaceAll(arg, "'", `'\''`) + "'"
	}
	return strings.Join(quoted, " ")
}

// DefaultShell is the shell of new panes. Without a server, one starts to read
// the user's configuration, and ends again as it has no sessions.
func DefaultShell(ctx context.Context, run Runner, socket string) (string, error) {
	out, err := run(ctx, with(socketArgs(socket), "start-server", ";", "show-options", "-gv", "default-shell")...)
	return string(bytes.TrimSpace(out)), err
}
