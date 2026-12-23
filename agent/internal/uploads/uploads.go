// Package uploads stores files sent to a host for its agent sessions to read.
package uploads

import (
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
	f, err := os.CreateTemp(s.Dir, s.Now().UTC().Format("20060102-150405")+"-*-"+safeName(name))
	if err != nil {
		return "", 0, err
	}
	size, err = io.Copy(f, body)
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		_ = os.Remove(f.Name())
		return "", 0, err
	}
	return f.Name(), size, nil
}

var generatedName = regexp.MustCompile(`^\d{8}-\d{6}-\d+-`)

func (s Store) removeOld() {
	entries, err := os.ReadDir(s.Dir)
	if err != nil {
		return
	}
	for _, e := range entries {
		if !generatedName.MatchString(e.Name()) {
			continue
		}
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
