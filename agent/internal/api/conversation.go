package api

import (
	"log"
	"net/http"
	"time"

	"github.com/gorilla/websocket"

	"agentmon/agent/internal/config"
	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/directive"
)

const (
	appReadLimit = 1 << 20
	// The first message has the latest items with their outputs and diffs. The hub
	// takes as much from an agent.
	programReadLimit = 32 << 20
)

// ConversationHandler serves WS /panes/{paneId}/conversation, which relays the
// conversation in a pane without reading it. verifier must be the one that the
// terminals use, or a directive could be used once at each address.
func ConversationHandler(cfg config.Config, verifier *directive.Verifier, discover Discoverer) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		target, paneID, ok := requestedPane(w, r, cfg)
		if !ok {
			return
		}
		mode, ok := directedMode(w, r, cfg, verifier, target, paneID)
		if !ok {
			return
		}
		if mode != "rw" {
			writeJSONError(w, http.StatusForbidden, "mode mismatch")
			return
		}

		ctx, cancel := withTmuxTimeout(r)
		defer cancel()
		discovery, err := discover(ctx, discoverOpts(cfg, target))
		if err != nil {
			log.Printf("conversation: discovery failed (target=%q): %v", target.Label, err)
			writeJSONError(w, http.StatusInternalServerError, "discovery failed")
			return
		}
		mark, ok := discovery.Conversations[paneID]
		if !ok {
			writeJSONError(w, http.StatusNotFound, "this pane is not a conversation")
			return
		}
		program, err := conversation.Dial(ctx, mark.Socket)
		if err != nil {
			log.Printf("conversation: dial (target=%q pane=%q): %v", target.Label, paneID, err)
			writeJSONError(w, http.StatusBadGateway, "conversation unavailable")
			return
		}
		defer program.Close()
		app, err := wsUpgrader.Upgrade(w, r, nil)
		if err != nil {
			return // Upgrade already wrote the error
		}
		defer app.Close()
		relayConversation(app, program)
	}
}

// relayConversation returns once either side has closed, with both closed.
func relayConversation(app, program *websocket.Conn) {
	app.SetReadLimit(appReadLimit)
	program.SetReadLimit(programReadLimit)
	ended := make(chan struct{}, 2)
	pass := func(from, to *websocket.Conn) {
		defer func() { ended <- struct{}{} }()
		for {
			kind, data, err := from.ReadMessage()
			if err != nil {
				return
			}
			_ = to.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if err := to.WriteMessage(kind, data); err != nil {
				return
			}
		}
	}
	go pass(app, program)
	go pass(program, app)

	ping := time.NewTicker(pingPeriod)
	defer ping.Stop()
	for {
		select {
		case <-ended:
			app.Close()
			program.Close()
			<-ended
			return
		case <-ping.C:
			_ = app.WriteControl(websocket.PingMessage, nil, time.Now().Add(5*time.Second))
		}
	}
}
