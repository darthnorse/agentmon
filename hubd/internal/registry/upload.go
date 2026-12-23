package registry

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"

	"agentmon/hubd/internal/db"
	"agentmon/shared"
)

var (
	ErrUploadUnsupported = errors.New("agent does not support uploads")
	ErrUploadTooLarge    = errors.New("upload too large")
)

// Upload streams body to the agent. size is -1 when unknown.
func (c *Client) Upload(ctx context.Context, srv db.Server, name string, size int64, body io.Reader) (shared.UploadResponse, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, srv.URL+"/uploads?name="+url.QueryEscape(name), body)
	if err != nil {
		return shared.UploadResponse{}, err
	}
	req.ContentLength = size
	req.Header.Set("Authorization", "Bearer "+srv.Bearer)

	uploader := &http.Client{Transport: c.HTTP.Transport, Timeout: shared.UploadTimeout}
	resp, err := uploader.Do(req)
	if err != nil {
		return shared.UploadResponse{}, fmt.Errorf("dial agent %s: %w", srv.ID, err)
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusCreated:
		var out shared.UploadResponse
		if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
			return shared.UploadResponse{}, fmt.Errorf("decode agent %s upload: %w", srv.ID, err)
		}
		return out, nil
	case http.StatusNotFound:
		return shared.UploadResponse{}, ErrUploadUnsupported
	case http.StatusRequestEntityTooLarge:
		return shared.UploadResponse{}, ErrUploadTooLarge
	default:
		return shared.UploadResponse{}, fmt.Errorf("agent %s upload returned %d", srv.ID, resp.StatusCode)
	}
}
