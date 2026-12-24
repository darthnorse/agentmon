package api

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"

	"agentmon/agent/internal/config"
	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/state"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

func testCfg() config.Config {
	return config.Config{
		ServerID: "server-a",
		Targets:  []config.Target{{Label: "default", SocketName: ""}},
	}
}

func TestSessionsHandlerReturnsTree(t *testing.T) {
	var gotOpts tmux.DiscoverOpts
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		gotOpts = opts
		return tmux.Discovery{Sessions: []shared.Session{{Name: "proj", Server: "server-a", Target: "default",
			Cwd: "/home/dev/proj", Command: "zsh",
			Windows: []shared.Window{{ID: "@1", Index: "0", Name: "main",
				Panes: []shared.Pane{{ID: "%0", Command: "zsh", Cwd: "/home/dev/proj"}}}}}}}, nil
	}
	h := SessionsHandler(testCfg(), disc, nil, nil, nil, Conversations{})
	req := httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil)
	rr := httptest.NewRecorder()
	h(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("code %d", rr.Code)
	}
	var body shared.SessionList
	if err := json.Unmarshal(rr.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode: %v (%s)", err, rr.Body.String())
	}
	if len(body.Sessions) != 1 || body.Sessions[0].Name != "proj" {
		t.Fatalf("sessions = %+v", body.Sessions)
	}
	if gotOpts.ServerID != "server-a" || gotOpts.TargetLabel != "default" {
		t.Fatalf("discover opts = %+v", gotOpts)
	}
}

func TestSessionsHandlerAddsOwnSizers(t *testing.T) {
	disc := func(context.Context, tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.Discovery{Sessions: []shared.Session{{Name: "proj", SizedBy: 1,
			Windows: []shared.Window{{Panes: []shared.Pane{{ID: "%1"}}}}}}}, nil
	}
	sizers := NewSizers()
	sizers.Add("default", "%1")
	rr := httptest.NewRecorder()
	SessionsHandler(testCfg(), disc, nil, sizers, nil, Conversations{})(rr, httptest.NewRequest(http.MethodGet, "/sessions", nil))
	var body shared.SessionList
	if err := json.Unmarshal(rr.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body.Sessions[0].SizedBy != 2 {
		t.Fatalf("sizedBy = %d, want 2", body.Sessions[0].SizedBy)
	}
}

func TestSessionsHandlerEmptyTargetUsesDefault(t *testing.T) {
	called := false
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		called = true
		if opts.TargetLabel != "default" {
			t.Fatalf("want default target, got %q", opts.TargetLabel)
		}
		return tmux.Discovery{Sessions: []shared.Session{}}, nil
	}
	h := SessionsHandler(testCfg(), disc, nil, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions", nil))
	if rr.Code != http.StatusOK || !called {
		t.Fatalf("code=%d called=%v", rr.Code, called)
	}
}

func TestSessionsHandlerUnknownTarget404(t *testing.T) {
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		t.Fatal("discover must not be called for unknown target")
		return tmux.Discovery{}, nil
	}
	h := SessionsHandler(testCfg(), disc, nil, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=ghost", nil))
	if rr.Code != http.StatusNotFound {
		t.Fatalf("code %d, want 404", rr.Code)
	}
}

func TestSessionsHandlerDiscoveryError500(t *testing.T) {
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.Discovery{}, errors.New("tmux boom")
	}
	h := SessionsHandler(testCfg(), disc, nil, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil))
	if rr.Code != http.StatusInternalServerError {
		t.Fatalf("code %d, want 500", rr.Code)
	}
}

func TestSessionsHandlerNilDiscoveryEncodesEmptyArray(t *testing.T) {
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.Discovery{}, nil // a Discoverer is not contractually required to return non-nil
	}
	h := SessionsHandler(testCfg(), disc, nil, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil))
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d, want 200", rr.Code)
	}
	body := rr.Body.String()
	if !strings.Contains(body, `"sessions":[]`) || strings.Contains(body, `"sessions":null`) {
		t.Fatalf("want sessions:[] not null, got %s", body)
	}
}

func TestSessionsHandlerStampsState(t *testing.T) {
	m := state.New(nil)
	m.Apply(state.Event{Target: "default", Pane: "%0", Name: "PermissionRequest"})
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.Discovery{Sessions: []shared.Session{{Name: "proj", Target: "default",
			Windows: []shared.Window{{Panes: []shared.Pane{{ID: "%0"}}}}}}}, nil
	}
	h := SessionsHandler(testCfg(), disc, m, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil))
	var body shared.SessionList
	if err := json.Unmarshal(rr.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body.Sessions[0].State != shared.StateBlocked {
		t.Fatalf("state = %q, want blocked", body.Sessions[0].State)
	}
}

func TestSessionsHandlerReconcilesStateAfterSuccessfulDiscovery(t *testing.T) {
	m := state.New(nil)
	m.Apply(state.Event{Target: "default", Pane: "%live", Name: "Stop"})
	m.Apply(state.Event{Target: "default", Pane: "%gone", Name: "PermissionRequest"})
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.Discovery{Sessions: []shared.Session{{Name: "proj", Target: "default",
			Windows: []shared.Window{{Panes: []shared.Pane{{ID: "%live"}}}}}}}, nil
	}
	h := SessionsHandler(testCfg(), disc, m, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil))
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d", rr.Code)
	}
	if _, ok := m.Pane("default", "%gone"); ok {
		t.Fatal("state for pane absent from successful discovery was not pruned")
	}
	if got, ok := m.Pane("default", "%live"); !ok || got != shared.StateDone {
		t.Fatalf("live pane state = %q ok=%v", got, ok)
	}
}

func TestSessionsHandlerReconcilePreservesHookRacingDiscovery(t *testing.T) {
	future := time.Now().Add(time.Hour)
	m := state.New(func() time.Time { return future })
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		m.Apply(state.Event{Target: "default", Pane: "%new", Name: "SessionStart"})
		return tmux.Discovery{Sessions: []shared.Session{}}, nil
	}
	h := SessionsHandler(testCfg(), disc, m, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil))
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d", rr.Code)
	}
	if got, ok := m.Pane("default", "%new"); !ok || got != shared.StateIdle {
		t.Fatalf("racing pane state = %q ok=%v, want idle/true", got, ok)
	}
}

func TestSessionsHandlerDoesNotReconcileOnDiscoveryError(t *testing.T) {
	m := state.New(nil)
	m.Apply(state.Event{Target: "default", Pane: "%0", Name: "PermissionRequest"})
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.Discovery{}, errors.New("tmux boom")
	}
	h := SessionsHandler(testCfg(), disc, m, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil))
	if rr.Code != http.StatusInternalServerError {
		t.Fatalf("code %d", rr.Code)
	}
	if got, ok := m.Pane("default", "%0"); !ok || got != shared.StateBlocked {
		t.Fatalf("failed discovery pruned state: %q ok=%v", got, ok)
	}
}

func TestSessionsHandlerDoesNotReconcilePartialDiscovery(t *testing.T) {
	m := state.New(nil)
	m.Apply(state.Event{Target: "default", Pane: "%skipped", Name: "PermissionRequest"})
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.Discovery{
			Sessions: []shared.Session{{Name: "visible", Target: "default"}},
			Partial:  true,
		}, nil
	}
	h := SessionsHandler(testCfg(), disc, m, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil))
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d", rr.Code)
	}
	if got, ok := m.Pane("default", "%skipped"); !ok || got != shared.StateBlocked {
		t.Fatalf("partial discovery pruned skipped pane: %q ok=%v", got, ok)
	}
	var body shared.SessionList
	if err := json.Unmarshal(rr.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if len(body.Sessions) != 1 || body.Sessions[0].Name != "visible" {
		t.Fatalf("partial discovery should still render usable sessions: %+v", body.Sessions)
	}
}

func TestSessionsHandlerWatchesConversations(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "agentmon-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	conversations, all := map[string]*conversation.Conversation{}, map[string]tmux.Mark{}
	for _, pane := range []string{"%1", "%2"} {
		c := conversation.New("claude", time.Now)
		socket := filepath.Join(dir, pane+".sock")
		conversations[pane], all[pane] = c, tmux.Mark{Agent: "claude", Socket: socket}
		go conversation.Serve(t.Context(), socket, c, nil)
	}
	only := func(pane string) map[string]tmux.Mark { return map[string]tmux.Mark{pane: all[pane]} }

	m := state.New(nil)
	var discovery tmux.Discovery
	var fails error
	h := SessionsHandler(testCfg(), func(context.Context, tmux.DiscoverOpts) (tmux.Discovery, error) {
		return discovery, fails
	}, m, nil, conversation.NewWatcher(m), Conversations{})
	list := func(d tmux.Discovery, err error) {
		discovery, fails = d, err
		for pane := range d.Conversations {
			discovery.Sessions = append(discovery.Sessions, shared.Session{Name: pane,
				Windows: []shared.Window{{Panes: []shared.Pane{{ID: pane}}}}})
		}
		h(httptest.NewRecorder(), httptest.NewRequest(http.MethodGet, "/sessions", nil))
	}
	until := func(pane, status string, want shared.State, d tmux.Discovery) {
		t.Helper()
		conversations[pane].SetStatus(status)
		for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(2 * time.Millisecond) {
			list(d, nil)
			if got, _ := m.Pane("default", pane); got == want {
				return
			}
			if time.Now().After(deadline) {
				t.Fatalf("timed out waiting for %s to be %s", pane, want)
			}
		}
	}

	until("%1", conversation.StatusWorking, shared.StateWorking, tmux.Discovery{Conversations: only("%1")})
	until("%2", conversation.StatusWaiting, shared.StateBlocked, tmux.Discovery{Conversations: only("%2"), Partial: true})
	list(tmux.Discovery{}, errors.New("tmux boom"))
	if got := m.Snapshot("default"); len(got) != 2 {
		t.Errorf("after a partial and a failed discovery: %+v", got)
	}
	list(tmux.Discovery{Conversations: only("%2")}, nil)
	if got := m.Snapshot("default"); len(got) != 1 || got[0].Pane != "%2" {
		t.Errorf("after a whole discovery without %%1: %+v", got)
	}
}

func TestSessionsHandlerNilMachineUnknown(t *testing.T) {
	disc := func(ctx context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		return tmux.Discovery{Sessions: []shared.Session{{Name: "p", Target: "default",
			Windows: []shared.Window{{Panes: []shared.Pane{{ID: "%0"}}}}}}}, nil
	}
	h := SessionsHandler(testCfg(), disc, nil, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil))
	var body shared.SessionList
	json.Unmarshal(rr.Body.Bytes(), &body)
	if body.Sessions[0].State != shared.StateUnknown {
		t.Fatalf("state = %q, want unknown", body.Sessions[0].State)
	}
}

// createTestCfg builds an agent config whose default target carries socket and
// whose session_dirs allow-list is rooted at dir (a t.TempDir()).
func createTestCfg(dir string) config.Config {
	return config.Config{
		ServerID:    "server-a",
		Targets:     []config.Target{{Label: "default", SocketName: "sock-1"}},
		SessionDirs: []string{dir},
	}
}

func TestCreateSessionHandlerValid(t *testing.T) {
	dir := t.TempDir()
	sub := filepath.Join(dir, "proj")
	if err := os.Mkdir(sub, 0o755); err != nil {
		t.Fatal(err)
	}
	wantCwd, err := filepath.EvalSymlinks(sub)
	if err != nil {
		t.Fatal(err)
	}

	var gotSocket, gotName, gotCwd string
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		gotSocket, gotName, gotCwd = socket, name, cwd
		return nil
	}
	h := CreateSessionHandler(createTestCfg(dir), create, Conversations{})

	body := `{"name":"proj","cwd":"` + sub + `"}`
	req := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(body))
	rr := httptest.NewRecorder()
	h(rr, req)

	if rr.Code != http.StatusOK {
		t.Fatalf("code %d: %s", rr.Code, rr.Body.String())
	}
	var resp shared.CreateSessionResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode: %v (%s)", err, rr.Body.String())
	}
	if resp.Name != "proj" {
		t.Fatalf("resp.Name = %q", resp.Name)
	}
	if gotSocket != "sock-1" || gotName != "proj" || gotCwd != wantCwd {
		t.Fatalf("creator got socket=%q name=%q cwd=%q (want sock-1/proj/%s)", gotSocket, gotName, gotCwd, wantCwd)
	}
}

func TestCreateSessionHandlerEmptyCwdDefaultsToFirstRoot(t *testing.T) {
	dir := t.TempDir()
	wantCwd, err := filepath.EvalSymlinks(dir)
	if err != nil {
		t.Fatal(err)
	}
	var gotCwd string
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		gotCwd = cwd
		return nil
	}
	h := CreateSessionHandler(createTestCfg(dir), create, Conversations{})
	req := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(`{"name":"proj"}`))
	rr := httptest.NewRecorder()
	h(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d: %s", rr.Code, rr.Body.String())
	}
	if gotCwd != wantCwd {
		t.Fatalf("cwd = %q, want default root %q", gotCwd, wantCwd)
	}
}

func TestCreateSessionHandlerBadName400(t *testing.T) {
	dir := t.TempDir()
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		t.Fatal("creator must not be called for an invalid name")
		return nil
	}
	h := CreateSessionHandler(createTestCfg(dir), create, Conversations{})
	for _, name := range []string{"", "-leading", "has space", "a/b", "a.b", "a:b"} {
		body := `{"name":"` + name + `"}`
		req := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(body))
		rr := httptest.NewRecorder()
		h(rr, req)
		if rr.Code != http.StatusBadRequest {
			t.Fatalf("name %q: code %d, want 400", name, rr.Code)
		}
	}
}

func TestCreateSessionHandlerForwardsCommand(t *testing.T) {
	dir := t.TempDir()
	var gotName, gotCwd, gotCommand string
	create := func(_ context.Context, _, name, cwd, command string) error {
		gotName, gotCwd, gotCommand = name, cwd, command
		return nil
	}
	body := `{"name":"epic-p-16","cwd":"` + dir + `","command":"claude \"/epic-pipeline 16\""}`
	r := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(body))
	w := httptest.NewRecorder()
	CreateSessionHandler(createTestCfg(dir), create, Conversations{})(w, r)
	if w.Code != http.StatusOK {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	if gotName != "epic-p-16" || gotCwd == "" || gotCommand != `claude "/epic-pipeline 16"` {
		t.Fatalf("creator got name=%q cwd=%q command=%q", gotName, gotCwd, gotCommand)
	}
}

func TestCreateSessionHandlerCommandWithNULIs400(t *testing.T) {
	dir := t.TempDir()
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		t.Fatal("creator must not be called for a NUL-bearing command")
		return nil
	}
	h := CreateSessionHandler(createTestCfg(dir), create, Conversations{})
	body := `{"name":"proj","command":"echo \u0000"}`
	req := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(body))
	rr := httptest.NewRecorder()
	h(rr, req)
	if rr.Code != http.StatusBadRequest {
		t.Fatalf("code %d, want 400", rr.Code)
	}
}

func TestCreateSessionHandlerCwdOutsideRoot400(t *testing.T) {
	dir := t.TempDir()
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		t.Fatal("creator must not be called for a cwd outside the allow-list")
		return nil
	}
	h := CreateSessionHandler(createTestCfg(dir), create, Conversations{})
	body := `{"name":"proj","cwd":"/etc"}`
	req := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(body))
	rr := httptest.NewRecorder()
	h(rr, req)
	if rr.Code != http.StatusBadRequest {
		t.Fatalf("code %d, want 400", rr.Code)
	}
}

func TestCreateSessionHandlerUnknownTarget404(t *testing.T) {
	dir := t.TempDir()
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		t.Fatal("creator must not be called for an unknown target")
		return nil
	}
	h := CreateSessionHandler(createTestCfg(dir), create, Conversations{})
	req := httptest.NewRequest(http.MethodPost, "/sessions?target=ghost", strings.NewReader(`{"name":"proj"}`))
	rr := httptest.NewRecorder()
	h(rr, req)
	if rr.Code != http.StatusNotFound {
		t.Fatalf("code %d, want 404", rr.Code)
	}
}

func TestCreateSessionHandlerDuplicate409(t *testing.T) {
	dir := t.TempDir()
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		return tmux.ErrSessionExists
	}
	h := CreateSessionHandler(createTestCfg(dir), create, Conversations{})
	req := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(`{"name":"proj"}`))
	rr := httptest.NewRecorder()
	h(rr, req)
	if rr.Code != http.StatusConflict {
		t.Fatalf("code %d, want 409", rr.Code)
	}
}

func TestCreateSessionHandlerCreateError500(t *testing.T) {
	dir := t.TempDir()
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		return errors.New("tmux boom")
	}
	h := CreateSessionHandler(createTestCfg(dir), create, Conversations{})
	req := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(`{"name":"proj"}`))
	rr := httptest.NewRecorder()
	h(rr, req)
	if rr.Code != http.StatusInternalServerError {
		t.Fatalf("code %d, want 500", rr.Code)
	}
}

func TestCreateSessionHandlerBadJSON400(t *testing.T) {
	dir := t.TempDir()
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		t.Fatal("creator must not be called for a malformed body")
		return nil
	}
	h := CreateSessionHandler(createTestCfg(dir), create, Conversations{})
	req := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(`{not json`))
	rr := httptest.NewRecorder()
	h(rr, req)
	if rr.Code != http.StatusBadRequest {
		t.Fatalf("code %d, want 400", rr.Code)
	}
}

func TestCreateSessionHandlerRequiresBearer(t *testing.T) {
	dir := t.TempDir()
	create := func(ctx context.Context, socket, name, cwd, command string) error {
		t.Fatal("creator must not be called without a valid bearer token")
		return nil
	}
	h := RequireBearer("secret-token", CreateSessionHandler(createTestCfg(dir), create, Conversations{}))

	// No Authorization header → 401.
	req := httptest.NewRequest(http.MethodPost, "/sessions?target=default", strings.NewReader(`{"name":"proj"}`))
	rr := httptest.NewRecorder()
	h.ServeHTTP(rr, req)
	if rr.Code != http.StatusUnauthorized {
		t.Fatalf("missing bearer: code %d, want 401", rr.Code)
	}
}

func renameReq(body string) (*http.Request, *httptest.ResponseRecorder) {
	return httptest.NewRequest(http.MethodPost, "/sessions/rename?target=default", strings.NewReader(body)),
		httptest.NewRecorder()
}

func TestRenameSessionHandlerValid(t *testing.T) {
	var gotSocket, gotFrom, gotTo string
	rename := func(ctx context.Context, socket, from, to string) error {
		gotSocket, gotFrom, gotTo = socket, from, to
		return nil
	}
	h := RenameSessionHandler(createTestCfg(t.TempDir()), rename)
	req, rr := renameReq(`{"from":"old","to":"new-name"}`)
	h(rr, req)
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d: %s", rr.Code, rr.Body.String())
	}
	var resp shared.CreateSessionResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil || resp.Name != "new-name" {
		t.Fatalf("resp = %+v err %v", resp, err)
	}
	if gotSocket != "sock-1" || gotFrom != "old" || gotTo != "new-name" {
		t.Fatalf("renamer got socket=%q from=%q to=%q", gotSocket, gotFrom, gotTo)
	}
}

func TestSessionsHandlerTimesOutOnHungTmux(t *testing.T) {
	old := agentTmuxTimeout
	agentTmuxTimeout = 30 * time.Millisecond
	defer func() { agentTmuxTimeout = old }()

	// A discoverer that blocks until the request context is cancelled — i.e. a hung tmux.
	slow := func(ctx context.Context, _ tmux.DiscoverOpts) (tmux.Discovery, error) {
		<-ctx.Done()
		return tmux.Discovery{}, ctx.Err()
	}
	h := SessionsHandler(testCfg(), slow, nil, nil, nil, Conversations{})
	rr := httptest.NewRecorder()
	start := time.Now()
	h(rr, httptest.NewRequest(http.MethodGet, "/sessions?target=default", nil))
	if elapsed := time.Since(start); elapsed > 2*time.Second {
		t.Fatalf("handler did not bound the hung discoverer: took %v", elapsed)
	}
	if rr.Code != http.StatusInternalServerError {
		t.Fatalf("want 500 on discovery timeout, got %d", rr.Code)
	}
}

func TestCreateSessionHandlerTimesOutOnHungTmux(t *testing.T) {
	old := agentTmuxTimeout
	agentTmuxTimeout = 30 * time.Millisecond
	defer func() { agentTmuxTimeout = old }()

	slow := func(ctx context.Context, _, _, _, _ string) error {
		<-ctx.Done()
		return ctx.Err()
	}
	h := CreateSessionHandler(testCfg(), slow, Conversations{})
	rr := httptest.NewRecorder()
	body := strings.NewReader(`{"name":"ok"}`)
	start := time.Now()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions?target=default", body))
	if elapsed := time.Since(start); elapsed > 2*time.Second {
		t.Fatalf("create did not bound the hung creator: took %v", elapsed)
	}
	if rr.Code != http.StatusInternalServerError {
		t.Fatalf("want 500 on create timeout, got %d", rr.Code)
	}
}

func TestRenameSessionHandlerTimesOutOnHungTmux(t *testing.T) {
	old := agentTmuxTimeout
	agentTmuxTimeout = 30 * time.Millisecond
	defer func() { agentTmuxTimeout = old }()

	slow := func(ctx context.Context, _, _, _ string) error {
		<-ctx.Done()
		return ctx.Err()
	}
	h := RenameSessionHandler(testCfg(), slow)
	rr := httptest.NewRecorder()
	body := strings.NewReader(`{"from":"a","to":"b"}`)
	start := time.Now()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/rename?target=default", body))
	if elapsed := time.Since(start); elapsed > 2*time.Second {
		t.Fatalf("rename did not bound the hung renamer: took %v", elapsed)
	}
	if rr.Code != http.StatusInternalServerError {
		t.Fatalf("want 500 on rename timeout, got %d", rr.Code)
	}
}

func TestKillSessionHandlerSuccess(t *testing.T) {
	var gotSocket, gotName string
	kill := func(_ context.Context, socket, name string) error { gotSocket = socket; gotName = name; return nil }
	h := KillSessionHandler(testCfg(), kill, nil)
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/kill?target=default", strings.NewReader(`{"name":"proj"}`)))
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d body %s", rr.Code, rr.Body.String())
	}
	// testCfg's default target has socket_name "" — the agent's own configured socket,
	// never taken from client input.
	if gotSocket != "" || gotName != "proj" {
		t.Fatalf("kill got socket=%q name=%q", gotSocket, gotName)
	}
}

func TestKillSessionHandlerEmptyNameIs400(t *testing.T) {
	kill := func(context.Context, string, string) error { t.Fatal("must not exec"); return nil }
	h := KillSessionHandler(testCfg(), kill, nil)
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/kill?target=default", strings.NewReader(`{"name":""}`)))
	if rr.Code != http.StatusBadRequest {
		t.Fatalf("want 400, got %d", rr.Code)
	}
}

func TestKillSessionHandlerNotFoundIs404(t *testing.T) {
	kill := func(context.Context, string, string) error { return tmux.ErrNoSession }
	h := KillSessionHandler(testCfg(), kill, nil)
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/kill?target=default", strings.NewReader(`{"name":"gone"}`)))
	if rr.Code != http.StatusNotFound {
		t.Fatalf("want 404, got %d", rr.Code)
	}
}

func TestKillSessionHandlerUnknownTargetIs404(t *testing.T) {
	kill := func(context.Context, string, string) error { t.Fatal("must not exec"); return nil }
	h := KillSessionHandler(testCfg(), kill, nil)
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/kill?target=ghost", strings.NewReader(`{"name":"proj"}`)))
	if rr.Code != http.StatusNotFound {
		t.Fatalf("want 404 for unknown target, got %d", rr.Code)
	}
}

// TestKillSessionHandlerCapturesUsageBeforeKill covers Task 10's reap
// snapshot: the handler must call capture with the SESSION NAME as the pane
// arg (tmux resolves a session-name target to its active pane) BEFORE
// killing, and ride the captured usage back in the success response.
func TestKillSessionHandlerCapturesUsageBeforeKill(t *testing.T) {
	var order []string
	var gotSocket, gotPane string
	capture := func(_ context.Context, socket, pane string) []shared.Usage {
		order = append(order, "capture")
		gotSocket, gotPane = socket, pane
		return []shared.Usage{{Provider: "codex", Model: "m", Output: 7}}
	}
	kill := func(context.Context, string, string) error {
		order = append(order, "kill")
		return nil
	}
	h := KillSessionHandler(testCfg(), kill, capture)
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/kill?target=default", strings.NewReader(`{"name":"proj"}`)))
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d body %s", rr.Code, rr.Body.String())
	}
	if gotSocket != "" || gotPane != "proj" {
		t.Fatalf("capture got socket=%q pane=%q, want pane=session name %q", gotSocket, gotPane, "proj")
	}
	if len(order) != 2 || order[0] != "capture" || order[1] != "kill" {
		t.Fatalf("capture must run before kill: order = %v", order)
	}
	var resp shared.KillSessionResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode response: %v (body=%s)", err, rr.Body.String())
	}
	if len(resp.Usage) != 1 || resp.Usage[0].Provider != "codex" || resp.Usage[0].Output != 7 {
		t.Fatalf("response usage = %+v", resp.Usage)
	}
}

// TestKillSessionHandlerNilCapturerOmitsUsage: a nil capturer (the DI seam's
// documented zero value) must not be called and must leave usage empty —
// unchanged kill behavior for a caller that wires no capturer.
func TestKillSessionHandlerNilCapturerOmitsUsage(t *testing.T) {
	kill := func(context.Context, string, string) error { return nil }
	h := KillSessionHandler(testCfg(), kill, nil)
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/kill?target=default", strings.NewReader(`{"name":"proj"}`)))
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d body %s", rr.Code, rr.Body.String())
	}
	var resp shared.KillSessionResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode response: %v (body=%s)", err, rr.Body.String())
	}
	if len(resp.Usage) != 0 {
		t.Fatalf("nil capturer must yield no usage: %+v", resp.Usage)
	}
}

// TestKillSessionHandlerCapturePanicDoesNotBlockKill: a capture bug must
// never turn a successful kill into a failed one (mirrors the report
// intake's best-effort recover).
func TestKillSessionHandlerCapturePanicDoesNotBlockKill(t *testing.T) {
	var killed bool
	capture := func(context.Context, string, string) []shared.Usage { panic("capture boom") }
	kill := func(context.Context, string, string) error { killed = true; return nil }
	h := KillSessionHandler(testCfg(), kill, capture)
	rr := httptest.NewRecorder()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/kill?target=default", strings.NewReader(`{"name":"proj"}`)))
	if rr.Code != http.StatusOK || !killed {
		t.Fatalf("capture panic must not block the kill: code=%d killed=%v", rr.Code, killed)
	}
}

// TestKillSessionHandlerCaptureDoesNotStarveKillBudget covers Fix 4 (bound
// budget) and Fix 1 (async capture + detached kill ctx): capture and kill run
// under DELIBERATELY SEPARATE contexts, so a slow, SYNCHRONOUS capture (even
// one that ignores cancellation, like the pre-fix /proc + filesystem walks —
// a hung syscall inside it can't be interrupted just because its ctx
// expired) can never eat into the kill's own timeout budget, and the
// REQUIRED kill still runs even if the inbound request itself was cancelled
// while capture was still blocking (e.g. the hub client disconnecting or
// timing out mid-capture). Simulated by shrinking both captureTimeout and
// agentTmuxTimeout far below the capturer's (uncancellable) sleep, and
// cancelling the request's own context partway through that sleep — well
// before the kill is ever invoked: under the pre-fix single-shared-context
// handler, the kill would run against an already-expired/cancelled ctx and
// fail (or never run at all); under the fix, capture runs in its own
// goroutine so the handler stops waiting at captureTimeout regardless, and
// the kill runs under a FRESH, DETACHED budget immune to both the slow
// capture and the request's cancellation.
func TestKillSessionHandlerCaptureDoesNotStarveKillBudget(t *testing.T) {
	oldCap, oldTmux := captureTimeout, agentTmuxTimeout
	captureTimeout = 30 * time.Millisecond
	agentTmuxTimeout = 30 * time.Millisecond
	defer func() { captureTimeout, agentTmuxTimeout = oldCap, oldTmux }()

	var killed bool
	var killCtxErr error
	// Mimics a capturer that ignores cancellation entirely (the pre-fix /proc
	// + filesystem walks, or any hung syscall): it blocks well past both
	// shrunk budgets regardless of ctx.
	capture := func(context.Context, string, string) []shared.Usage {
		time.Sleep(150 * time.Millisecond)
		return nil
	}
	kill := func(ctx context.Context, _, _ string) error {
		killed = true
		killCtxErr = ctx.Err()
		// Mirrors tmux.KillSession's real exec.CommandContext behavior: an
		// already-expired/cancelled ctx fails immediately before ever
		// shelling out.
		return ctx.Err()
	}
	h := KillSessionHandler(testCfg(), kill, capture)
	rr := httptest.NewRecorder()

	reqCtx, reqCancel := context.WithCancel(context.Background())
	req := httptest.NewRequest(http.MethodPost, "/sessions/kill?target=default", strings.NewReader(`{"name":"proj"}`)).WithContext(reqCtx)
	// Cancel the INBOUND request's context early — well before capture's
	// captureTimeout budget expires and long before kill is ever invoked —
	// simulating the hub client disconnecting/timing out while the
	// (uncancellable) capture is still running.
	go func() {
		time.Sleep(5 * time.Millisecond)
		reqCancel()
	}()

	h(rr, req)
	if !killed {
		t.Fatal("a slow capture must not prevent the REQUIRED kill from running")
	}
	if killCtxErr != nil {
		t.Fatalf("kill's ctx must be DETACHED from r.Context() — got ctx.Err() = %v after the request was cancelled mid-capture", killCtxErr)
	}
	if rr.Code != http.StatusOK {
		t.Fatalf("kill must get a FRESH, detached budget after capture returns — code %d body %s", rr.Code, rr.Body.String())
	}
	var resp shared.KillSessionResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if len(resp.Usage) != 0 {
		t.Fatalf("a capture that timed out should yield no usage, got %+v", resp.Usage)
	}
	if resp.CapturedAt != "" {
		t.Fatalf("no usage captured — CapturedAt must be omitted, got %q", resp.CapturedAt)
	}
}

// TestKillSessionHandlerCapturedAtReflectsCaptureNotKillCompletion covers Fix
// 5: CapturedAt must be stamped the MOMENT a non-empty capture returns, not
// after the (possibly slow) kill completes — otherwise a slow tmux kill
// shifts the reap boundary the hub records by up to the kill's own timeout.
// The kill here sleeps 2s well past capture's (instant) return.
//
// The bound below is deterministic, not a timing-luck race: time.RFC3339
// FLOORS to the second (no fractional part), so parsing CapturedAt back
// always yields a value <= the real instant it was stamped — never later.
// Stamped at capture time (the fix), the real stamp instant is `before` +
// a few ms, so got <= before + (a few ms) always. Stamped after the 2s kill
// (the pre-fix bug), the real stamp instant is `before` + 2s + a few ms, so
// flooring can subtract at most just under 1s, leaving got > before + 1s
// always. A 500ms cutoff sits strictly between both guaranteed bounds, so
// this can't pass by accident against the pre-fix ordering.
func TestKillSessionHandlerCapturedAtReflectsCaptureNotKillCompletion(t *testing.T) {
	kill := func(context.Context, string, string) error {
		time.Sleep(2 * time.Second)
		return nil
	}
	capture := func(context.Context, string, string) []shared.Usage {
		return []shared.Usage{{Provider: "codex", Model: "m", Output: 7}}
	}
	h := KillSessionHandler(testCfg(), kill, capture)
	rr := httptest.NewRecorder()
	before := time.Now().UTC()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/kill?target=default", strings.NewReader(`{"name":"proj"}`)))
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d body %s", rr.Code, rr.Body.String())
	}
	var resp shared.KillSessionResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	got, err := time.Parse(time.RFC3339, resp.CapturedAt)
	if err != nil {
		t.Fatalf("CapturedAt = %q not RFC3339: %v", resp.CapturedAt, err)
	}
	if d := got.Sub(before); d > 500*time.Millisecond {
		t.Fatalf("CapturedAt %v is %v after request start — looks stamped AFTER the 2s kill, not at capture time", got, d)
	}
}

// TestKillSessionHandlerStampsCapturedAtOnlyWhenUsageCaptured covers Fix 6's
// agent-clock stamp: CapturedAt rides the response ONLY when capture actually
// yielded usage (a real capture happened), and is the agent's own clock —
// not left to the hub to infer.
func TestKillSessionHandlerStampsCapturedAtOnlyWhenUsageCaptured(t *testing.T) {
	kill := func(context.Context, string, string) error { return nil }
	capture := func(context.Context, string, string) []shared.Usage {
		return []shared.Usage{{Provider: "codex", Model: "m", Output: 7}}
	}
	h := KillSessionHandler(testCfg(), kill, capture)
	rr := httptest.NewRecorder()
	before := time.Now().UTC()
	h(rr, httptest.NewRequest(http.MethodPost, "/sessions/kill?target=default", strings.NewReader(`{"name":"proj"}`)))
	after := time.Now().UTC()
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d body %s", rr.Code, rr.Body.String())
	}
	var resp shared.KillSessionResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	got, err := time.Parse(time.RFC3339, resp.CapturedAt)
	if err != nil {
		t.Fatalf("CapturedAt = %q not RFC3339: %v", resp.CapturedAt, err)
	}
	if got.Before(before.Truncate(time.Second).Add(-time.Second)) || got.After(after.Add(time.Second)) {
		t.Fatalf("CapturedAt %v not within [%v, %v]", got, before, after)
	}
}

func TestRenameSessionHandlerRejects(t *testing.T) {
	noCall := func(context.Context, string, string, string) error {
		t.Helper()
		t.Fatal("must not call renamer")
		return nil
	}
	cfg := createTestCfg(t.TempDir())
	cases := []struct {
		name, body, target string
		rename             SessionRenamer
		want               int
	}{
		{"bad to", `{"from":"old","to":"-bad name"}`, "default", noCall, http.StatusBadRequest},
		{"empty from", `{"from":"","to":"new"}`, "default", noCall, http.StatusBadRequest},
		{"unknown target", `{"from":"old","to":"new"}`, "ghost", noCall, http.StatusNotFound},
		{"duplicate", `{"from":"old","to":"taken"}`, "default", func(context.Context, string, string, string) error { return tmux.ErrSessionExists }, http.StatusConflict},
		{"no such session", `{"from":"ghost","to":"new"}`, "default", func(context.Context, string, string, string) error { return tmux.ErrNoSession }, http.StatusNotFound},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			h := RenameSessionHandler(cfg, c.rename)
			req := httptest.NewRequest(http.MethodPost, "/sessions/rename?target="+c.target, strings.NewReader(c.body))
			rr := httptest.NewRecorder()
			h(rr, req)
			if rr.Code != c.want {
				t.Fatalf("code %d, want %d (%s)", rr.Code, c.want, rr.Body.String())
			}
		})
	}
}

func TestCreateConversation(t *testing.T) {
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	folder := filepath.Join(dir, "it's here")
	if err := os.Mkdir(folder, 0o755); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, "link")
	if err := os.Symlink(folder, link); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		name, body, refused string
		found               []string
		wantMode            string
		fails               error
		wantCode            int
	}{
		{name: "claude", body: `"agent":"claude"`, found: []string{"claude"}},
		{name: "codex", body: `"agent":"codex"`, found: []string{"claude", "codex"}},
		{name: "claude without checks", body: `"agent":"claude","skipChecks":true`, found: []string{"claude"}, wantMode: "bypassPermissions"},
		{name: "codex without checks", body: `"agent":"codex","skipChecks":true`, found: []string{"codex"}, wantMode: "never/danger-full-access"},
		{name: "with a command", body: `"agent":"claude","command":"ls"`, found: []string{"claude"}, refused: "choose an agent or a command"},
		{name: "skipChecks alone", body: `"skipChecks":true`, refused: "skipChecks needs an agent"},
		{name: "skipChecks with a command", body: `"command":"ls","skipChecks":true`, refused: "skipChecks needs an agent"},
		{name: "unknown agent", body: `"agent":"other"`, found: []string{"claude"}, refused: "unknown agent"},
		{name: "not on this host", body: `"agent":"codex"`, found: []string{"claude"}, refused: "codex was not found on this host"},
		{name: "name in use", body: `"agent":"claude"`, found: []string{"claude"}, fails: tmux.ErrSessionExists, wantCode: http.StatusConflict,
			refused: "a session with that name already exists"},
	} {
		t.Run(c.name, func(t *testing.T) {
			var created []string
			var mark tmux.Mark
			h := CreateSessionHandler(createTestCfg(dir), func(context.Context, string, string, string, string) error {
				t.Error("created an ordinary session")
				return nil
			}, Conversations{
				Program: "/opt/agent mon/agent",
				Sockets: "/home/dev/.agentmon/conversations",
				Found:   func() []string { return c.found },
				Create: func(_ context.Context, socket, name, cwd, command string, m tmux.Mark) error {
					created, mark = []string{socket, name, cwd, command}, m
					return c.fails
				},
			})
			rr := httptest.NewRecorder()
			body := `{"name":"talk","cwd":"` + link + `",` + c.body + `}`
			h(rr, httptest.NewRequest(http.MethodPost, "/sessions", strings.NewReader(body)))
			if c.refused != "" {
				code := cmp.Or(c.wantCode, http.StatusBadRequest)
				if rr.Code != code || strings.TrimSpace(rr.Body.String()) != `{"error":"`+c.refused+`"}` {
					t.Errorf("answered %d %s, want %d %s", rr.Code, rr.Body, code, c.refused)
				}
				if c.fails == nil && created != nil {
					t.Errorf("created %q", created)
				}
				return
			}
			if rr.Code != http.StatusOK {
				t.Fatalf("answered %d %s", rr.Code, rr.Body)
			}
			agent := strings.Fields(c.name)[0]
			if ok, _ := regexp.MatchString(`^/home/dev/\.agentmon/conversations/[0-9a-f]{8}\.sock$`, mark.Socket); !ok || mark.Agent != agent {
				t.Errorf("mark = %+v", mark)
			}
			command := conversation.PaneCommand("/opt/agent mon/agent", mark, conversation.Start{Folder: folder, Mode: c.wantMode}, nil)
			if want := []string{"sock-1", "talk", folder, command}; !slices.Equal(created, want) {
				t.Errorf("created %q, want %q", created, want)
			}
		})
	}
}
