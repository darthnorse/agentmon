package api

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"agentmon/agent/internal/config"
	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/claude"
	"agentmon/agent/internal/conversation/codex"
	"agentmon/agent/internal/report"
	"agentmon/agent/internal/state"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

// agentTmuxTimeout bounds each tmux-shelling handler so a hung `tmux` invocation
// cannot pin the request goroutine — the http.Server ReadTimeout only covers
// reading the request, not the handler's shell-out. A var (not const) so tests
// can shorten it.
var agentTmuxTimeout = 10 * time.Second

// withTmuxTimeout derives the per-request context that bounds a tmux shell-out
// (see agentTmuxTimeout). The caller must defer the returned cancel.
func withTmuxTimeout(r *http.Request) (context.Context, context.CancelFunc) {
	return context.WithTimeout(r.Context(), agentTmuxTimeout)
}

// captureTimeout bounds KillSessionHandler's pre-kill usage capture,
// independently of agentTmuxTimeout. The capturer's /proc + filesystem walks
// are best-effort and can be slow; this cap keeps a slow capture from ever
// eating into the kill's own budget (the kill is REQUIRED — worktree teardown
// and retry retirement depend on it — while a lost capture just means no
// usage snapshot). A var so tests can shorten it.
var captureTimeout = 3 * time.Second

// Discoverer resolves a target's live session tree. Injected so the handler is
// testable without a real tmux (production binds tmux.DiscoverDetailed + tmux.ExecRunner).
type Discoverer func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error)

func discoverOpts(cfg config.Config, t config.Target) tmux.DiscoverOpts {
	return tmux.DiscoverOpts{ServerID: cfg.ServerID, TargetLabel: t.Label, SocketName: t.SocketName}
}

// SessionsHandler serves GET /sessions?target=<label>. Target resolves via config
// (empty → default); discovery runs through the injected Discoverer.
// m is the state machine used to stamp each session's rolled-up state;
// a nil machine leaves every session with StateUnknown (hooks disabled).
// sizers adds the agent's own size-imposing connections to each session's SizedBy.
// watcher, unless nil, is told which panes are conversations.
// run keeps what the machine knows of the terminals on their panes.
func SessionsHandler(cfg config.Config, discover Discoverer, run tmux.Runner, m *state.Machine, sizers *Sizers, watcher *conversation.Watcher, conversations Conversations) http.HandlerFunc {
	memory := memory{run: run, m: m, read: map[string]bool{}}
	return func(w http.ResponseWriter, r *http.Request) {
		t, ok := cfg.ResolveTarget(r.URL.Query().Get("target"))
		if !ok {
			writeJSONError(w, http.StatusNotFound, "unknown target")
			return
		}
		ctx, cancel := withTmuxTimeout(r)
		defer cancel()
		discoveryStartedAt := time.Now()
		discovery, err := discover(ctx, discoverOpts(cfg, t))
		if err != nil {
			log.Printf("sessions: discovery failed (target=%q): %v", t.Label, err)
			writeJSONError(w, http.StatusInternalServerError, "discovery failed")
			return
		}
		sessions := discovery.Sessions
		if sessions == nil {
			sessions = []shared.Session{}
		}
		if m != nil && !discovery.Partial {
			m.Reconcile(t.Label, livePanes(sessions), discoveryStartedAt)
		}
		if watcher != nil {
			if discovery.Partial {
				watcher.Connect(t.Label, discovery.Conversations)
			} else {
				watcher.Sync(t.Label, discovery.Conversations)
			}
		}
		if m != nil {
			memory.update(ctx, t, discovery)
		}
		stampState(m, t.Label, sessions, conversations)
		for i := range sessions {
			sessions[i].SizedBy += sizers.Count(t.Label, sessionPaneIDs(sessions[i]))
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(shared.SessionList{Sessions: sessions})
	}
}

// livePanes has all panes, and whether Claude or Codex runs in each.
func livePanes(sessions []shared.Session) map[string]bool {
	panes := map[string]bool{}
	for _, session := range sessions {
		for _, window := range session.Windows {
			for _, pane := range window.Panes {
				panes[pane.ID] = pane.Conversation != "" || isAgent(pane.Command)
			}
		}
	}
	return panes
}

func hasConversation(session shared.Session) bool {
	return slices.ContainsFunc(session.Windows, func(w shared.Window) bool {
		return slices.ContainsFunc(w.Panes, func(p shared.Pane) bool { return p.Conversation != "" })
	})
}

func sessionPaneIDs(session shared.Session) []string {
	var panes []string
	for _, window := range session.Windows {
		for _, pane := range window.Panes {
			panes = append(panes, pane.ID)
		}
	}
	return panes
}

// maxCreateBody caps the POST /sessions request body. The body is a tiny JSON
// object (name + optional cwd/command); anything larger is malformed or
// hostile. The cap also implicitly bounds kickoff command length.
const maxCreateBody = 8 << 10 // 8 KiB

// SessionCreator creates a detached tmux session named name with working
// directory cwd — and, when command is non-empty, running command as the
// session's shell-command (the session ends when it exits). It is the DI seam
// for CreateSessionHandler (mirrors Discoverer): production binds
// tmux.CreateSession + tmux.ExecRunner; tests inject a fake that records its
// arguments.
type SessionCreator func(ctx context.Context, socket, name, cwd, command string) error

// Conversations is what the handlers need to run conversations on this host.
type Conversations struct {
	Program string          // path of the agent itself, which their panes run
	Sockets string          // folder of their sockets
	Found   func() []string // which of claude and codex the host has
	Root    bool            // the agent, and so the programs, run as root
	// ClaudeHome is where Claude keeps its histories.
	ClaudeHome string
	// Create is SessionCreator for a conversation: production binds
	// tmux.CreateConversation + tmux.ExecRunner.
	Create func(ctx context.Context, socket, name, cwd, command string, m tmux.Mark) error
}

func (c Conversations) mark(agent string) tmux.Mark {
	return tmux.Mark{Agent: agent, Socket: filepath.Join(c.Sockets, conversation.NewID()[:8]+".sock")}
}

func (c Conversations) create(ctx context.Context, socket, name, folder, agent, mode string) error {
	mark := c.mark(agent)
	command := conversation.PaneCommand(c.Program, mark, conversation.Start{Folder: folder, Mode: mode}, nil)
	return c.Create(ctx, socket, name, folder, command, mark)
}

// agents has what the handlers need to know of each one, by the name of its
// program.
var agents = map[string]struct {
	name        string
	skipsChecks string // the mode without any checks
	// asksFirst is the mode for a terminal whose mode is unknown. It is empty for
	// Codex: what its hooks say is not one of its modes, and it tells itself.
	asksFirst string
	// startIsHeard says that hooks speak as soon as the program starts. While they
	// have not, another one may run than the one that was kept.
	startIsHeard bool
	inTerminal   func(s conversation.Start, root bool) []string
}{
	"claude": {"Claude", claude.SkipsChecks, claude.AsksFirst, true, claude.InTerminal},
	"codex":  {"Codex", codex.SkipsChecks, "", false, func(s conversation.Start, _ bool) []string { return codex.InTerminal(s) }},
}

func isAgent(program string) bool {
	_, ok := agents[program]
	return ok
}

// refusal is why no conversation can be created as asked, or empty.
func (c Conversations) refusal(req shared.CreateSessionRequest) string {
	switch {
	case req.Agent == "" && req.SkipChecks:
		return "skipChecks needs an agent"
	case req.Agent == "":
		return ""
	case req.Command != "":
		return "choose an agent or a command"
	case !isAgent(req.Agent):
		return "unknown agent"
	case !slices.Contains(c.Found(), req.Agent):
		return req.Agent + " was not found on this host"
	}
	return ""
}

// CreateSessionHandler serves POST /sessions?target=<label>. It is the agent's
// exec boundary for session creation (§12.2 / §13.6): the body's name is
// re-validated against the shared charset rule, a non-empty command is executed
// as the session's shell-command (the orchestrator's kickoff path; authz note in
// design doc D13 — session-create + send-keys already grant arbitrary exec, so
// this adds no new capability), the target resolves via config, and the requested
// cwd is allow-listed against cfg.SessionDirs (defaulting to the agent user's home)
// before any tmux invocation. The SessionCreator does the actual no-shell exec.
// A body with an agent creates a conversation instead.
// On success it returns 200 {"name":...}; the hub re-lists and returns the full
// Session.
func CreateSessionHandler(cfg config.Config, create SessionCreator, conversations Conversations) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(w, r.Body, maxCreateBody)
		var req shared.CreateSessionRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSONError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		if err := shared.ValidateSessionName(req.Name); err != nil {
			writeJSONError(w, http.StatusBadRequest, err.Error())
			return
		}
		if strings.ContainsRune(req.Command, 0) {
			// A NUL can't be an OS argument — exec would fail with an opaque
			// 500; reject it as the client error it is.
			writeJSONError(w, http.StatusBadRequest, "command contains invalid bytes")
			return
		}
		if refusal := conversations.refusal(req); refusal != "" {
			writeJSONError(w, http.StatusBadRequest, refusal)
			return
		}
		t, ok := cfg.ResolveTarget(r.URL.Query().Get("target"))
		if !ok {
			writeJSONError(w, http.StatusNotFound, "unknown target")
			return
		}
		cwd, err := tmux.ValidateCwd(req.Cwd, cfg.AllowedDirs())
		if err != nil {
			writeJSONError(w, http.StatusBadRequest, err.Error())
			return
		}
		ctx, cancel := withTmuxTimeout(r)
		defer cancel()
		if req.Agent == "" {
			err = create(ctx, t.SocketName, req.Name, cwd, req.Command)
		} else {
			mode := ""
			if req.SkipChecks {
				mode = agents[req.Agent].skipsChecks
			}
			err = conversations.create(ctx, t.SocketName, req.Name, cwd, req.Agent, mode)
		}
		if err != nil {
			if errors.Is(err, tmux.ErrSessionExists) {
				writeJSONError(w, http.StatusConflict, "a session with that name already exists")
				return
			}
			log.Printf("sessions: create failed (target=%q name=%q): %v", t.Label, req.Name, err)
			writeJSONError(w, http.StatusInternalServerError, "create failed")
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(shared.CreateSessionResponse{Name: req.Name})
	}
}

// SessionRenamer renames an existing tmux session on the given socket. DI seam for
// RenameSessionHandler (mirrors SessionCreator): production binds tmux.RenameSession
// + tmux.ExecRunner; tests inject a fake.
type SessionRenamer func(ctx context.Context, socket, from, to string) error

// RenameSessionHandler serves POST /sessions/rename?target=<label>. The body's `to`
// is re-validated against the shared charset rule; `from` must be non-empty (an
// existing tmux name). Maps tmux.ErrSessionExists→409 and tmux.ErrNoSession→404.
func RenameSessionHandler(cfg config.Config, rename SessionRenamer) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(w, r.Body, maxCreateBody)
		var req shared.RenameSessionRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSONError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		if req.From == "" {
			writeJSONError(w, http.StatusBadRequest, "from is required")
			return
		}
		if err := shared.ValidateSessionName(req.To); err != nil {
			writeJSONError(w, http.StatusBadRequest, err.Error())
			return
		}
		t, ok := cfg.ResolveTarget(r.URL.Query().Get("target"))
		if !ok {
			writeJSONError(w, http.StatusNotFound, "unknown target")
			return
		}
		ctx, cancel := withTmuxTimeout(r)
		defer cancel()
		if err := rename(ctx, t.SocketName, req.From, req.To); err != nil {
			switch {
			case errors.Is(err, tmux.ErrSessionExists):
				writeJSONError(w, http.StatusConflict, "a session with that name already exists")
			case errors.Is(err, tmux.ErrNoSession):
				writeJSONError(w, http.StatusNotFound, "no such session")
			default:
				log.Printf("sessions: rename failed (target=%q from=%q to=%q): %v", t.Label, req.From, req.To, err)
				writeJSONError(w, http.StatusInternalServerError, "rename failed")
			}
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(shared.CreateSessionResponse{Name: req.To})
	}
}

// SessionKiller terminates an existing tmux session on the given socket. DI seam
// for KillSessionHandler (mirrors SessionRenamer): production binds tmux.KillSession
// + tmux.ExecRunner; tests inject a fake.
type SessionKiller func(ctx context.Context, socket, name string) error

// KillSessionHandler serves POST /sessions/kill?target=<label>. The body's `name`
// must be a non-empty existing tmux session name; the target resolves via config
// (the agent's own socket — never client-controlled). Maps tmux.ErrNoSession→404.
//
// Task 10 (reap snapshot): BEFORE killing, capture runs against the target
// session — tmux `display-message -t <session_name>` targets that session's
// active pane, so the session NAME doubles as the capturer's `pane` arg — and
// the resulting usage (if any) rides the success response, stamped with the
// AGENT's own clock (CapturedAt), so the hub can record the session's
// terminal boundary before it's gone without trusting its own (possibly
// skewed) clock. capture is best-effort like the report intake's: a nil
// capturer/result, or even a panic inside it, must never turn a valid kill
// into a failed one.
//
// capture runs in its OWN goroutine against a buffered result channel: the
// capturer is a synchronous call (a hung syscall inside it can't be
// interrupted just because its ctx expired), so the handler goroutine
// SELECTs between that result and a captureTimeout deadline instead of
// blocking on the call directly. If the timeout wins, the handler proceeds
// with nil usage and simply stops waiting — the channel is buffered so the
// still-running goroutine's eventual send never blocks, and any ctx-aware
// walk inside capture unwinds once capCtx's own timeout expires. A recover()
// inside the goroutine keeps a capture panic from ever crashing it.
//
// The kill runs under a DETACHED context — context.WithoutCancel(r.Context())
// rebounded by agentTmuxTimeout — so it is unaffected by however long capture
// took AND cannot be aborted by the inbound request's own cancellation (e.g.
// the hub client disconnecting or timing out while capture was still
// running). The kill is REQUIRED (worktree teardown / retry retirement
// depend on it) and ALWAYS runs after the capture select, regardless of
// capture's outcome; the capture is not required.
//
// CapturedAt is stamped the moment a non-empty capture result is observed —
// not after kill returns — so a slow kill can never shift the reap boundary
// the hub records.
func KillSessionHandler(cfg config.Config, kill SessionKiller, capture report.UsageCapturer) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(w, r.Body, maxCreateBody)
		var req shared.KillSessionRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSONError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		// Only non-empty is checked here — no charset constraint. This is deliberate:
		// the name comes from the agent's own session list and is routed through the
		// config-scoped socket, and tmux.KillSession pins it with the "=" exact-match
		// prefix so a glob/`:` in a name can't select a different session (there is no
		// shell either — the name is a direct argv token). We do NOT ValidateSessionName
		// here because a session may have been created directly via tmux with a name
		// outside the create/rename charset, and the operator must still be able to
		// kill it; exact-match keeps that safe.
		if req.Name == "" {
			writeJSONError(w, http.StatusBadRequest, "name is required")
			return
		}
		t, ok := cfg.ResolveTarget(r.URL.Query().Get("target"))
		if !ok {
			writeJSONError(w, http.StatusNotFound, "unknown target")
			return
		}
		var usage []shared.Usage
		var capturedAt string
		if capture != nil {
			capCtx, capCancel := context.WithTimeout(r.Context(), captureTimeout)
			resultCh := make(chan []shared.Usage, 1) // buffered: a late/discarded send must never block
			go func() {
				defer capCancel()
				var result []shared.Usage
				func() {
					defer func() { _ = recover() }() // capture is best-effort; a panic must not crash the goroutine
					result = capture(capCtx, t.SocketName, req.Name)
				}()
				resultCh <- result
			}()
			select {
			case usage = <-resultCh:
			case <-time.After(captureTimeout):
				// Capture is taking too long — proceed with nil usage. The
				// goroutine above keeps running; capCtx's own timeout unwinds
				// any ctx-aware walk inside it, and the buffered channel means
				// its eventual (unread) send never blocks.
			}
			if len(usage) > 0 {
				// The agent's own clock, second precision RFC3339 to match report
				// Ts's lexicographic-ordering contract — never RFC3339Nano. Stamped
				// NOW, at capture time, not after the kill below completes.
				capturedAt = time.Now().UTC().Format(time.RFC3339)
			}
		}
		// Detached from r.Context(): request cancellation (e.g. the hub client
		// disconnecting or timing out while capture ran) must never abort the
		// REQUIRED kill. Still bounded by agentTmuxTimeout so a hung tmux
		// invocation can't pin the goroutine forever.
		killCtx, killCancel := context.WithTimeout(context.WithoutCancel(r.Context()), agentTmuxTimeout)
		defer killCancel()
		if err := kill(killCtx, t.SocketName, req.Name); err != nil {
			if errors.Is(err, tmux.ErrNoSession) {
				writeJSONError(w, http.StatusNotFound, "no such session")
				return
			}
			log.Printf("sessions: kill failed (target=%q name=%q): %v", t.Label, req.Name, err)
			writeJSONError(w, http.StatusInternalServerError, "kill failed")
			return
		}
		resp := shared.KillSessionResponse{Usage: usage, CapturedAt: capturedAt}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(resp)
	}
}

// stampState fills Session.State from the machine's per-pane states (rolled up),
// and CanConverse, WhyNot and Mode. A nil machine (hooks disabled) leaves every session
// StateUnknown.
func stampState(m *state.Machine, target string, sessions []shared.Session, conversations Conversations) {
	for i := range sessions {
		sessions[i].State = shared.StateUnknown
	}
	if m == nil {
		return
	}
	for i := range sessions {
		sessions[i].State = m.Rollup(target, sessionPaneIDs(sessions[i]))
		if hasConversation(sessions[i]) {
			continue
		}
		if _, start, err := conversations.fromTerminal(m, target, sessions[i]); err != nil {
			sessions[i].WhyNot = err.Error()
		} else {
			sessions[i].CanConverse, sessions[i].Mode = true, claude.ModeName(start.Mode)
		}
	}
}

func writeJSONError(w http.ResponseWriter, code int, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": msg})
}
