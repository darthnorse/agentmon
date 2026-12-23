package shared

import "time"

const (
	MaxUploadBytes = 50 << 20
	UploadTimeout  = 5 * time.Minute
)

// UploadResponse is the 201 body of the agent's POST /uploads and the hub's
// POST /api/v1/servers/{id}/uploads. Path is absolute on the agent's host.
type UploadResponse struct {
	Path string `json:"path"`
	Size int64  `json:"size"`
}
