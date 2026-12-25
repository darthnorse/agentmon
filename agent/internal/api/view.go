package api

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"slices"
	"sync"
	"time"

	"agentmon/agent/internal/config"
	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/claude"
	"agentmon/agent/internal/state"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

// quitTimeout leaves time within shared.ViewTimeout to replace the pane. A var for
// the tests.
var quitTimeout = 15 * time.Second

// Shown to the user as they are.
var (
	errNoAnswer  = errors.New("The conversation does not answer.")
	errUnknownID = conversation.Refusal("Send a message first")
)

// ViewHandler serves POST /sessions/view?target=<label>, which goes on with the
// session's conversation in the other view, in the same pane. The machine is
// the one that hooks and conversations report to, and the watcher the one of the
// SessionsHandler.
func ViewHandler(cfg config.Config, run tmux.Runner, m *state.Machine, watcher *conversation.Watcher, conversations Conversations) http.HandlerFunc {
	var switching sync.Map // sessions, by target and name
	return func(w http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(w, r.Body, maxCreateBody)
		var req shared.ViewRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSONError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		if req.Name == "" {
			writeJSONError(w, http.StatusBadRequest, "name is required")
			return
		}
		if req.View != shared.ViewConversation && req.View != shared.ViewTerminal {
			writeJSONError(w, http.StatusBadRequest, "view must be conversation or terminal")
			return
		}
		t, ok := cfg.ResolveTarget(r.URL.Query().Get("target"))
		if !ok {
			writeJSONError(w, http.StatusNotFound, "unknown target")
			return
		}
		// Otherwise a second request that found the pane as it was would replace what
		// the first has just started there.
		session := [2]string{t.Label, req.Name}
		if _, taken := switching.LoadOrStore(session, true); taken {
			writeJSONError(w, http.StatusConflict, "This session is already being switched.")
			return
		}
		defer switching.Delete(session)

		// A client that leaves does not end this: the program in the pane may have
		// quit already, and nothing else would take its place.
		ctx, cancel := context.WithTimeout(context.WithoutCancel(r.Context()), shared.ViewTimeout)
		defer cancel()
		err := conversations.view(ctx, run, m, watcher, discoverOpts(cfg, t), req)
		var refusal conversation.Refusal
		switch {
		case errors.As(err, &refusal):
			writeJSONError(w, http.StatusConflict, refusal.Error())
			return
		case errors.Is(err, tmux.ErrNoSession):
			writeJSONError(w, http.StatusNotFound, "no such session")
			return
		case err != nil:
			log.Printf("sessions: view failed (target=%q name=%q view=%q): %v", t.Label, req.Name, req.View, err)
			if errors.Is(err, errNoAnswer) {
				writeJSONError(w, http.StatusBadGateway, errNoAnswer.Error())
				return
			}
			writeJSONError(w, http.StatusInternalServerError, "switch failed")
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(shared.CreateSessionResponse{Name: req.Name})
	}
}

// view returns a conversation.Refusal if the session has to stay as it is.
func (c Conversations) view(ctx context.Context, run tmux.Runner, m *state.Machine, watcher *conversation.Watcher, opts tmux.DiscoverOpts, req shared.ViewRequest) error {
	found, err := tmux.DiscoverDetailed(ctx, run, opts)
	if err != nil {
		return err
	}
	i := slices.IndexFunc(found.Sessions, func(s shared.Session) bool { return s.Name == req.Name })
	if i < 0 {
		return tmux.ErrNoSession
	}
	session := found.Sessions[i]
	for _, pane := range sessionPaneIDs(session) {
		mark, marked := found.Conversations[pane]
		if !marked {
			continue
		}
		quitCtx, cancel := context.WithTimeout(ctx, quitTimeout)
		defer cancel()
		start, err := conversation.Quit(quitCtx, mark.Socket, req.Stop)
		if errors.As(err, new(conversation.Refusal)) {
			return err
		}
		if err != nil {
			return fmt.Errorf("%w %w", errNoAnswer, err)
		}
		if req.View == shared.ViewConversation {
			if err := c.converse(ctx, run, opts.SocketName, pane, mark.Agent, start, nil); err != nil {
				return err
			}
			watcher.Drop(opts.TargetLabel, pane)
			return nil
		}
		if err := tmux.Respawn(ctx, run, opts.SocketName, pane, start.Folder, terminalCommand(mark.Agent, start, c.Root), nil); err != nil {
			return err
		}
		watcher.Drop(opts.TargetLabel, pane) // or its last report could replace what is kept
		m.Keep(opts.TargetLabel, pane, state.Known{ID: start.ID, Mode: start.Mode, Model: start.Model, Effort: start.Effort})
		return nil
	}

	if req.View == shared.ViewTerminal {
		return nil
	}
	pane, start, err := c.fromTerminal(m, opts.TargetLabel, session)
	if err != nil {
		return err
	}
	if kept := recordOf(found.Known[pane.ID]); kept.Program != "" {
		running, err := tmux.Foreground(ctx, run, opts.SocketName, pane.ID)
		if err != nil {
			return err
		}
		if running != kept.Program {
			// Codex has started again since the last listing. It does not tell that it ends.
			m.Keep(opts.TargetLabel, pane.ID, state.Known{})
			if err := tmux.Remember(ctx, run, opts.SocketName, pane.ID, ""); err != nil {
				return err
			}
			return errUnknownID
		}
	}
	s, _ := m.Pane(opts.TargetLabel, pane.ID)
	if !req.Stop {
		switch s {
		case shared.StateWorking, shared.StateBlocked:
			return conversation.ErrBusy
		case shared.StateUnknown:
			return conversation.Refusal("AgentMon does not know whether the agent is working.")
		}
	}
	// Hooks also speak for an agent that Claude runs itself, with the id of that one.
	// Idle, Claude may have no history yet, as nothing was said.
	if pane.Command == "claude" && s != shared.StateIdle && !claude.Stored(c.ClaudeHome, start.ID) {
		return errUnknownID
	}
	start.Mode = cmp.Or(start.Mode, agents[pane.Command].asksFirst) // the host's own mode may allow more
	processes, err := tmux.PaneProcesses(ctx, run, opts.SocketName, pane.ID)
	if err != nil {
		return err
	}
	return c.converse(ctx, run, opts.SocketName, pane.ID, pane.Command, start, processes)
}

func (c Conversations) converse(ctx context.Context, run tmux.Runner, socket, pane, agent string, s conversation.Start, after []int) error {
	mark := c.mark(agent)
	return tmux.Respawn(ctx, run, socket, pane, s.Folder, conversation.PaneCommand(c.Program, mark, s, after), &mark)
}

// fromTerminal returns the pane of a terminal that can be a conversation, and what
// to start that with. The error is a conversation.Refusal.
func (c Conversations) fromTerminal(m *state.Machine, target string, session shared.Session) (shared.Pane, conversation.Start, error) {
	refuse := func(reason string) (shared.Pane, conversation.Start, error) {
		return shared.Pane{}, conversation.Start{}, conversation.Refusal(reason)
	}
	if len(sessionPaneIDs(session)) != 1 {
		return refuse("Not with more than one pane")
	}
	pane := session.Windows[0].Panes[0]
	if !runsAgent(pane) {
		return refuse("Neither Claude nor Codex runs here")
	}
	if !slices.Contains(c.Found(), pane.Command) {
		return refuse(agents[pane.Command].name + " was not found on this server")
	}
	known := m.Known(target, pane.ID)
	if known.ID == "" || agents[pane.Command].startIsHeard && !known.Heard {
		return shared.Pane{}, conversation.Start{}, errUnknownID
	}
	if agents[pane.Command].asksFirst == "" && known.Heard {
		// Codex has kept all three with the message, and only gives back an effort when
		// it is not told a model. Its hooks don't tell the effort, nor its own mode.
		known.Mode, known.Model, known.Effort = "", "", ""
	}
	return pane, conversation.Start{ID: known.ID, Folder: pane.Cwd, Model: known.Model, Mode: known.Mode, Effort: known.Effort}, nil
}

// terminalCommand leaves a login shell when the program ends. The program runs
// through env, or the user's shell could have a function of that name which adds
// options.
func terminalCommand(agent string, s conversation.Start, root bool) string {
	command := append([]string{"env"}, agents[agent].inTerminal(s, root)...)
	return tmux.LoginShell(tmux.Quote(command...) + `; exec "$SHELL" -l`)
}
