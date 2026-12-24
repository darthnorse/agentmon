package registry

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"time"

	"agentmon/hubd/internal/db"
	"agentmon/shared"
)

type Client struct{ HTTP *http.Client }

var ErrStateUnsupported = errors.New("agent does not support /state")

// ErrInvalidSession maps an agent 400 (bad name, custom command, or cwd outside
// the allow-list). ErrSessionExists maps an agent 409 (duplicate name).
var (
	ErrInvalidSession = errors.New("invalid session request")
	ErrSessionExists  = errors.New("session already exists")
	// ErrNoSession maps an agent 404 from rename (the source session is gone).
	ErrNoSession = errors.New("no such session")
)

// Refusal is an agent's answer that gave a reason. Its text stays that of Err,
// as the notes of epics show it.
type Refusal struct {
	Err    error
	Status int
	Reason string
}

func (r *Refusal) Error() string { return r.Err.Error() }
func (r *Refusal) Unwrap() error { return r.Err }

// maxReason leaves room for a long path in the reason.
const maxReason = 8 << 10

// refused is err, as a Refusal if the agent gave a reason.
func refused(resp *http.Response, err error) error {
	var answer struct {
		Error string `json:"error"`
	}
	if json.NewDecoder(io.LimitReader(resp.Body, maxReason)).Decode(&answer) != nil || answer.Error == "" {
		return err
	}
	return &Refusal{Err: err, Status: resp.StatusCode, Reason: answer.Error}
}

func NewClient(timeout time.Duration) *Client {
	return &Client{HTTP: &http.Client{Timeout: timeout}}
}

func (c *Client) Sessions(ctx context.Context, srv db.Server, target string) ([]shared.Session, error) {
	u := srv.URL + "/sessions"
	if target != "" {
		u += "?target=" + url.QueryEscape(target)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+srv.Bearer)
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return nil, fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("agent %s returned %d", srv.ID, resp.StatusCode)
	}
	var list shared.SessionList
	if err := json.NewDecoder(resp.Body).Decode(&list); err != nil {
		return nil, fmt.Errorf("decode agent %s sessions: %w", srv.ID, err)
	}
	out := make([]shared.Session, 0, len(list.Sessions))
	for _, s := range list.Sessions {
		s.Server = srv.ID // stamp the registry id; never trust the agent's self-report
		out = append(out, s)
	}
	return out, nil
}

// DrainReports pulls buffered orchestrator reports from an agent using the
// ack-on-next-drain protocol (design doc §4): instance+ack acknowledge — and
// delete agent-side — the batch received on the PREVIOUS call; the response
// carries everything still buffered for the target. 404 means the agent
// predates the reporter endpoint (sub-project 2): treated as an empty batch,
// so mixed-fleet rollout is safe.
func (c *Client) DrainReports(ctx context.Context, srv db.Server, target, instance string, ack uint64) (shared.OrchestratorReportBatch, error) {
	u := srv.URL + "/orchestrator/reports?ack=" + strconv.FormatUint(ack, 10)
	if instance != "" {
		u += "&instance=" + url.QueryEscape(instance)
	}
	if target != "" {
		u += "&target=" + url.QueryEscape(target)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return shared.OrchestratorReportBatch{}, err
	}
	req.Header.Set("Authorization", "Bearer "+srv.Bearer)
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return shared.OrchestratorReportBatch{}, fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		// An agent that predates the endpoint 404s generically — tolerated as
		// an empty batch (mixed-fleet rollout). A NEW agent also 404s a target
		// label it doesn't know; that misconfig must surface, not drain as
		// permanent silence.
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		if bytes.Contains(b, []byte("unknown target")) {
			return shared.OrchestratorReportBatch{}, fmt.Errorf("agent %s reports: unknown target %q — check the project's target label", srv.ID, target)
		}
		return shared.OrchestratorReportBatch{}, nil
	}
	if resp.StatusCode != http.StatusOK {
		return shared.OrchestratorReportBatch{}, fmt.Errorf("agent %s reports returned %d", srv.ID, resp.StatusCode)
	}
	var out shared.OrchestratorReportBatch
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return shared.OrchestratorReportBatch{}, fmt.Errorf("agent %s reports decode: %w", srv.ID, err)
	}
	return out, nil
}

func (c *Client) CreateSession(ctx context.Context, srv db.Server, target string, req shared.CreateSessionRequest) (shared.CreateSessionResponse, error) {
	u := srv.URL + "/sessions"
	if target != "" {
		u += "?target=" + url.QueryEscape(target) // same idiom as Sessions/State
	}
	body, err := json.Marshal(req)
	if err != nil {
		return shared.CreateSessionResponse{}, err
	}
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, u, bytes.NewReader(body))
	if err != nil {
		return shared.CreateSessionResponse{}, err
	}
	httpReq.Header.Set("Authorization", "Bearer "+srv.Bearer)
	httpReq.Header.Set("Content-Type", "application/json")
	resp, err := c.HTTP.Do(httpReq)
	if err != nil {
		return shared.CreateSessionResponse{}, fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusOK, http.StatusCreated:
		var out shared.CreateSessionResponse
		if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
			return shared.CreateSessionResponse{}, fmt.Errorf("decode agent %s create-session: %w", srv.ID, err)
		}
		return out, nil
	case http.StatusBadRequest:
		return shared.CreateSessionResponse{}, refused(resp, ErrInvalidSession)
	case http.StatusConflict:
		return shared.CreateSessionResponse{}, ErrSessionExists
	default:
		return shared.CreateSessionResponse{}, fmt.Errorf("agent %s create-session returned %d", srv.ID, resp.StatusCode)
	}
}

// RenameSession renames session `from` to `to` on the agent's target. Maps the
// agent's 400→ErrInvalidSession, 409→ErrSessionExists, 404→ErrNoSession.
func (c *Client) RenameSession(ctx context.Context, srv db.Server, target, from, to string) error {
	u := srv.URL + "/sessions/rename"
	if target != "" {
		u += "?target=" + url.QueryEscape(target)
	}
	body, err := json.Marshal(shared.RenameSessionRequest{From: from, To: to})
	if err != nil {
		return err
	}
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, u, bytes.NewReader(body))
	if err != nil {
		return err
	}
	httpReq.Header.Set("Authorization", "Bearer "+srv.Bearer)
	httpReq.Header.Set("Content-Type", "application/json")
	resp, err := c.HTTP.Do(httpReq)
	if err != nil {
		return fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusOK, http.StatusCreated:
		return nil
	case http.StatusBadRequest:
		return ErrInvalidSession
	case http.StatusConflict:
		return ErrSessionExists
	case http.StatusNotFound:
		return ErrNoSession
	default:
		return fmt.Errorf("agent %s rename-session returned %d", srv.ID, resp.StatusCode)
	}
}

// ErrViewUnsupported is an agent that is too old for conversations.
var ErrViewUnsupported = errors.New("agent does not support switching views")

// viewTimeout is longer than an agent takes, as a conversation may need 15 s to
// close its program.
const viewTimeout = 25 * time.Second

// SwitchView goes on with a session's conversation in another view. The error is
// a Refusal if the agent said why not.
func (c *Client) SwitchView(ctx context.Context, srv db.Server, target string, req shared.ViewRequest) error {
	u := srv.URL + "/sessions/view"
	if target != "" {
		u += "?target=" + url.QueryEscape(target)
	}
	body, err := json.Marshal(req)
	if err != nil {
		return err
	}
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, u, bytes.NewReader(body))
	if err != nil {
		return err
	}
	httpReq.Header.Set("Authorization", "Bearer "+srv.Bearer)
	httpReq.Header.Set("Content-Type", "application/json")
	resp, err := (&http.Client{Transport: c.HTTP.Transport, Timeout: viewTimeout}).Do(httpReq)
	if err != nil {
		return fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	failed := fmt.Errorf("agent %s switch-view returned %d", srv.ID, resp.StatusCode)
	switch resp.StatusCode {
	case http.StatusOK:
		return nil
	case http.StatusNotFound:
		return refused(resp, ErrViewUnsupported)
	case http.StatusUnauthorized:
		return failed // about the hub's key: the user would read it as their own login
	default:
		return refused(resp, failed)
	}
}

// KillSession terminates session `name` on the agent's target. Maps the agent's
// 400→ErrInvalidSession, 404→ErrNoSession. On success it decodes the agent's
// capture-then-kill snapshot (task 10: reap snapshot) — the session's terminal
// usage, captured just before the kill — and returns it along with the
// AGENT's own clock timestamp (CapturedAt, empty when the agent predates it
// or no usage was captured) for the caller to use as the reap boundary
// instead of its own (possibly skewed) clock; a legacy 204 (no body, mixed
// fleet) or a decode failure yields nil usage and an empty CapturedAt without
// failing the kill, since the kill itself already succeeded.
func (c *Client) KillSession(ctx context.Context, srv db.Server, target, name string) ([]shared.Usage, string, error) {
	u := srv.URL + "/sessions/kill"
	if target != "" {
		u += "?target=" + url.QueryEscape(target)
	}
	body, err := json.Marshal(shared.KillSessionRequest{Name: name})
	if err != nil {
		return nil, "", err
	}
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, u, bytes.NewReader(body))
	if err != nil {
		return nil, "", err
	}
	httpReq.Header.Set("Authorization", "Bearer "+srv.Bearer)
	httpReq.Header.Set("Content-Type", "application/json")
	resp, err := c.HTTP.Do(httpReq)
	if err != nil {
		return nil, "", fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusOK:
		var out shared.KillSessionResponse
		if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
			// The kill already succeeded (status 200) — a malformed/absent body
			// only costs the usage snapshot, not the kill itself.
			return nil, "", nil
		}
		return out.Usage, out.CapturedAt, nil
	case http.StatusNoContent:
		return nil, "", nil
	case http.StatusBadRequest:
		return nil, "", ErrInvalidSession
	case http.StatusNotFound:
		return nil, "", ErrNoSession
	default:
		return nil, "", fmt.Errorf("agent %s kill-session returned %d", srv.ID, resp.StatusCode)
	}
}

// TeardownWorktree removes the epic's worktree+branch on the agent. A 404 means
// the agent predates the endpoint (mixed fleet) — swallowed as success so the
// merge flow is never blocked; full teardown lands once agents update.
func (c *Client) TeardownWorktree(ctx context.Context, srv db.Server, target, workdir, branch string) error {
	u := srv.URL + "/worktrees/teardown"
	if target != "" {
		u += "?target=" + url.QueryEscape(target)
	}
	body, err := json.Marshal(shared.WorktreeTeardownRequest{Workdir: workdir, Branch: branch})
	if err != nil {
		return err
	}
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, u, bytes.NewReader(body))
	if err != nil {
		return err
	}
	httpReq.Header.Set("Authorization", "Bearer "+srv.Bearer)
	httpReq.Header.Set("Content-Type", "application/json")
	resp, err := c.HTTP.Do(httpReq)
	if err != nil {
		return fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusOK, http.StatusNoContent, http.StatusNotFound:
		return nil
	default:
		return fmt.Errorf("agent %s worktree-teardown returned %d", srv.ID, resp.StatusCode)
	}
}

func (c *Client) State(ctx context.Context, srv db.Server, target string) (shared.AgentState, error) {
	u := srv.URL + "/state"
	if target != "" {
		u += "?target=" + url.QueryEscape(target)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return shared.AgentState{}, err
	}
	req.Header.Set("Authorization", "Bearer "+srv.Bearer)
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return shared.AgentState{}, fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		return shared.AgentState{}, ErrStateUnsupported
	}
	if resp.StatusCode != http.StatusOK {
		return shared.AgentState{}, fmt.Errorf("agent %s state returned %d", srv.ID, resp.StatusCode)
	}
	var st shared.AgentState
	if err := json.NewDecoder(resp.Body).Decode(&st); err != nil {
		return shared.AgentState{}, fmt.Errorf("decode agent %s state: %w", srv.ID, err)
	}
	return st, nil
}

func (c *Client) Health(ctx context.Context, srv db.Server) (shared.AgentHealth, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, srv.URL+"/healthz", nil)
	if err != nil {
		return shared.AgentHealth{}, err
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return shared.AgentHealth{}, fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return shared.AgentHealth{}, fmt.Errorf("agent %s health returned %d", srv.ID, resp.StatusCode)
	}
	var health shared.AgentHealth
	if err := json.NewDecoder(resp.Body).Decode(&health); err != nil {
		return shared.AgentHealth{}, fmt.Errorf("decode agent %s health: %w", srv.ID, err)
	}
	return health, nil
}
