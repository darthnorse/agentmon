package api

import (
	"errors"
	"log"
	"net"
	"net/http"
	"time"

	"agentmon/hubd/internal/authn"
	"agentmon/hubd/internal/authz"
	"agentmon/hubd/internal/registry"
	"agentmon/shared"
)

const maxUploadName = 255

// ServerUploadHandler handles POST /api/v1/servers/{id}/uploads?name=: it streams
// the raw body to the agent, which stores it on the host and returns the path.
// It needs no permission of its own: terminal.write already lets the principal
// create files on the host.
func (d Deps) ServerUploadHandler() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		resource := "server:" + id
		p, ok := d.authorizeOr403(w, r, authz.TerminalWrite, resource)
		if !ok {
			return
		}
		name := r.URL.Query().Get("name")
		if len(name) > maxUploadName {
			writeJSONError(w, http.StatusBadRequest, "file name is too long")
			return
		}
		if r.ContentLength > shared.MaxUploadBytes {
			writeUploadTooLarge(w)
			return
		}
		srv, found, err := d.Reg.Get(r.Context(), id)
		if err != nil {
			writeJSONError(w, http.StatusInternalServerError, "internal error")
			return
		}
		if !found {
			writeJSONError(w, http.StatusNotFound, "unknown server")
			return
		}

		// The server-wide ReadTimeout is too short for a large file on a slow link.
		if err := http.NewResponseController(w).SetReadDeadline(time.Now().Add(shared.UploadTimeout)); err != nil {
			log.Printf("upload: extend read deadline: %v", err)
		}
		out, err := d.Agent.Upload(r.Context(), srv, name, r.ContentLength, http.MaxBytesReader(w, r.Body, shared.MaxUploadBytes))
		if err != nil {
			var tooLarge *http.MaxBytesError
			var netErr net.Error
			switch {
			case errors.As(err, &tooLarge), errors.Is(err, registry.ErrUploadTooLarge):
				writeUploadTooLarge(w)
			case errors.Is(err, registry.ErrUploadUnsupported):
				writeJSONError(w, http.StatusNotImplemented, "Update the agent on this server to send files")
			case errors.As(err, &netErr) && netErr.Timeout():
				log.Printf("upload: agent %s: %v", id, err)
				writeJSONError(w, http.StatusGatewayTimeout, "the upload timed out")
			default:
				log.Printf("upload: agent %s: %v", id, err)
				writeJSONError(w, http.StatusBadGateway, "agent unavailable")
			}
			return
		}
		d.Audit.FileUpload(r.Context(), p.ID, resource, name, out.Size, authn.ClientIP(r, d.TrustForwardedProto), r.UserAgent())
		writeJSON(w, http.StatusCreated, out)
	}
}

func writeUploadTooLarge(w http.ResponseWriter) {
	writeJSONError(w, http.StatusRequestEntityTooLarge, shared.UploadTooLargeMessage)
}
