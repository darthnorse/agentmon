package tmux

import (
	"bytes"
	"context"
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
