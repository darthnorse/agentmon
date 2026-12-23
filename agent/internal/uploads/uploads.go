// Package uploads stores files sent to a host for its agent sessions to read.
package uploads

import (
	"crypto/rand"
	"encoding/hex"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const (
	maxAge     = 14 * 24 * time.Hour
	maxNameLen = 80
)

type Store struct {
	Dir string
	Now func() time.Time
}

// Save streams body into a new file and returns its absolute path. The caller's
// name only decorates the generated one, so it can never select a location.
func (s Store) Save(name string, body io.Reader) (path string, size int64, err error) {
	if err := os.MkdirAll(s.Dir, 0o700); err != nil {
		return "", 0, err
	}
	s.removeOld()

	// CreateTemp opens the file 0600.
	tmp, err := os.CreateTemp(s.Dir, ".incoming-*")
	if err != nil {
		return "", 0, err
	}
	defer os.Remove(tmp.Name())
	size, err = io.Copy(tmp, body)
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return "", 0, err
	}

	id := make([]byte, 4)
	if _, err := rand.Read(id); err != nil {
		return "", 0, err
	}
	path = filepath.Join(s.Dir, s.Now().UTC().Format("20060102-150405")+"-"+hex.EncodeToString(id)+"-"+safeName(name))
	return path, size, os.Rename(tmp.Name(), path)
}

func (s Store) removeOld() {
	entries, err := os.ReadDir(s.Dir)
	if err != nil {
		return
	}
	for _, e := range entries {
		if fi, err := e.Info(); err == nil && fi.Mode().IsRegular() && s.Now().Sub(fi.ModTime()) > maxAge {
			_ = os.Remove(filepath.Join(s.Dir, e.Name()))
		}
	}
}

var unsafeRun = regexp.MustCompile(`[^A-Za-z0-9._-]+`)

func safeName(name string) string {
	name = name[strings.LastIndexAny(name, `/\`)+1:]
	name = unsafeRun.ReplaceAllString(name, "-")
	name = name[max(0, len(name)-maxNameLen):]
	name = strings.TrimLeft(name, ".")
	if name == "" {
		return "file"
	}
	return name
}
