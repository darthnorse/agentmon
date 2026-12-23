package api

import (
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"time"

	"agentmon/shared"
)

// UploadHandler serves POST /uploads?name=<original name> with the raw file as
// the body.
func UploadHandler(save func(name string, body io.Reader) (path string, size int64, err error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// The server-wide ReadTimeout is too short for a large file on a slow link.
		if err := http.NewResponseController(w).SetReadDeadline(time.Now().Add(shared.UploadTimeout)); err != nil {
			log.Printf("upload: extend read deadline: %v", err)
		}
		path, size, err := save(r.URL.Query().Get("name"), http.MaxBytesReader(w, r.Body, shared.MaxUploadBytes))
		if err != nil {
			var tooLarge *http.MaxBytesError
			if errors.As(err, &tooLarge) {
				writeJSONError(w, http.StatusRequestEntityTooLarge, shared.UploadTooLargeMessage)
				return
			}
			log.Printf("upload: %v", err)
			writeJSONError(w, http.StatusInternalServerError, "upload failed")
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusCreated)
		_ = json.NewEncoder(w).Encode(shared.UploadResponse{Path: path, Size: size})
	}
}
