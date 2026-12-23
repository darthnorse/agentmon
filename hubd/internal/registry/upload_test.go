package registry

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"agentmon/hubd/internal/db"
	"agentmon/shared"
)

func TestClientUploadSendsFile(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		if r.Method != http.MethodPost || r.URL.Path != "/uploads" || r.Header.Get("Authorization") != "Bearer tok" ||
			r.URL.Query().Get("name") != "a b&c.png" || string(body) != "hello" || r.ContentLength != 5 {
			t.Errorf("request: %s %s len=%d body=%q", r.Method, r.URL, r.ContentLength, body)
		}
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"path":"/up/x.png","size":5}`))
	}))
	defer ts.Close()
	got, err := NewClient(time.Second).Upload(context.Background(), db.Server{URL: ts.URL, Bearer: "tok"}, "a b&c.png", 5, strings.NewReader("hello"))
	if err != nil || got != (shared.UploadResponse{Path: "/up/x.png", Size: 5}) {
		t.Fatalf("got %+v, %v", got, err)
	}
}

func TestClientUploadMapsErrors(t *testing.T) {
	big := make([]byte, 20<<20)
	for status, want := range map[int]error{
		http.StatusNotFound:              ErrUploadUnsupported,
		http.StatusRequestEntityTooLarge: ErrUploadTooLarge,
	} {
		ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(status) }))
		for i := range 20 {
			_, err := NewClient(5*time.Second).Upload(context.Background(), db.Server{URL: ts.URL}, "x", int64(len(big)), bytes.NewReader(big))
			if !errors.Is(err, want) {
				t.Fatalf("status %d, attempt %d: err = %v, want %v", status, i, err, want)
			}
		}
		ts.Close()
	}
}

func TestClientUploadOutlivesClientTimeout(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(300 * time.Millisecond)
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"path":"/up/x","size":1}`))
	}))
	defer ts.Close()
	if _, err := NewClient(50*time.Millisecond).Upload(context.Background(), db.Server{URL: ts.URL}, "x", 1, strings.NewReader("x")); err != nil {
		t.Fatal(err)
	}
}
