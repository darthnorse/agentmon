package tmux

import (
	"bytes"
	"context"
	"fmt"
	"os/exec"
	"regexp"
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
)

// CreateConversation is CreateSession for a conversation. Its pane is never
// listed without the marks, as one tmux command creates it and sets them.
func CreateConversation(ctx context.Context, run Runner, socket, name, cwd, command string, m Mark) error {
	// Without "=" and ":" this could be another session whose name starts alike.
	pane := "=" + name + ":"
	return newSession(ctx, run, with(socketArgs(socket), "new-session", "-d", "-s", name, "-c", cwd, "--", command,
		";", "set-option", "-p", "-t", pane, agentOption, m.Agent,
		";", "set-option", "-p", "-t", pane, socketOption, m.Socket), command)
}

// tmux expands formats in a folder: ## is one #, except before [, where it leaves
// every # as it is.
var hashes = regexp.MustCompile(`#+\[?`)

func literal(folder string) string {
	return hashes.ReplaceAllStringFunc(folder, func(found string) string {
		if strings.HasSuffix(found, "[") {
			return found
		}
		return found + found
	})
}

// Respawn ends what runs in a pane and starts a command there. A pane without a
// mark is a terminal.
func Respawn(ctx context.Context, run Runner, socket, pane, folder, command string, m *Mark) error {
	args := with(socketArgs(socket), "respawn-pane", "-k", "-t", pane, "-c", literal(folder), "--", command)
	if m == nil {
		args = append(args,
			";", "set-option", "-p", "-u", "-t", pane, agentOption,
			";", "set-option", "-p", "-u", "-t", pane, socketOption)
	} else {
		args = append(args,
			";", "set-option", "-p", "-t", pane, agentOption, m.Agent,
			";", "set-option", "-p", "-t", pane, socketOption, m.Socket)
	}
	_, err := run(ctx, args...)
	return err
}

// PaneProcesses lists the processes on the terminal of a pane.
func PaneProcesses(ctx context.Context, run Runner, socket, pane string) ([]int, error) {
	terminal, err := run(ctx, with(socketArgs(socket), "display-message", "-p", "-t", pane, "#{pane_tty}")...)
	if err != nil {
		return nil, err
	}
	list, err := exec.CommandContext(ctx, "ps", "-o", "pid=", "-t", string(bytes.TrimSpace(terminal))).Output()
	if err != nil {
		return nil, fmt.Errorf("ps: %w", err)
	}
	var processes []int
	for _, field := range strings.Fields(string(list)) {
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
