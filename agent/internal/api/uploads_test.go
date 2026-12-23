package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"agentmon/shared"
)

func discardUpload(name string, body io.Reader) (string, int64, error) {
	n, err := io.Copy(io.Discard, body)
	return "/up/" + name, n, err
}

func postUpload(t *testing.T, save func(string, io.Reader) (string, int64, error), body io.Reader) *httptest.ResponseRecorder {
	t.Helper()
	rr := httptest.NewRecorder()
	UploadHandler(save)(rr, httptest.NewRequest(http.MethodPost, "/uploads?name=a%20b.png", body))
	return rr
}

func TestUploadHandlerReturnsPathAndSize(t *testing.T) {
	rr := postUpload(t, discardUpload, bytes.NewReader([]byte("12345")))
	var got shared.UploadResponse
	if err := json.Unmarshal(rr.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode %q: %v", rr.Body, err)
	}
	if rr.Code != http.StatusCreated || got != (shared.UploadResponse{Path: "/up/a b.png", Size: 5}) {
		t.Fatalf("code %d, body %+v", rr.Code, got)
	}
}

func TestUploadHandlerErrors(t *testing.T) {
	for _, tc := range []struct {
		name, want string
		code, size int
		save       func(string, io.Reader) (string, int64, error)
	}{
		{"at the limit", "", http.StatusCreated, shared.MaxUploadBytes, discardUpload},
		{"over the limit", "file is larger than 50 MB", http.StatusRequestEntityTooLarge, shared.MaxUploadBytes + 1, discardUpload},
		{"disk full", "upload failed", http.StatusInternalServerError, 1,
			func(string, io.Reader) (string, int64, error) { return "", 0, errors.New("no space left") }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			rr := postUpload(t, tc.save, bytes.NewReader(make([]byte, tc.size)))
			var body struct{ Error string }
			_ = json.Unmarshal(rr.Body.Bytes(), &body)
			if rr.Code != tc.code || body.Error != tc.want {
				t.Fatalf("code %d error %q, want %d %q", rr.Code, body.Error, tc.code, tc.want)
			}
		})
	}
}

func TestUploadOutlivesServerReadTimeout(t *testing.T) {
	srv := httptest.NewUnstartedServer(RequireBearer("tok", UploadHandler(discardUpload)))
	srv.Config.ReadTimeout = 200 * time.Millisecond
	srv.Start()
	defer srv.Close()

	pr, pw := io.Pipe()
	go func() {
		for range 6 {
			_, _ = pw.Write([]byte("x"))
			time.Sleep(100 * time.Millisecond)
		}
		_ = pw.Close()
	}()
	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/uploads?name=slow", pr)
	req.Header.Set("Authorization", "Bearer tok")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("code %d, want 201", resp.StatusCode)
	}
}
