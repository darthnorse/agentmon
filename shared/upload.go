package shared

import (
	"fmt"
	"time"
)

const (
	maxUploadMB    = 50
	MaxUploadBytes = maxUploadMB << 20
	UploadTimeout  = 5 * time.Minute
)

var UploadTooLargeMessage = fmt.Sprintf("file is larger than %d MB", maxUploadMB)

// UploadResponse is the 201 body of the agent's POST /uploads and the hub's
// POST /api/v1/servers/{id}/uploads. Path is absolute on the agent's host.
type UploadResponse struct {
	Path string `json:"path"`
	Size int64  `json:"size"`
}
