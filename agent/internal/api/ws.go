package api

import (
	"context"
	"encoding/json"
	"log"
	"net/http"
	"time"

	"github.com/gorilla/websocket"

	"agentmon/agent/internal/config"
	"agentmon/agent/internal/directive"
	"agentmon/agent/internal/tmux"
	"agentmon/shared"
)

// wsUpgrader has no per-request state. The agent is LAN-only and already requires
// a bearer token AND a hub-signed directive a browser cannot forge, so an Origin
// check here would add nothing; the browser-facing Origin check lives at the hub
// (spec §13.4).
var wsUpgrader = websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}

// attachWait bounds how long the handler waits for the control-mode attach
// handshake before capturing anyway — a slow attach must degrade to the old
// racy-but-working behavior, never block the terminal open. Var so tests shorten it.
var attachWait = 2 * time.Second

// pingPeriod must stay below the hub's 60 s limit for a silent connection. Var so
// tests shorten it.
var pingPeriod = 20 * time.Second

// PaneConn is the slice of *tmux.ControlClient the WS handler needs; injected so
// the handler is unit-testable without a real tmux.
type PaneConn interface {
	OutputChan() <-chan []byte
	DoneChan() <-chan struct{}
	AttachedChan() <-chan struct{}
	SendInput([]byte) error
	Resize(cols, rows int) error
	Close()
}

// PaneIO serves WS /panes/{paneId}/io. The tmux-facing operations are seams so the
// framing/mode logic can be tested with fakes (production binds the tmux package).
type PaneIO struct {
	Cfg       config.Config
	Verifier  *directive.Verifier
	Run       tmux.Runner
	Capture   func(ctx context.Context, socket, pane string, lines int, restore bool) ([]byte, error)
	NewClient func(ctx context.Context, socket, session, pane string) (PaneConn, error)
	Tune      func(ctx context.Context, socket, session string)
	Sizers    *Sizers // nil → not tracked
}

// requestedPane is the pane that a request is for. If it is not ok, the request
// has been answered.
func requestedPane(w http.ResponseWriter, r *http.Request, cfg config.Config) (target config.Target, paneID string, ok bool) {
	paneID = r.PathValue("paneId")
	if !tmux.ValidatePaneID(paneID) {
		writeJSONError(w, http.StatusBadRequest, "invalid pane id")
		return target, paneID, false
	}
	target, ok = cfg.ResolveTarget(r.URL.Query().Get("target"))
	if !ok {
		writeJSONError(w, http.StatusNotFound, "unknown target")
	}
	return target, paneID, ok
}

// directedMode is the mode in which the hub's signed directive lets a request use
// the pane. If it is not ok, the request has been answered.
func directedMode(w http.ResponseWriter, r *http.Request, cfg config.Config, v *directive.Verifier, target config.Target, paneID string) (mode string, ok bool) {
	dir, err := v.Verify(r.Header.Get("X-AgentMon-Directive"), shared.PaneID(cfg.ServerID, target.Label, paneID), target.Label)
	if err != nil {
		log.Printf("ws: directive rejected (pane=%s target=%s): %v", paneID, target.Label, err)
		writeJSONError(w, http.StatusForbidden, "directive rejected")
		return "", false
	}
	return dir.Mode, true
}

func (h *PaneIO) Handler() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		target, paneID, ok := requestedPane(w, r, h.Cfg)
		if !ok {
			return
		}
		mode := r.URL.Query().Get("mode")
		if mode != "ro" && mode != "rw" {
			writeJSONError(w, http.StatusBadRequest, "mode must be ro|rw")
			return
		}

		directed, ok := directedMode(w, r, h.Cfg, h.Verifier, target, paneID)
		if !ok {
			return
		}
		// The signed directive's mode is authoritative; the URL mode must agree.
		if directed != mode {
			log.Printf("ws: url mode %q != directive mode %q", mode, directed)
			writeJSONError(w, http.StatusForbidden, "mode mismatch")
			return
		}

		sessionID, ok, err := tmux.ResolvePaneSession(r.Context(), h.Run, target.SocketName, paneID)
		if err != nil {
			log.Printf("ws: resolve pane %s: %v", paneID, err)
			writeJSONError(w, http.StatusInternalServerError, "resolve failed")
			return
		}
		if !ok {
			writeJSONError(w, http.StatusNotFound, "pane not found")
			return
		}

		conn, err := wsUpgrader.Upgrade(w, r, nil)
		if err != nil {
			return // Upgrade already wrote the error
		}
		defer conn.Close()

		ctx, cancel := context.WithCancel(r.Context())
		defer cancel()

		if h.Tune != nil {
			h.Tune(ctx, target.SocketName, sessionID)
		}
		cc, err := h.NewClient(ctx, target.SocketName, sessionID, paneID)
		if err != nil {
			log.Printf("ws: control client: %v", err)
			return
		}
		defer cc.Close()

		// Gate the snapshot on attach completion: a byte written to the pane after
		// capture-pane runs but before the attach lands would be in NEITHER the
		// snapshot NOR the %output stream (lost → blank terminal until the next
		// output). After the handshake, post-capture bytes always stream.
		//
		// Accepted trade-off: a byte written between attach and the capture-pane
		// round-trip lands in BOTH the snapshot and the buffered %output, so it can
		// render twice on a chatty pane. The pre-gate code had this same duplication
		// mode whenever attach won the race, plus the loss mode; the gate removes
		// loss without adding anything new. A clean cutover needs the capture
		// serialized through the control stream — deliberately out of scope.
		select {
		case <-cc.AttachedChan():
		case <-cc.DoneChan():
			return // control client died before attaching
		case <-ctx.Done():
			return
		case <-time.After(attachWait):
		}

		// 1) scrollback bootstrap before any live output. Deadline so a stalled
		// client cannot block the handler on this pre-pump write.
		restore := r.URL.Query().Get("restore") == "1"
		if snap, err := h.Capture(ctx, target.SocketName, paneID, h.Cfg.ScrollbackLines, restore); err == nil && len(snap) > 0 {
			_ = conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			_ = conn.WriteMessage(websocket.BinaryMessage, snap)
		}

		// 2) sole writer: live output + keepalive pings.
		go writePump(ctx, cancel, conn, cc)

		// 3) reader: binary input (rw only) + JSON control (resize).
		sizing := false
		readPump(cancel, conn, cc, directed, func() {
			if h.Sizers != nil && !sizing {
				sizing = true
				h.Sizers.Add(target.Label, paneID)
			}
		})
		if sizing {
			h.Sizers.Remove(target.Label, paneID)
		}
	}
}

func writePump(ctx context.Context, cancel context.CancelFunc, conn *websocket.Conn, cc PaneConn) {
	// A writer-side exit (tmux gone, or an output/ping write error) must force
	// readPump's blocked ReadMessage to return so the handler's deferred
	// cc.Close()/conn.Close() actually run — a hung client would otherwise leak
	// the handler goroutine AND the live tmux control-mode subprocess. Close() is
	// the right primitive: gorilla documents it as safe to call concurrently with
	// all other methods (unlike SetReadDeadline, a read method we must not call
	// from this writer goroutine while readPump is in ReadMessage). It unblocks the
	// read with an error; the handler's own deferred conn.Close() is then a no-op.
	defer conn.Close()
	ping := time.NewTicker(pingPeriod)
	defer ping.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-cc.DoneChan():
			_ = conn.WriteControl(websocket.CloseMessage,
				websocket.FormatCloseMessage(websocket.CloseGoingAway, "tmux gone"),
				time.Now().Add(2*time.Second))
			cancel()
			return
		case b, ok := <-cc.OutputChan():
			if !ok {
				return
			}
			_ = conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if err := conn.WriteMessage(websocket.BinaryMessage, b); err != nil {
				cancel()
				return
			}
		case <-ping.C:
			_ = conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if err := conn.WriteControl(websocket.PingMessage, nil, time.Now().Add(5*time.Second)); err != nil {
				cancel()
				return
			}
		}
	}
}

func readPump(cancel context.CancelFunc, conn *websocket.Conn, cc PaneConn, mode string, resized func()) {
	conn.SetReadLimit(shared.MaxAppMessage)
	for {
		mt, data, err := conn.ReadMessage()
		if err != nil {
			cancel()
			return
		}
		switch mt {
		case websocket.BinaryMessage:
			if mode != "rw" {
				continue // mechanical read-only: drop input
			}
			if err := cc.SendInput(data); err != nil {
				cancel()
				return
			}
		case websocket.TextMessage:
			var f shared.ResizeFrame
			if json.Unmarshal(data, &f) == nil && f.Type == shared.FrameResize {
				if err := cc.Resize(f.Cols, f.Rows); err == nil {
					resized()
				}
			}
		}
	}
}
