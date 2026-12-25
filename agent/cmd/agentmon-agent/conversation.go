package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"agentmon/agent/internal/api"
	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/claude"
	"agentmon/agent/internal/conversation/codex"
	"agentmon/agent/internal/tmux"
)

// conversationMain runs `agentmon-agent conversation`, the program in the pane
// of a session that is a conversation.
func conversationMain(args []string, stdout io.Writer) error {
	fs := flag.NewFlagSet("conversation", flag.ContinueOnError)
	fs.SetOutput(stdout)
	agent := fs.String("agent", "", "claude or codex (required)")
	socket := fs.String("socket", "", "path of the socket to serve the conversation on (required)")
	id := fs.String("id", "", "conversation to resume (default: a new one)")
	folder := fs.String("folder", "", "folder to work in (default: the current one)")
	model := fs.String("model", "", "model to start with (default: the program's own)")
	mode := fs.String("mode", "", "permission mode to start in (default: the program's own)")
	effort := fs.String("effort", "", "effort to start with (default: the program's own)")
	after := fs.String("after", "", "comma-separated ids of processes that must have ended first")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *socket == "" {
		return errors.New("--socket is required")
	}
	if *folder == "" {
		var err error
		if *folder, err = os.Getwd(); err != nil {
			return err
		}
	}
	p := conversation.Program{
		Conversation: conversation.New(*agent, time.Now),
		Socket:       *socket,
		Start:        conversation.Start{ID: *id, Folder: *folder, Model: *model, Mode: *mode, Effort: *effort},
	}
	switch *agent {
	case "claude":
		p.Adapter = claude.New(p.Conversation, "claude")
	case "codex":
		p.Adapter = codex.New(p.Conversation, "codex")
	default:
		return errors.New("--agent must be claude or codex")
	}
	if *after != "" {
		for text := range strings.SplitSeq(*after, ",") {
			pid, err := strconv.ParseUint(text, 10, 31)
			if err != nil || pid == 0 {
				return fmt.Errorf("--after %s: not a list of process ids", *after)
			}
			p.After = append(p.After, int(pid))
		}
	}
	return p.Run(stdout)
}

// hostConversations keeps looking for the programs that this host has, where the
// shell of new panes on the tmux socket would. It has none until it knows where.
func hostConversations(tmuxSocket string) api.Conversations {
	var found atomic.Pointer[[]string]
	found.Store(&[]string{})
	c := api.Conversations{
		Found:      func() []string { return *found.Load() },
		Root:       os.Geteuid() == 0,
		ClaudeHome: claude.Home(),
		Create: func(ctx context.Context, socket, name, cwd, command string, m tmux.Mark) error {
			return tmux.CreateConversation(ctx, tmux.ExecRunner, socket, name, cwd, command, m)
		},
	}
	home, err := os.UserHomeDir()
	if err == nil {
		c.Sockets = filepath.Join(home, ".agentmon", "conversations")
		// Only now: an update replaces the file, and Linux then gives another path.
		c.Program, err = os.Executable()
	}
	if err != nil {
		log.Printf("conversations disabled: %v", err)
		return c
	}
	finder := conversation.Finder{Folders: func() ([]string, error) { return searchPath(tmuxSocket) }}
	go func() {
		for ; ; time.Sleep(5 * time.Minute) {
			programs, err := finder.Find()
			if err != nil {
				log.Printf("conversations: looking for programs: %v", err)
				continue
			}
			found.Store(&programs)
		}
	}()
	return c
}

func searchPath(tmuxSocket string) ([]string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	shell, err := tmux.DefaultShell(ctx, tmux.ExecRunner, tmuxSocket)
	if err != nil {
		return nil, err
	}
	return conversation.SearchPath(context.Background(), shell)
}
