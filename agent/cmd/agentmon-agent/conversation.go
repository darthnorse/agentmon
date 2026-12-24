package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/claude"
	"agentmon/agent/internal/conversation/codex"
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
		Start:        conversation.Start{ID: *id, Folder: *folder, Model: *model, Mode: *mode},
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
