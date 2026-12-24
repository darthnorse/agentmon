package api

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"agentmon/agent/internal/config"
	"agentmon/agent/internal/conversation/conversationtest"
	"agentmon/agent/internal/directive"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

// conversationAgent serves the address of an agent whose pane %3 is a
// conversation and %4 is not. The connections to its program arrive on programs.
func conversationAgent(t *testing.T) (agent *httptest.Server, programs <-chan *websocket.Conn) {
	t.Helper()
	conns := make(chan *websocket.Conn, 8)
	socket := listenUnix(t)
	program := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if conn, err := (&websocket.Upgrader{}).Upgrade(w, r, nil); err == nil {
			conns <- conn
		}
	})}
	go program.Serve(socket)
	t.Cleanup(func() { program.Close() })
	return serveConversationAt(t, socket.Addr().String(), nil), conns
}

func listenUnix(t *testing.T) net.Listener {
	t.Helper()
	socket, err := net.Listen("unix", filepath.Join(conversationtest.ShortDir(t), "1.sock"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { socket.Close() })
	return socket
}

func serveConversationAt(t *testing.T, socket string, discoveryErr error) *httptest.Server {
	t.Helper()
	cfg := testTarget()
	cfg.Targets = append(cfg.Targets, config.Target{Label: "other", SocketName: "other"})
	discover := func(_ context.Context, opts tmux.DiscoverOpts) (tmux.Discovery, error) {
		if opts.SocketName != "" {
			return tmux.Discovery{}, discoveryErr
		}
		return tmux.Discovery{Conversations: map[string]tmux.Mark{"%3": {Agent: "claude", Socket: socket}}}, discoveryErr
	}
	mux := http.NewServeMux()
	mux.Handle("GET /panes/{paneId}/conversation", RequireBearer(wsToken,
		ConversationHandler(cfg, directive.NewVerifier("server-a", []byte(wsKey), nil), discover)))
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	return srv
}

func paneDirective(t *testing.T, target, pane, mode string) string {
	t.Helper()
	header, err := directive.Sign([]byte(wsKey), shared.Directive{
		ServerID: "server-a", Target: target, Resource: shared.PaneID("server-a", target, pane), Mode: mode,
		PrincipalID: "u", Action: "terminal.write", RequestID: "r",
		Exp: time.Now().Add(time.Minute).Format(time.RFC3339), Nonce: time.Now().Format(time.RFC3339Nano),
	})
	if err != nil {
		t.Fatal(err)
	}
	return header
}

func dialConversation(srv *httptest.Server, pane, target, bearer, signed string) (*websocket.Conn, *http.Response, error) {
	header := http.Header{}
	if bearer != "" {
		header.Set("Authorization", "Bearer "+bearer)
	}
	if signed != "" {
		header.Set("X-AgentMon-Directive", signed)
	}
	path := strings.TrimSuffix(panePath(pane), "/io") + "/conversation?target=" + target
	return websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+path, header)
}

// openConversation returns both ends of a relayed conversation.
func openConversation(t *testing.T) (app, program *websocket.Conn) {
	t.Helper()
	agent, programs := conversationAgent(t)
	app, _, err := dialConversation(agent, "%3", "default", wsToken, paneDirective(t, "default", "%3", "rw"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { app.Close() })
	program = <-programs
	t.Cleanup(func() { program.Close() })
	for _, conn := range []*websocket.Conn{app, program} {
		conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	}
	return app, program
}

func TestConversationIsRefused(t *testing.T) {
	agent, programs := conversationAgent(t)
	for name, c := range map[string]struct {
		pane, target, bearer, signed string
		want                         int
	}{
		"no bearer":              {"%3", "default", "", paneDirective(t, "default", "%3", "rw"), 401},
		"no directive":           {"%3", "default", wsToken, "", 403},
		"forged directive":       {"%3", "default", wsToken, "forged.signature", 403},
		"directive for a pane":   {"%3", "default", wsToken, paneDirective(t, "default", "%4", "rw"), 403},
		"directive for a target": {"%3", "default", wsToken, paneDirective(t, "other", "%3", "rw"), 403},
		"read-only directive":    {"%3", "default", wsToken, paneDirective(t, "default", "%3", "ro"), 403},
		"bad pane id":            {"3", "default", wsToken, paneDirective(t, "default", "3", "rw"), 400},
		"unknown target":         {"%3", "none", wsToken, paneDirective(t, "none", "%3", "rw"), 404},
		"a terminal":             {"%4", "default", wsToken, paneDirective(t, "default", "%4", "rw"), 404},
		"other target's pane":    {"%3", "other", wsToken, paneDirective(t, "other", "%3", "rw"), 404},
	} {
		t.Run(name, func(t *testing.T) {
			conn, resp, err := dialConversation(agent, c.pane, c.target, c.bearer, c.signed)
			if err == nil {
				conn.Close()
				t.Fatal("it was opened")
			}
			if resp == nil || resp.StatusCode != c.want {
				t.Fatalf("answered %v, want %d", resp, c.want)
			}
			if c.want == http.StatusNotFound {
				var body struct{ Error string }
				if json.NewDecoder(resp.Body).Decode(&body); body.Error == "" {
					t.Error("the 404 has no message, as if the address were unknown")
				}
			}
		})
	}
	if len(programs) != 0 {
		t.Error("a refused request reached the program")
	}
}

func TestConversationThatCannotBeReached(t *testing.T) {
	socket := listenUnix(t)
	socket.Close()
	for want, agent := range map[int]*httptest.Server{
		http.StatusBadGateway:          serveConversationAt(t, socket.Addr().String(), nil),
		http.StatusInternalServerError: serveConversationAt(t, "", errors.New("tmux failed")),
	} {
		_, resp, err := dialConversation(agent, "%3", "default", wsToken, paneDirective(t, "default", "%3", "rw"))
		if err == nil || resp == nil || resp.StatusCode != want {
			t.Errorf("answered %v, %v, want %d", resp, err, want)
		}
	}
}

func TestConversationFramesPassUnchanged(t *testing.T) {
	app, program := openConversation(t)
	pass := func(from, to *websocket.Conn, kind int, data []byte) {
		t.Helper()
		if err := from.WriteMessage(kind, data); err != nil {
			t.Fatal(err)
		}
		gotKind, got, err := to.ReadMessage()
		if err != nil || gotKind != kind || !bytes.Equal(got, data) {
			t.Fatalf("got %d bytes of kind %d, %v, want %d of kind %d", len(got), gotKind, err, len(data), kind)
		}
	}
	for _, data := range []string{`{"t":"send","id":"1","text":"hi"}`, `{"type":"resize","cols":80,"rows":24}`, "not json"} {
		pass(app, program, websocket.TextMessage, []byte(data))
		pass(program, app, websocket.TextMessage, []byte(data))
	}
	pass(app, program, websocket.BinaryMessage, []byte{0, 255})
	pass(program, app, websocket.BinaryMessage, []byte{0, 255})
	pass(app, program, websocket.TextMessage, bytes.Repeat([]byte("a"), 1<<20))
	pass(program, app, websocket.TextMessage, bytes.Repeat([]byte("a"), 8<<20))
}

func TestConversationMessageFromTheAppIsLimited(t *testing.T) {
	app, program := openConversation(t)
	app.WriteMessage(websocket.TextMessage, bytes.Repeat([]byte("a"), 1<<20+1))
	if _, data, err := program.ReadMessage(); err == nil {
		t.Fatalf("the program got %d bytes", len(data))
	}
}

func TestClosingEitherSideClosesTheOther(t *testing.T) {
	for _, first := range []string{"app", "program"} {
		app, program := openConversation(t)
		closed, other := app, program
		if first == "program" {
			closed, other = program, app
		}
		closed.Close()
		_, _, err := other.ReadMessage()
		var timeout net.Error
		if err == nil || errors.As(err, &timeout) && timeout.Timeout() {
			t.Errorf("after the %s closed, the other side is still open: %v", first, err)
		}
	}
}

func TestConversationIsPinged(t *testing.T) {
	programs := make(chan *websocket.Conn, 1)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		conn, err := wsUpgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		if r.URL.Path == "/program" {
			programs <- conn
			return
		}
		relayConversation(conn, <-programs, 10*time.Millisecond)
	}))
	t.Cleanup(srv.Close)
	dial := func(path string) *websocket.Conn {
		conn, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+path, nil)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.Close() })
		return conn
	}
	dial("/program")
	app := dial("/app")
	pinged := make(chan struct{}, 1)
	app.SetPingHandler(func(string) error {
		select {
		case pinged <- struct{}{}:
		default:
		}
		return nil
	})
	go app.ReadMessage()
	select {
	case <-pinged:
	case <-time.After(10 * time.Second):
		t.Fatal("no ping")
	}
}
