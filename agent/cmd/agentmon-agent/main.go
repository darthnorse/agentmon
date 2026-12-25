package main

import (
	"context"
	"flag"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"time"

	"agentmon/agent/internal/api"
	"agentmon/agent/internal/config"
	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/directive"
	"agentmon/agent/internal/hooks"
	"agentmon/agent/internal/report"
	"agentmon/agent/internal/state"
	"agentmon/agent/internal/tmux"
	"agentmon/agent/internal/uploads"
	"agentmon/agent/internal/usage"
	"agentmon/agent/internal/worktree"
)

var version = "dev"

// newAgentServer builds the agent's HTTP server with Slowloris/hygiene timeouts.
// These mirror the hub's (hubd/cmd/agentmon-hubd/main.go) and are verified
// WS-safe there: after the pane-IO Upgrade the conn is hijacked, so ReadTimeout
// no longer applies. There is deliberately NO WriteTimeout — a global write
// deadline would kill the long-lived terminal WS mid-stream.
func newAgentServer(addr string, h http.Handler) *http.Server {
	return &http.Server{
		Addr:              addr,
		Handler:           h,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
}

// subcommands dispatches every CLI verb; all share func(args, stdout) error.
var subcommands = map[string]func([]string, io.Writer) error{
	"hooks":          hooksMain,
	"hook-test":      hookTestMain,
	"report":         reportMain,
	"import-epics":   importEpicsMain,
	"doctor":         doctorMain,
	"install-skills": installSkillsMain,
	"conversation":   conversationMain,
}

func main() {
	if len(os.Args) > 1 {
		if run, ok := subcommands[os.Args[1]]; ok {
			if err := run(os.Args[2:], os.Stdout); err != nil {
				log.Fatal(err)
			}
			return
		}
	}

	cfgPath := flag.String("config", "/etc/agentmon/agent.toml", "path to agent.toml")
	flag.Parse()

	cfg, err := config.Load(*cfgPath)
	if err != nil {
		log.Fatalf("config: %v", err)
	}
	if cfg.HubToken == "" {
		log.Fatal("config: hub_token is required")
	}
	if cfg.DirectiveKey == "" {
		log.Fatal("config: directive_key is required")
	}

	discover := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.DiscoverDetailed(ctx, tmux.ExecRunner, opts)
	}

	createSession := func(ctx context.Context, socket, name, cwd, command string) error {
		return tmux.CreateSession(ctx, tmux.ExecRunner, socket, name, cwd, command)
	}
	renameSession := func(ctx context.Context, socket, from, to string) error {
		return tmux.RenameSession(ctx, tmux.ExecRunner, socket, from, to)
	}
	killSession := func(ctx context.Context, socket, name string) error {
		return tmux.KillSession(ctx, tmux.ExecRunner, socket, name)
	}
	teardownWorktree := func(ctx context.Context, workdir, branch string) error {
		return worktree.Teardown(ctx, worktree.ExecRunner, workdir, branch, cfg.AllowedDirs())
	}

	machine := state.New(nil)
	watcher := conversation.NewWatcher(machine)
	reportStore := report.NewStore(report.NewInstanceID(), report.DefaultCap)
	resolveSession := func(ctx context.Context, socket, pane string) (string, error) {
		return tmux.SessionNameForPane(ctx, tmux.ExecRunner, socket, pane)
	}
	paneInfo := func(ctx context.Context, socket, pane string) (int, string, string, time.Time, error) {
		return tmux.PaneInfo(ctx, tmux.ExecRunner, socket, pane)
	}
	captureUsage := usage.NewCapturer(paneInfo)

	sizers := api.NewSizers()

	defaultTarget, _ := cfg.ResolveTarget("")
	conversations := hostConversations(defaultTarget.SocketName)

	_, tmuxErr := exec.LookPath("tmux")
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", api.HealthHandler(cfg.ServerID, version, tmuxErr == nil, conversations.Found))
	mux.Handle("GET /sessions", api.RequireBearer(cfg.HubToken, api.SessionsHandler(cfg, discover, tmux.ExecRunner, machine, sizers, watcher, conversations)))
	mux.Handle("POST /sessions", api.RequireBearer(cfg.HubToken, api.CreateSessionHandler(cfg, createSession, conversations)))
	mux.Handle("POST /sessions/rename", api.RequireBearer(cfg.HubToken, api.RenameSessionHandler(cfg, renameSession)))
	mux.Handle("POST /sessions/kill", api.RequireBearer(cfg.HubToken, api.KillSessionHandler(cfg, killSession, captureUsage)))
	mux.Handle("POST /sessions/view", api.RequireBearer(cfg.HubToken, api.ViewHandler(cfg, tmux.ExecRunner, machine, watcher, conversations)))
	mux.Handle("POST /worktrees/teardown", api.RequireBearer(cfg.HubToken, api.WorktreeTeardownHandler(cfg, teardownWorktree)))
	mux.Handle("GET /state", api.RequireBearer(cfg.HubToken, api.StateHandler(cfg, machine, conversations.Found)))
	mux.Handle("GET /orchestrator/reports", api.RequireBearer(cfg.HubToken, report.DrainHandler(cfg, reportStore)))

	verifier := directive.NewVerifier(cfg.ServerID, []byte(cfg.DirectiveKey), nil)
	paneIO := &api.PaneIO{
		Cfg:      cfg,
		Verifier: verifier,
		Run:      tmux.ExecRunner,
		Capture:  tmux.CapturePane,
		NewClient: func(ctx context.Context, socket, session, pane string) (api.PaneConn, error) {
			return tmux.NewControlClient(ctx, socket, session, pane)
		},
		Tune:   tmux.TuneSession,
		Sizers: sizers,
	}
	mux.Handle("GET /panes/{paneId}/io", api.RequireBearer(cfg.HubToken, paneIO.Handler()))
	mux.Handle("GET /panes/{paneId}/conversation", api.RequireBearer(cfg.HubToken, api.ConversationHandler(cfg, verifier, discover)))

	if home, err := os.UserHomeDir(); err != nil {
		log.Printf("uploads disabled: %v", err)
	} else {
		store := uploads.Store{Dir: filepath.Join(home, ".agentmon", "uploads"), Now: time.Now}
		mux.Handle("POST /uploads", api.RequireBearer(cfg.HubToken, api.UploadHandler(store.Save)))
	}

	if cfg.HookToken != "" {
		if cfg.HookTokenFile != "" {
			if err := hooks.WriteTokenFile(cfg.HookTokenFile, cfg.HookToken); err != nil {
				log.Fatalf("hook token file: %v", err)
			}
		}
		mux.Handle("POST /hook", hooks.RequireLoopback(hooks.RequireHookAuth(cfg.HookToken, hooks.HookHandler(cfg, machine, nil))))
		log.Printf("hook intake enabled at POST /hook")
		mux.Handle("POST /orchestrator/report", hooks.RequireLoopback(hooks.RequireHookAuth(cfg.HookToken, report.IntakeHandler(cfg, reportStore, resolveSession, captureUsage, nil))))
		log.Printf("orchestrator report intake enabled at POST /orchestrator/report")
	}

	log.Printf("agentmon-agent %s listening on %s (server %s)", version, cfg.Listen, cfg.ServerID)
	srv := newAgentServer(cfg.Listen, mux)
	log.Fatal(srv.ListenAndServe())
}
