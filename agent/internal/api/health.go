package api

import (
	"encoding/json"
	"net/http"

	"agentmon/shared"
)

// HealthHandler reports liveness. tmuxAvailable is resolved once at startup
// (passed in) rather than per request. found gives the programs for conversations
// that this host has. Healthz is intentionally unauthenticated.
func HealthHandler(serverID, version string, tmuxAvailable bool, found func() []string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		programs := found()
		_ = json.NewEncoder(w).Encode(struct {
			shared.AgentHealth
			ServerID      string `json:"serverId"`
			TmuxAvailable bool   `json:"tmuxAvailable"`
		}{shared.AgentHealth{OK: true, Version: version, Conversations: &programs}, serverID, tmuxAvailable})
	}
}
