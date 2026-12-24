package api

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"agentmon/hubd/internal/audit"
	"agentmon/hubd/internal/authz"
	"agentmon/hubd/internal/db"
	"agentmon/hubd/internal/registry"
	"agentmon/hubd/internal/state"
	"agentmon/shared"
)

// captureSink records audit entries so the create-session tests can assert a
// session.create row was written with the right resource + meta.
type captureSink struct {
	mu      sync.Mutex
	entries []db.AuditEntry
}

func (s *captureSink) Append(_ context.Context, e db.AuditEntry) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.entries = append(s.entries, e)
	return nil
}

func (s *captureSink) find(action string) (db.AuditEntry, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, e := range s.entries {
		if e.Action == action {
			return e, true
		}
	}
	return db.AuditEntry{}, false
}

// createFakeAgent is a fake agent that answers POST /sessions (create) with
// postStatus (200 → {"name":"newproj"}) and GET /sessions (re-list) with
// listBody. It 401s on a wrong bearer so the hub→agent auth is exercised.
func createFakeAgent(t *testing.T, token string, postStatus int, listBody string) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+token {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		switch r.Method {
		case http.MethodPost:
			w.WriteHeader(postStatus)
			if postStatus == http.StatusOK || postStatus == http.StatusCreated {
				_, _ = w.Write([]byte(`{"name":"newproj"}`))
			}
		case http.MethodGet:
			_, _ = w.Write([]byte(listBody))
		default:
			w.WriteHeader(http.StatusMethodNotAllowed)
		}
	}))
}

const createListBody = `{"sessions":[{"name":"newproj","server":"x","target":"default","cwd":"/p","command":"","state":"unknown","windows":[{"id":"@1","index":"0","name":"main","panes":[{"id":"%9","command":"bash","cwd":"/p"}]}]}]}`

func createReq(t *testing.T, id, target, body string) (*http.Request, *httptest.ResponseRecorder) {
	t.Helper()
	url := "/api/v1/servers/" + id + "/sessions"
	if target != "" {
		url += "?target=" + target
	}
	r := withPrincipal(httptest.NewRequest("POST", url, strings.NewReader(body)), authz.Principal{ID: "u1"})
	r.SetPathValue("id", id)
	return r, httptest.NewRecorder()
}

// TestServerCreateSessionSuccess: a valid request creates via the agent, re-lists,
// and returns the full Session (with its pane id) as 201; a session.create audit
// row is recorded with the right resource + the name in meta.
func TestServerCreateSessionSuccess(t *testing.T) {
	ts := createFakeAgent(t, "tok-a", http.StatusOK, createListBody)
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	sink := &captureSink{}
	d.Audit = audit.NewRecorder(sink)

	r, w := createReq(t, "server-a", "default", `{"name":"newproj"}`)
	d.ServerCreateSessionHandler()(w, r)

	if w.Code != http.StatusCreated {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	var got shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got.Name != "newproj" || got.Server != "server-a" {
		t.Fatalf("session %+v", got)
	}
	if len(got.Windows) != 1 || len(got.Windows[0].Panes) != 1 || got.Windows[0].Panes[0].ID != "%9" {
		t.Fatalf("re-listed session missing pane id: %+v", got)
	}
	e, ok := sink.find("session.create")
	if !ok {
		t.Fatal("no session.create audit row")
	}
	if e.Resource != shared.SessionID("server-a", "default", "newproj") {
		t.Fatalf("audit resource %q", e.Resource)
	}
	if e.Result != "allow" || !strings.Contains(e.Meta, "newproj") {
		t.Fatalf("audit row %+v", e)
	}
}

// TestServerCreateSessionEmptyTargetAuditsDefault: an empty ?target= is normalized
// to "default" so the audit resource keys on a concrete label (not session:id//name).
func TestServerCreateSessionEmptyTargetAuditsDefault(t *testing.T) {
	ts := createFakeAgent(t, "tok-a", http.StatusOK, createListBody)
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	sink := &captureSink{}
	d.Audit = audit.NewRecorder(sink)

	r, w := createReq(t, "server-a", "", `{"name":"newproj"}`) // no ?target=
	d.ServerCreateSessionHandler()(w, r)

	if w.Code != http.StatusCreated {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	e, ok := sink.find("session.create")
	if !ok {
		t.Fatal("no session.create audit row")
	}
	if e.Resource != shared.SessionID("server-a", "default", "newproj") {
		t.Fatalf("empty target must audit as default, got resource %q", e.Resource)
	}
}

// TestServerCreateSessionRelistFailureStill201: when the agent creates the session
// but the post-create re-list fails, the create still succeeded — the handler must
// return 201 (with the bare session) and still audit, NOT 502.
func TestServerCreateSessionRelistFailureStill201(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok-a" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		switch r.Method {
		case http.MethodPost:
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"name":"newproj"}`))
		case http.MethodGet:
			w.WriteHeader(http.StatusInternalServerError) // re-list fails
		}
	}))
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	sink := &captureSink{}
	d.Audit = audit.NewRecorder(sink)

	r, w := createReq(t, "server-a", "default", `{"name":"newproj"}`)
	d.ServerCreateSessionHandler()(w, r)

	if w.Code != http.StatusCreated {
		t.Fatalf("re-list failure after a successful create must still be 201, got %d body %s", w.Code, w.Body)
	}
	var got shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil || got.Name != "newproj" {
		t.Fatalf("bare session: err=%v got=%+v", err, got)
	}
	if _, ok := sink.find("session.create"); !ok {
		t.Fatal("create must still be audited even when re-list fails")
	}
}

// TestServerCreateSessionForwardsRawTargetToAgent: with no ?target=, the hub must
// forward the RAW (empty) target to the agent — so the agent resolves its first
// target like the list path, not require a literal "default" label — while the
// audit resource still keys on a concrete "default" label.
func TestServerCreateSessionForwardsRawTargetToAgent(t *testing.T) {
	var gotTarget string
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok-a" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		if r.Method == http.MethodPost {
			gotTarget = r.URL.Query().Get("target") // what the hub forwarded
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"name":"newproj"}`))
			return
		}
		_, _ = w.Write([]byte(createListBody)) // GET re-list
	}))
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	sink := &captureSink{}
	d.Audit = audit.NewRecorder(sink)

	r, w := createReq(t, "server-a", "", `{"name":"newproj"}`) // no ?target=
	d.ServerCreateSessionHandler()(w, r)

	if w.Code != http.StatusCreated {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	if gotTarget != "" {
		t.Fatalf("hub must forward the raw (empty) target to the agent, got %q", gotTarget)
	}
	e, ok := sink.find("session.create")
	if !ok || e.Resource != shared.SessionID("server-a", "default", "newproj") {
		t.Fatalf("audit resource must use the default label: %+v", e)
	}
}

// TestServerCreateSessionBadNameIs400: an invalid name is rejected at the browser
// boundary BEFORE the agent is contacted (the agent URL is unreachable, proving
// no agent call is made).
func TestServerCreateSessionBadNameIs400(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://127.0.0.1:0", Bearer: "tok-a", Status: "active"})
	r, w := createReq(t, "server-a", "", `{"name":"-bad name"}`)
	d.ServerCreateSessionHandler()(w, r)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("bad name must be 400, got %d body %s", w.Code, w.Body)
	}
}

// TestServerCreateSessionMalformedBodyIs400: a non-JSON body → 400.
func TestServerCreateSessionMalformedBodyIs400(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://127.0.0.1:0", Bearer: "tok-a", Status: "active"})
	r, w := createReq(t, "server-a", "", `{not json`)
	d.ServerCreateSessionHandler()(w, r)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("malformed body must be 400, got %d", w.Code)
	}
}

// TestServerCreateSessionForwardsCommand: the hub forwards a non-empty command
// to the agent verbatim (the agent is the exec boundary; design doc D13 — no
// new capability beyond existing session-create + send-keys).
func TestServerCreateSessionForwardsCommand(t *testing.T) {
	var gotBody string
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodPost:
			b, _ := io.ReadAll(r.Body)
			gotBody = string(b)
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"name":"newproj"}`))
		case http.MethodGet:
			_, _ = w.Write([]byte(createListBody))
		}
	}))
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	r, w := createReq(t, "server-a", "default", `{"name":"newproj","command":"claude \"/epic-pipeline 4\""}`)
	d.ServerCreateSessionHandler()(w, r)
	if w.Code != http.StatusCreated {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	if !strings.Contains(gotBody, `"command":"claude \"/epic-pipeline 4\""`) {
		t.Fatalf("agent did not receive the command: %s", gotBody)
	}
}

// TestServerCreateSessionExistsIs409: the agent's 409 (duplicate) maps to a hub 409.
func TestServerCreateSessionExistsIs409(t *testing.T) {
	ts := createFakeAgent(t, "tok-a", http.StatusConflict, "")
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	r, w := createReq(t, "server-a", "", `{"name":"dup"}`)
	d.ServerCreateSessionHandler()(w, r)
	if w.Code != http.StatusConflict {
		t.Fatalf("duplicate must be 409, got %d", w.Code)
	}
}

// TestServerCreateSessionInvalidFromAgentIs400: the agent's 400 (cwd/command
// rejected at the exec boundary) maps to a hub 400.
func TestServerCreateSessionInvalidFromAgentIs400(t *testing.T) {
	ts := createFakeAgent(t, "tok-a", http.StatusBadRequest, "")
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	r, w := createReq(t, "server-a", "", `{"name":"ok"}`)
	d.ServerCreateSessionHandler()(w, r)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("agent-invalid must be 400, got %d", w.Code)
	}
}

// TestServerCreateSessionAgentTransportErrorIs502: an unreachable agent → 502.
func TestServerCreateSessionAgentTransportErrorIs502(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://127.0.0.1:0", Bearer: "tok-a", Status: "active"})
	r, w := createReq(t, "server-a", "", `{"name":"ok"}`)
	d.ServerCreateSessionHandler()(w, r)
	if w.Code != http.StatusBadGateway {
		t.Fatalf("transport error must be 502, got %d", w.Code)
	}
}

// TestServerCreateSessionUnknownServerIs404: a valid name on an unknown server → 404.
func TestServerCreateSessionUnknownServerIs404(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://x", Bearer: "tok-a", Status: "active"})
	r, w := createReq(t, "no-such", "", `{"name":"ok"}`)
	d.ServerCreateSessionHandler()(w, r)
	if w.Code != http.StatusNotFound {
		t.Fatalf("unknown server must be 404, got %d", w.Code)
	}
}

// TestServerCreateSessionDeniesEmptyPrincipal: no principal → 403 (authz chokepoint).
func TestServerCreateSessionDeniesEmptyPrincipal(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://x", Bearer: "tok-a", Status: "active"})
	r := withPrincipal(httptest.NewRequest("POST", "/api/v1/servers/server-a/sessions", strings.NewReader(`{"name":"ok"}`)), authz.Principal{})
	r.SetPathValue("id", "server-a")
	w := httptest.NewRecorder()
	d.ServerCreateSessionHandler()(w, r)
	if w.Code != http.StatusForbidden {
		t.Fatalf("empty principal must be 403, got %d", w.Code)
	}
}

// TestServerCreateSessionRequiresCSRF: through the full router, a POST without an
// X-CSRF-Token is rejected (403) by RequireAuth before reaching the handler.
func TestServerCreateSessionRequiresCSRF(t *testing.T) {
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("agent must not be called when CSRF fails (method=%s)", r.Method)
	}))
	defer agent.Close()
	h, d := buildHub(t, agent.URL, "agent-tok")
	defer d.Close()
	cookie, _ := login(t, h)

	req := httptest.NewRequest("POST", "/api/v1/servers/server-a/sessions", strings.NewReader(`{"name":"x"}`))
	req.AddCookie(cookie)
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusForbidden {
		t.Fatalf("missing CSRF must be 403, got %d body %s", w.Code, w.Body)
	}
}

// TestServerCreateSessionEndToEnd: through the full router (route wired, CSRF
// passes), a valid create returns 201 with the re-listed session and persists a
// session.create audit row in the real DB.
func TestServerCreateSessionEndToEnd(t *testing.T) {
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer agent-tok" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		if r.Method == http.MethodPost {
			_, _ = w.Write([]byte(`{"name":"newproj"}`))
			return
		}
		_, _ = w.Write([]byte(createListBody))
	}))
	defer agent.Close()
	h, d := buildHub(t, agent.URL, "agent-tok")
	defer d.Close()
	cookie, csrf := login(t, h)

	req := httptest.NewRequest("POST", "/api/v1/servers/server-a/sessions?target=default", strings.NewReader(`{"name":"newproj"}`))
	req.AddCookie(cookie)
	req.Header.Set("X-CSRF-Token", csrf)
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != http.StatusCreated {
		t.Fatalf("want 201, got %d body %s", w.Code, w.Body)
	}
	var got shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got.Name != "newproj" || len(got.Windows) != 1 || got.Windows[0].Panes[0].ID != "%9" {
		t.Fatalf("session %+v", got)
	}
	rows, err := d.Recent(context.Background(), 20)
	if err != nil {
		t.Fatalf("recent: %v", err)
	}
	found := false
	for _, e := range rows {
		if e.Action == "session.create" && strings.Contains(e.Meta, "newproj") {
			found = true
		}
	}
	if !found {
		t.Fatal("no session.create audit row persisted")
	}
}

func fakeAgentSrv(t *testing.T, token string) *httptest.Server {
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+token {
			w.WriteHeader(401)
			return
		}
		w.Write([]byte(`{"sessions":[{"name":"proj","server":"x","target":"default","cwd":"/p","command":"claude","windows":[]}]}`))
	}))
}

func depsWith(srv db.Server) Deps {
	d := testDeps(registry.New(fakeStore{servers: map[string]db.Server{srv.ID: srv}}))
	d.Agent = registry.NewClient(2 * time.Second)
	return d
}

func TestServerSessionsReturnsStampedList(t *testing.T) {
	ts := fakeAgentSrv(t, "tok-a")
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/server-a/sessions", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "server-a")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)
	if w.Code != 200 {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	var got []shared.Session
	json.NewDecoder(w.Body).Decode(&got)
	if len(got) != 1 || got[0].Name != "proj" || got[0].Server != "server-a" {
		t.Fatalf("got %+v", got)
	}
}

// TestServerSessionsForwardsTargetToAgent: the list handler must forward the
// ?target= query param to the agent, so a board viewing a project bound to a
// non-default tmux target lists THAT socket — not the agent's default — else the
// live runner shows as "session ended". Regression for the dropped-param bug
// (the handler used to hardcode an empty target while the web layer sends one).
func TestServerSessionsForwardsTargetToAgent(t *testing.T) {
	var gotTarget string
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok-a" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		gotTarget = r.URL.Query().Get("target") // what the hub forwarded
		_, _ = w.Write([]byte(createListBody))
	}))
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/server-a/sessions?target=work", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "server-a")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)
	if w.Code != http.StatusOK {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	if gotTarget != "work" {
		t.Fatalf("list handler must forward ?target= to the agent, got %q", gotTarget)
	}
}

func TestServerSessionsAgentErrorIs502(t *testing.T) {
	ts := fakeAgentSrv(t, "tok-a")
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "WRONG", Status: "active"}) // agent will 401
	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/server-a/sessions", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "server-a")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)
	if w.Code != http.StatusBadGateway {
		t.Fatalf("agent error must be 502, got %d", w.Code)
	}
}

func TestServerSessionsUnknownServerIs404(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://x", Bearer: "tok-a", Status: "active"})
	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/no-such/sessions", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "no-such")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)
	if w.Code != http.StatusNotFound {
		t.Fatalf("unknown server must be 404, got %d", w.Code)
	}
}

func TestSessionDetailUnknownServerIs404(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://x", Bearer: "tok-a", Status: "active"})
	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/no-such/sessions/whatever", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "no-such")
	r.SetPathValue("name", "whatever")
	w := httptest.NewRecorder()
	d.SessionDetailHandler()(w, r)
	if w.Code != http.StatusNotFound {
		t.Fatalf("unknown server must be 404, got %d", w.Code)
	}
}

func TestSessionDetailFoundAndNotFound(t *testing.T) {
	ts := fakeAgentSrv(t, "tok-a")
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})

	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/server-a/sessions/proj", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "server-a")
	r.SetPathValue("name", "proj")
	w := httptest.NewRecorder()
	d.SessionDetailHandler()(w, r)
	if w.Code != 200 {
		t.Fatalf("found code %d", w.Code)
	}

	r2 := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/server-a/sessions/ghost", nil), authz.Principal{ID: "u1"})
	r2.SetPathValue("id", "server-a")
	r2.SetPathValue("name", "ghost")
	w2 := httptest.NewRecorder()
	d.SessionDetailHandler()(w2, r2)
	if w2.Code != http.StatusNotFound {
		t.Fatalf("missing session must be 404, got %d", w2.Code)
	}
}

func TestSessionDetailHonorsTargetQuery(t *testing.T) {
	var gotTarget string
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok-a" {
			w.WriteHeader(401)
			return
		}
		gotTarget = r.URL.Query().Get("target")
		w.Write([]byte(`{"sessions":[{"name":"proj","server":"x","target":"work","cwd":"/p","command":"claude","windows":[]}]}`))
	}))
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})

	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/server-a/sessions/proj?target=work", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "server-a")
	r.SetPathValue("name", "proj")
	w := httptest.NewRecorder()
	d.SessionDetailHandler()(w, r)
	if w.Code != 200 {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	if gotTarget != "work" {
		t.Fatalf("agent saw target %q, want work", gotTarget)
	}
}

// TestServerSessionsOverlaysProjectionState: the projection's Global state wins
// over the agent's inline state when the projection has an entry for the session.
func TestServerSessionsOverlaysProjectionState(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok" {
			w.WriteHeader(401)
			return
		}
		// agent reports session "api" with state=unknown (pre-poll inline value)
		w.Write([]byte(`{"sessions":[{"name":"api","server":"s","target":"","state":"unknown","cwd":"/","command":"claude","windows":[]}]}`))
	}))
	defer ts.Close()

	proj := state.NewProjection()
	proj.Set(state.SessionView{ServerID: "s", Session: "api", Global: shared.StateBlocked})

	d := depsWith(db.Server{ID: "s", URL: ts.URL, Bearer: "tok", Status: "active"})
	d.Proj = proj

	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/s/sessions", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "s")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)

	if w.Code != 200 {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	var got []shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(got) != 1 || got[0].State != shared.StateBlocked {
		t.Fatalf("overlay: want state=%q, got %+v", shared.StateBlocked, got)
	}
}

// TestServerSessionsOverlaysProjectionStateBySessionTarget: when the projection holds
// a session keyed under a non-empty target label (the agent-reported session Target),
// the overlay must match on that label — not on a hardcoded "".
func TestServerSessionsOverlaysProjectionStateBySessionTarget(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok" {
			w.WriteHeader(401)
			return
		}
		// agent reports session with target="default" and state=unknown (pre-poll inline)
		w.Write([]byte(`{"sessions":[{"name":"api","server":"s","target":"default","state":"unknown","cwd":"/","command":"claude","windows":[]}]}`))
	}))
	defer ts.Close()

	proj := state.NewProjection()
	// Store under the non-empty target matching what the agent returns.
	proj.Set(state.SessionView{ServerID: "s", Target: "default", Session: "api", Global: shared.StateWorking})

	d := depsWith(db.Server{ID: "s", URL: ts.URL, Bearer: "tok", Status: "active"})
	d.Proj = proj

	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/s/sessions", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "s")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)

	if w.Code != 200 {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	var got []shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(got) != 1 || got[0].State != shared.StateWorking {
		t.Fatalf("overlay by session target: want state=%q, got %+v", shared.StateWorking, got)
	}
}

// TestServerSessionsPrePollFallback: when the projection has no entry for a session
// the agent's inline state is kept unchanged (pre-poll fallback).
func TestServerSessionsPrePollFallback(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok" {
			w.WriteHeader(401)
			return
		}
		// agent reports session "api" with state=working
		w.Write([]byte(`{"sessions":[{"name":"api","server":"s","target":"","state":"working","cwd":"/","command":"claude","windows":[]}]}`))
	}))
	defer ts.Close()

	d := depsWith(db.Server{ID: "s", URL: ts.URL, Bearer: "tok", Status: "active"})
	d.Proj = state.NewProjection() // empty projection — no entry for "api"

	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/s/sessions", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "s")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)

	if w.Code != 200 {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	var got []shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(got) != 1 || got[0].State != shared.StateWorking {
		t.Fatalf("fallback: want state=%q, got %+v", shared.StateWorking, got)
	}
}

// TestServerSessionsSeenProjection_DonePlusSeen_YieldsIdle: a session with
// projection Global=done and a seen row (LastFocusedAt >= LatestReceivedAt) for
// the requesting principal must render state=idle (B3 seen projection).
func TestServerSessionsSeenProjection_DonePlusSeen_YieldsIdle(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok" {
			w.WriteHeader(401)
			return
		}
		w.Write([]byte(`{"sessions":[{"name":"api","server":"s","target":"","state":"unknown","cwd":"/","command":"claude","windows":[]}]}`))
	}))
	defer ts.Close()

	proj := state.NewProjection()
	proj.Set(state.SessionView{
		ServerID:         "s",
		Target:           "",
		Session:          "api",
		Global:           shared.StateDone,
		LatestReceivedAt: "2026-01-01T10:00:00.000",
	})

	seenStore := &fakeSeenStore{}
	_ = seenStore.UpsertSeen(context.Background(), db.PrincipalSeen{
		PrincipalID:   "u1",
		ServerID:      "s",
		TargetID:      "",
		Session:       "api",
		LastFocusedAt: "2026-01-01T10:00:01.000", // after LatestReceivedAt → done→idle
	})

	d := depsWith(db.Server{ID: "s", URL: ts.URL, Bearer: "tok", Status: "active"})
	d.Proj = proj
	d.Seen = seenStore

	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/s/sessions", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "s")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)

	if w.Code != 200 {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	var got []shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(got) != 1 || got[0].State != shared.StateIdle {
		t.Fatalf("seen projection: want state=%q, got %+v", shared.StateIdle, got)
	}
}

// TestServerSessionsSeenProjection_DoneNoSeen_YieldsDone: a session with
// projection Global=done and NO seen row for the requesting principal must
// render state=done (pass-through — no seen projection applied).
func TestServerSessionsSeenProjection_DoneNoSeen_YieldsDone(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok" {
			w.WriteHeader(401)
			return
		}
		w.Write([]byte(`{"sessions":[{"name":"api","server":"s","target":"","state":"unknown","cwd":"/","command":"claude","windows":[]}]}`))
	}))
	defer ts.Close()

	proj := state.NewProjection()
	proj.Set(state.SessionView{
		ServerID:         "s",
		Target:           "",
		Session:          "api",
		Global:           shared.StateDone,
		LatestReceivedAt: "2026-01-01T10:00:00.000",
	})

	d := depsWith(db.Server{ID: "s", URL: ts.URL, Bearer: "tok", Status: "active"})
	d.Proj = proj
	d.Seen = &fakeSeenStore{} // empty — no seen row

	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/s/sessions", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "s")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)

	if w.Code != 200 {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	var got []shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(got) != 1 || got[0].State != shared.StateDone {
		t.Fatalf("no-seen passthrough: want state=%q, got %+v", shared.StateDone, got)
	}
}

// TestServerSessionsSeenProjection_GetSeenError_PassesThroughGlobal: a GetSeen
// error is non-fatal — the projection's global state passes through unmasked
// (no 500, no idle masking) so a transient seen-store failure can't hide a done.
func TestServerSessionsSeenProjection_GetSeenError_PassesThroughGlobal(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok" {
			w.WriteHeader(401)
			return
		}
		w.Write([]byte(`{"sessions":[{"name":"api","server":"s","target":"","state":"unknown","cwd":"/","command":"claude","windows":[]}]}`))
	}))
	defer ts.Close()

	proj := state.NewProjection()
	proj.Set(state.SessionView{
		ServerID:         "s",
		Target:           "",
		Session:          "api",
		Global:           shared.StateDone,
		LatestReceivedAt: "2026-01-01T10:00:00.000",
	})

	d := depsWith(db.Server{ID: "s", URL: ts.URL, Bearer: "tok", Status: "active"})
	d.Proj = proj
	d.Seen = &fakeSeenStore{getErr: errors.New("seen store unavailable")}

	r := withPrincipal(httptest.NewRequest("GET", "/api/v1/servers/s/sessions", nil), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "s")
	w := httptest.NewRecorder()
	d.ServerSessionsHandler()(w, r)

	if w.Code != 200 {
		t.Fatalf("GetSeen error must not 500: code %d body %s", w.Code, w.Body)
	}
	var got []shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(got) != 1 || got[0].State != shared.StateDone {
		t.Fatalf("error passthrough: want state=%q, got %+v", shared.StateDone, got)
	}
}

func renameReq(t *testing.T, id, target, body string) (*http.Request, *httptest.ResponseRecorder) {
	t.Helper()
	u := "/api/v1/servers/" + id + "/sessions/rename"
	if target != "" {
		u += "?target=" + target
	}
	r := withPrincipal(httptest.NewRequest("POST", u, strings.NewReader(body)), authz.Principal{ID: "u1"})
	r.SetPathValue("id", id)
	return r, httptest.NewRecorder()
}

// TestServerRenameSessionSuccess: a valid rename calls the agent, re-lists, and
// returns the renamed Session (201) with a session.rename audit row (from+to in meta).
func TestServerRenameSessionSuccess(t *testing.T) {
	ts := createFakeAgent(t, "tok-a", http.StatusOK, createListBody) // re-list returns "newproj"
	defer ts.Close()
	d := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	sink := &captureSink{}
	d.Audit = audit.NewRecorder(sink)

	r, w := renameReq(t, "server-a", "default", `{"from":"old","to":"newproj"}`)
	d.ServerRenameSessionHandler()(w, r)

	if w.Code != http.StatusCreated {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
	var got shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil {
		t.Fatal(err)
	}
	if got.Name != "newproj" || len(got.Windows) != 1 || got.Windows[0].Panes[0].ID != "%9" {
		t.Fatalf("renamed session missing pane id: %+v", got)
	}
	e, ok := sink.find("session.rename")
	if !ok {
		t.Fatal("no session.rename audit row")
	}
	if e.Resource != shared.SessionID("server-a", "default", "newproj") {
		t.Fatalf("audit resource %q", e.Resource)
	}
	if !strings.Contains(e.Meta, "old") || !strings.Contains(e.Meta, "newproj") {
		t.Fatalf("audit meta must carry from+to: %s", e.Meta)
	}
}

func TestServerRenameSessionRejects(t *testing.T) {
	// Each case maps an agent/hub condition to a status. fakeStatus<0 means "no agent
	// reached" (a dead URL or an early-reject path).
	cases := []struct {
		name, id, body string
		fakeStatus     int
		want           int
	}{
		{"bad new name", "server-a", `{"from":"old","to":"-bad name"}`, -1, http.StatusBadRequest},
		{"empty from", "server-a", `{"from":"","to":"newname"}`, -1, http.StatusBadRequest},
		{"unknown server", "no-such", `{"from":"old","to":"newname"}`, -1, http.StatusNotFound},
		{"agent duplicate", "server-a", `{"from":"old","to":"taken"}`, http.StatusConflict, http.StatusConflict},
		{"agent no-session", "server-a", `{"from":"ghost","to":"newname"}`, http.StatusNotFound, http.StatusNotFound},
		{"agent invalid", "server-a", `{"from":"old","to":"newname"}`, http.StatusBadRequest, http.StatusBadRequest},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			url := "http://127.0.0.1:0" // unreachable for the early-reject cases
			if c.fakeStatus >= 0 {
				ts := createFakeAgent(t, "tok-a", c.fakeStatus, "")
				defer ts.Close()
				url = ts.URL
			}
			d := depsWith(db.Server{ID: "server-a", URL: url, Bearer: "tok-a", Status: "active"})
			r, w := renameReq(t, c.id, "", c.body)
			d.ServerRenameSessionHandler()(w, r)
			if w.Code != c.want {
				t.Fatalf("code %d, want %d (%s)", w.Code, c.want, w.Body)
			}
		})
	}
}

// TestServerRenameSessionTransportErrorIs502: an unreachable agent → 502.
func TestServerRenameSessionTransportErrorIs502(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://127.0.0.1:0", Bearer: "tok-a", Status: "active"})
	r, w := renameReq(t, "server-a", "", `{"from":"old","to":"newname"}`)
	d.ServerRenameSessionHandler()(w, r)
	if w.Code != http.StatusBadGateway {
		t.Fatalf("transport error must be 502, got %d", w.Code)
	}
}

// TestServerRenameSessionDeniesEmptyPrincipal: no principal → 403 (authz chokepoint).
func TestServerRenameSessionDeniesEmptyPrincipal(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://x", Bearer: "tok-a", Status: "active"})
	r := withPrincipal(httptest.NewRequest("POST", "/api/v1/servers/server-a/sessions/rename", strings.NewReader(`{"from":"old","to":"new"}`)), authz.Principal{})
	r.SetPathValue("id", "server-a")
	w := httptest.NewRecorder()
	d.ServerRenameSessionHandler()(w, r)
	if w.Code != http.StatusForbidden {
		t.Fatalf("empty principal must be 403, got %d", w.Code)
	}
}

func TestServerKillSessionForwardsAndAudits(t *testing.T) {
	var gotName string
	agent := killFakeAgent(t, func(name string) (int, string) { gotName = name; return 200, `{"name":"proj"}` })
	defer agent.Close()
	sink := &recSink{}
	d := killDeps(agent.URL, sink) // helper below; wires a registry pointing at agent + audit sink
	rr := doKill(t, d, "aigallery", `{"name":"proj"}`)
	if rr.Code != http.StatusOK {
		t.Fatalf("code %d body %s", rr.Code, rr.Body.String())
	}
	if gotName != "proj" {
		t.Fatalf("agent saw name %q", gotName)
	}
	if !contains(sink.actions(), "session.kill") {
		t.Fatalf("session.kill not audited; saw %v", sink.actions())
	}
}

func TestServerKillSessionDenyEmptyPrincipalAudited(t *testing.T) {
	sink := &recSink{}
	d := killDeps("http://unused", sink)
	rr := doKillAs(t, d, authz.Principal{}, "aigallery", `{"name":"proj"}`) // empty principal → deny
	if rr.Code != http.StatusForbidden {
		t.Fatalf("want 403, got %d", rr.Code)
	}
}

func TestServerKillSessionNotFoundMaps404(t *testing.T) {
	agent := killFakeAgent(t, func(string) (int, string) { return 404, `{"error":"no such session"}` })
	defer agent.Close()
	d := killDeps(agent.URL, &recSink{})
	rr := doKill(t, d, "aigallery", `{"name":"gone"}`)
	if rr.Code != http.StatusNotFound {
		t.Fatalf("want 404, got %d", rr.Code)
	}
}

func TestServerKillSessionEmptyNameIs400(t *testing.T) {
	d := killDeps("http://unused", &recSink{})
	rr := doKill(t, d, "aigallery", `{"name":""}`)
	if rr.Code != http.StatusBadRequest {
		t.Fatalf("want 400, got %d", rr.Code)
	}
}

// killFakeAgent serves POST /sessions/kill, returning (status, body) from decide(name).
func killFakeAgent(t *testing.T, decide func(name string) (int, string)) *httptest.Server {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /sessions/kill", func(w http.ResponseWriter, r *http.Request) {
		var req shared.KillSessionRequest
		_ = json.NewDecoder(r.Body).Decode(&req)
		code, body := decide(req.Name)
		w.WriteHeader(code)
		_, _ = w.Write([]byte(body))
	})
	return httptest.NewServer(mux)
}

func killDeps(agentURL string, sink audit.Sink) Deps {
	srv := db.Server{ID: "aigallery", Name: "AG", URL: agentURL, Bearer: "b", Status: "active"}
	d := testDeps(registry.New(fakeStore{servers: map[string]db.Server{srv.ID: srv}}))
	d.Audit = audit.NewRecorder(sink)
	d.Agent = registry.NewClient(2 * time.Second)
	return d
}

func doKill(t *testing.T, d Deps, id, body string) *httptest.ResponseRecorder {
	return doKillAs(t, d, authz.Principal{ID: "u1"}, id, body)
}

func doKillAs(t *testing.T, d Deps, p authz.Principal, id, body string) *httptest.ResponseRecorder {
	mux := http.NewServeMux()
	mux.Handle("POST /api/v1/servers/{id}/sessions/kill", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		d.ServerKillSessionHandler()(w, withPrincipal(r, p))
	}))
	rr := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/v1/servers/"+id+"/sessions/kill", strings.NewReader(body))
	mux.ServeHTTP(rr, req)
	return rr
}

func TestServerCreatePassesOnWhyAnAgentRefused(t *testing.T) {
	const (
		conversation = `{"name":"newproj","agent":"codex"}`
		notFound     = `{"error":"codex was not found on this host"}`
		general      = `{"error":"invalid session request"}`
	)
	for name, c := range map[string]struct{ body, agentAnswers, want string }{
		"program": {conversation, notFound, notFound},
		"folder": {conversation, `{"error":"cwd \"/srv\" is outside the allowed session_dirs"}`,
			`{"error":"cwd \"/srv\" is outside the allowed session_dirs"}`},
		"terminal":     {`{"name":"newproj"}`, notFound, general},
		"no JSON":      {conversation, "bad request", general},
		"no reason":    {conversation, `{}`, general},
		"endless text": {conversation, `{"error":"` + strings.Repeat("a", 1<<20) + `"}`, general},
	} {
		t.Run(name, func(t *testing.T) {
			mux := http.NewServeMux()
			mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
				_, _ = w.Write([]byte(`{"ok":true,"conversations":[]}`))
			})
			mux.HandleFunc("POST /sessions", func(w http.ResponseWriter, r *http.Request) {
				w.WriteHeader(http.StatusBadRequest)
				_, _ = w.Write([]byte(c.agentAnswers))
			})
			agent := httptest.NewServer(mux)
			defer agent.Close()
			d := depsWith(db.Server{ID: "server-a", URL: agent.URL, Bearer: "tok-a", Status: "active"})
			r, w := createReq(t, "server-a", "", c.body)
			d.ServerCreateSessionHandler()(w, r)
			if got := strings.TrimSpace(w.Body.String()); w.Code != http.StatusBadRequest || got != c.want {
				t.Errorf("answered %d %.200s, want 400 %s", w.Code, got, c.want)
			}
		})
	}
}

func TestServerCreateConversation(t *testing.T) {
	const wanted = `{"name":"newproj","agent":"claude","skipChecks":true}`
	for name, c := range map[string]struct {
		health       string // empty: health cannot be had
		body         string
		agentAnswers int
		want         int
		created      bool
	}{
		"new agent":                  {`{"ok":true,"conversations":["claude"]}`, wanted, 200, 201, true},
		"old agent":                  {`{"ok":true}`, wanted, 200, 501, false},
		"no health":                  {"", wanted, 200, 502, false},
		"health that is not JSON":    {"ok", wanted, 200, 502, false},
		"new agent without programs": {`{"ok":true,"conversations":[]}`, wanted, 400, 400, true},
		"terminal on an old agent":   {`{"ok":true}`, `{"name":"newproj"}`, 200, 201, true},
		"terminal without health":    {"", `{"name":"newproj"}`, 200, 201, true},
	} {
		t.Run(name, func(t *testing.T) {
			var sent string
			mux := http.NewServeMux()
			mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
				if c.health == "" {
					w.WriteHeader(http.StatusInternalServerError)
				}
				_, _ = w.Write([]byte(c.health))
			})
			mux.HandleFunc("POST /sessions", func(w http.ResponseWriter, r *http.Request) {
				body, _ := io.ReadAll(r.Body)
				sent = string(body)
				w.WriteHeader(c.agentAnswers)
				_, _ = w.Write([]byte(`{"name":"newproj"}`))
			})
			mux.HandleFunc("GET /sessions", func(w http.ResponseWriter, r *http.Request) {
				_, _ = w.Write([]byte(createListBody))
			})
			agent := httptest.NewServer(mux)
			defer agent.Close()
			d := depsWith(db.Server{ID: "server-a", URL: agent.URL, Bearer: "tok-a", Status: "active"})
			// The poller's copy may be out of date either way.
			d.Conversations = func(string) *[]string {
				if c.want == http.StatusNotImplemented {
					return &[]string{"claude"}
				}
				return nil
			}
			r, w := createReq(t, "server-a", "", c.body)
			d.ServerCreateSessionHandler()(w, r)
			if w.Code != c.want {
				t.Errorf("answered %d %s, want %d", w.Code, w.Body, c.want)
			}
			if c.want == http.StatusNotImplemented && !strings.Contains(w.Body.String(), "Update the agent on this server to use conversations.") {
				t.Errorf("message %s", w.Body)
			}
			want := ""
			if c.created {
				want = c.body
			}
			if sent != want {
				t.Errorf("the agent was asked to create %q, want %q", sent, want)
			}
		})
	}
}

// viewAgent answers a switch with status and answer, and tells what it was sent.
func viewAgent(t *testing.T, status int, answer string) (d Deps, sink *captureSink, sent *string) {
	t.Helper()
	sink, sent = &captureSink{}, new(string)
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			_, _ = w.Write([]byte(createListBody))
			return
		}
		body, _ := io.ReadAll(r.Body)
		*sent = r.Header.Get("Authorization") + " " + r.URL.String() + " " + string(body)
		w.WriteHeader(status)
		_, _ = w.Write([]byte(answer))
	}))
	t.Cleanup(ts.Close)
	d = depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"})
	d.Audit = audit.NewRecorder(sink)
	return d, sink, sent
}

func askView(ctx context.Context, d Deps, principal, body string) *httptest.ResponseRecorder {
	r := withPrincipal(httptest.NewRequestWithContext(ctx, "POST", "/api/v1/servers/server-a/sessions/view?target=prod", strings.NewReader(body)), authz.Principal{ID: principal})
	r.SetPathValue("id", "server-a")
	w := httptest.NewRecorder()
	d.ServerViewSessionHandler()(w, r)
	return w
}

func TestServerViewSession(t *testing.T) {
	d, sink, sent := viewAgent(t, http.StatusOK, `{"name":"newproj"}`)
	w := askView(t.Context(), d, "u1", `{"name":"newproj","view":"terminal","stop":true}`)
	var got shared.Session
	if err := json.NewDecoder(w.Body).Decode(&got); err != nil || w.Code != http.StatusCreated || len(got.Windows) != 1 {
		t.Errorf("answered %d %+v, %v", w.Code, got, err)
	}
	if want := `Bearer tok-a /sessions/view?target=prod {"name":"newproj","view":"terminal","stop":true}`; *sent != want {
		t.Errorf("the agent got %s, want %s", *sent, want)
	}
	e, _ := sink.find("session.switch")
	if e.PrincipalID != "u1" || e.Resource != shared.SessionID("server-a", "prod", "newproj") || e.Meta != `{"session":"newproj","view":"terminal"}` {
		t.Errorf("audited %+v", sink.entries)
	}
}

// contextSink refuses an entry whose context has ended, as the database does.
type contextSink struct{ captureSink }

func (s *contextSink) Append(ctx context.Context, e db.AuditEntry) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	return s.captureSink.Append(ctx, e)
}

func TestASwitchIsAuditedWithoutTheClient(t *testing.T) {
	ctx, leave := context.WithCancel(t.Context())
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		leave()
		select {
		case <-r.Context().Done():
		case <-time.After(100 * time.Millisecond):
		}
		_, _ = w.Write([]byte(`{"name":"newproj"}`))
	}))
	defer ts.Close()
	d, sink := depsWith(db.Server{ID: "server-a", URL: ts.URL, Bearer: "tok-a", Status: "active"}), &contextSink{}
	d.Audit = audit.NewRecorder(sink)
	askView(ctx, d, "u1", `{"name":"newproj","view":"terminal"}`)
	if e, ok := sink.find("session.switch"); !ok || e.PrincipalID != "u1" {
		t.Errorf("audited %+v", sink.entries)
	}
}

func TestServerViewSessionPassesOnTheAgentsAnswer(t *testing.T) {
	const busy = `{"error":"The agent is working or waiting for an answer."}`
	for name, c := range map[string]struct {
		status   int
		answer   string
		want     int
		wantBody string
	}{
		"busy":              {409, busy, 409, busy},
		"no such session":   {404, `{"error":"no such session"}`, 404, `{"error":"no such session"}`},
		"bad view":          {400, `{"error":"view must be conversation or terminal"}`, 400, `{"error":"view must be conversation or terminal"}`},
		"no answer":         {502, `{"error":"The conversation does not answer."}`, 502, `{"error":"The conversation does not answer."}`},
		"failed":            {500, `{"error":"switch failed"}`, 500, `{"error":"switch failed"}`},
		"old agent":         {404, "404 page not found\n", 501, `{"error":"Update the agent on this server to use conversations."}`},
		"the hub's own key": {401, `{"error":"unauthorized"}`, 502, `{"error":"agent unavailable"}`},
		"no reason":         {409, "", 502, `{"error":"agent unavailable"}`},
	} {
		t.Run(name, func(t *testing.T) {
			d, sink, _ := viewAgent(t, c.status, c.answer)
			w := askView(t.Context(), d, "u1", `{"name":"newproj","view":"terminal"}`)
			if w.Code != c.want || strings.TrimSpace(w.Body.String()) != c.wantBody {
				t.Errorf("answered %d %s, want %d %s", w.Code, w.Body, c.want, c.wantBody)
			}
			if len(sink.entries) != 0 {
				t.Errorf("audited %+v", sink.entries)
			}
		})
	}
}

func TestServerViewSessionRefusals(t *testing.T) {
	d, sink, sent := viewAgent(t, http.StatusOK, `{"name":"newproj"}`)
	if w := askView(t.Context(), d, "", `{"name":"newproj","view":"terminal"}`); w.Code != http.StatusForbidden {
		t.Errorf("without a principal: %d", w.Code)
	}
	if e, ok := sink.find("terminal.write"); !ok || e.Result != "deny" {
		t.Errorf("audited %+v", sink.entries)
	}
	for _, body := range []string{`{`, `{"view":"terminal"}`} {
		if w := askView(t.Context(), d, "u1", body); w.Code != http.StatusBadRequest {
			t.Errorf("%s gives %d", body, w.Code)
		}
	}
	if *sent != "" {
		t.Errorf("the agent got %s", *sent)
	}
}
