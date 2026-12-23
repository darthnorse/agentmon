package api

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"agentmon/hubd/internal/audit"
	"agentmon/hubd/internal/authn"
	"agentmon/hubd/internal/authz"
	"agentmon/hubd/internal/db"
	"agentmon/shared"
)

type zeros struct{}

func (zeros) Read(p []byte) (int, error) { clear(p); return len(p), nil }

func TestServerUploadHandler(t *testing.T) {
	const max = shared.MaxUploadBytes
	user := authz.Principal{ID: "u1"}
	for _, tc := range []struct {
		name        string
		principal   authz.Principal
		server      string
		fileName    string
		size        int64
		declared    int64
		agentStatus int
		wantCode    int
		wantError   string
		wantCalls   int32
	}{
		{"success", user, "server-a", "a.png", 5, 5, 201, 201, "", 1},
		{"no principal", authz.Principal{}, "server-a", "a.png", 5, 5, 201, 403, "forbidden", 0},
		{"unknown server", user, "nope", "a.png", 5, 5, 201, 404, "unknown server", 0},
		{"long name", user, "server-a", strings.Repeat("x", 256), 5, 5, 201, 400, "file name is too long", 0},
		{"declared too large", user, "server-a", "a.png", max + 1, max + 1, 201, 413, "file is larger than 50 MB", 0},
		{"undeclared too large", user, "server-a", "a.png", max + 1, -1, 201, 413, "file is larger than 50 MB", 1},
		{"agent says too large", user, "server-a", "a.png", 5, 5, 413, 413, "file is larger than 50 MB", 1},
		{"old agent", user, "server-a", "a.png", 5, 5, 404, 501, "Update the agent on this server to send files", 1},
		{"agent error", user, "server-a", "a.png", 5, 5, 500, 502, "agent unavailable", 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var calls atomic.Int32
			agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				calls.Add(1)
				if _, err := io.Copy(io.Discard, r.Body); err != nil {
					return
				}
				w.WriteHeader(tc.agentStatus)
				_, _ = w.Write([]byte(`{"path":"/up/a.png","size":5}`))
			}))
			defer agent.Close()
			d := depsWith(db.Server{ID: "server-a", URL: agent.URL, Bearer: "tok", Status: "active"})
			sink := &captureSink{}
			d.Audit = audit.NewRecorder(sink)

			r := withPrincipal(httptest.NewRequest("POST", "/x?name="+tc.fileName, io.LimitReader(zeros{}, tc.size)), tc.principal)
			r.ContentLength = tc.declared
			r.SetPathValue("id", tc.server)
			w := httptest.NewRecorder()
			d.ServerUploadHandler()(w, r)

			var body struct {
				shared.UploadResponse
				Error string
			}
			_ = json.Unmarshal(w.Body.Bytes(), &body)
			if w.Code != tc.wantCode || body.Error != tc.wantError || calls.Load() != tc.wantCalls {
				t.Fatalf("code %d error %q agent calls %d; want %d %q %d", w.Code, body.Error, calls.Load(), tc.wantCode, tc.wantError, tc.wantCalls)
			}
			e, audited := sink.find("file.upload")
			if audited != (tc.wantCode == 201) {
				t.Fatalf("audited = %v", audited)
			}
			if audited && (body.Path != "/up/a.png" || e.Resource != "server:server-a" || e.Meta != `{"name":"a.png","size":5}`) {
				t.Fatalf("body %+v, audit %+v", body, e)
			}
		})
	}
}

func TestServerUploadAgentUnreachable(t *testing.T) {
	d := depsWith(db.Server{ID: "server-a", URL: "http://127.0.0.1:1", Status: "active"})
	d.Audit = audit.NewRecorder(nopSink{})
	r := withPrincipal(httptest.NewRequest("POST", "/x?name=a", strings.NewReader("x")), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "server-a")
	w := httptest.NewRecorder()
	d.ServerUploadHandler()(w, r)
	if w.Code != http.StatusBadGateway || !strings.Contains(w.Body.String(), "agent unavailable") {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
}

func TestServerUploadOutlivesServerReadTimeout(t *testing.T) {
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"path":"/up/a","size":6}`))
	}))
	defer agent.Close()
	d := depsWith(db.Server{ID: "server-a", URL: agent.URL, Status: "active"})
	d.Audit = audit.NewRecorder(nopSink{})
	hub := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r = r.WithContext(authn.ContextWithPrincipal(r.Context(), authz.Principal{ID: "u1"}))
		r.SetPathValue("id", "server-a")
		d.ServerUploadHandler()(w, r)
	}))
	hub.Config.ReadTimeout = 200 * time.Millisecond
	hub.Start()
	defer hub.Close()

	pr, pw := io.Pipe()
	go func() {
		for range 6 {
			_, _ = pw.Write([]byte("x"))
			time.Sleep(100 * time.Millisecond)
		}
		_ = pw.Close()
	}()
	resp, err := http.Post(hub.URL+"/?name=slow", "application/octet-stream", pr)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("code %d, want 201", resp.StatusCode)
	}
}

func TestUploadRouteRequiresCSRF(t *testing.T) {
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"path":"/up/a","size":1}`))
	}))
	defer agent.Close()
	h, _ := buildHub(t, agent.URL, "agent-tok")
	cookie, csrf := login(t, h)
	for token, want := range map[string]int{"": http.StatusForbidden, csrf: http.StatusCreated} {
		r := httptest.NewRequest("POST", "/api/v1/servers/server-a/uploads?name=a", strings.NewReader("x"))
		r.AddCookie(cookie)
		if token != "" {
			r.Header.Set("X-CSRF-Token", token)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want {
			t.Errorf("token %q: code %d, want %d (%s)", token, w.Code, want, w.Body)
		}
	}
}

type stalledBody struct{}

func (stalledBody) Read([]byte) (int, error) { return 0, os.ErrDeadlineExceeded }

func TestServerUploadSlowClientIsNotAgentFailure(t *testing.T) {
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
	}))
	defer agent.Close()
	d := depsWith(db.Server{ID: "server-a", URL: agent.URL, Status: "active"})
	d.Audit = audit.NewRecorder(nopSink{})
	r := withPrincipal(httptest.NewRequest("POST", "/x?name=a", stalledBody{}), authz.Principal{ID: "u1"})
	r.SetPathValue("id", "server-a")
	w := httptest.NewRecorder()
	d.ServerUploadHandler()(w, r)
	if w.Code != http.StatusGatewayTimeout || !strings.Contains(w.Body.String(), "the upload timed out") {
		t.Fatalf("code %d body %s", w.Code, w.Body)
	}
}
