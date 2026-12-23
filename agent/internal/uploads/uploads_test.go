package uploads

import (
	"errors"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"testing/iotest"
	"time"
)

var now = time.Date(2026, 12, 22, 15, 30, 12, 0, time.UTC)

func testStore(t *testing.T) Store {
	return Store{Dir: filepath.Join(t.TempDir(), "agentmon", "uploads"), Now: func() time.Time { return now }}
}

func TestSaveNames(t *testing.T) {
	for original, want := range map[string]string{
		"shot.png":                        "shot.png",
		"My photo 📷.png":                  "My-photo-.png",
		"../../etc/passwd":                "passwd",
		`C:\x\a.txt`:                      "a.txt",
		".bashrc":                         "bashrc",
		"..":                              "file",
		"dir/":                            "file",
		"-rf":                             "-rf",
		"a\nb.txt":                        "a-b.txt",
		"":                                "file",
		strings.Repeat("x", 296) + ".png": strings.Repeat("x", 76) + ".png",
	} {
		s := testStore(t)
		path, _, err := s.Save(original, strings.NewReader("x"))
		if err != nil {
			t.Fatalf("%q: %v", original, err)
		}
		if filepath.Dir(path) != s.Dir {
			t.Errorf("%q: saved outside the uploads folder: %s", original, path)
		}
		re := regexp.MustCompile(`^agentmon-20261222-153012-[0-9]+-` + regexp.QuoteMeta(want) + `$`)
		if !re.MatchString(filepath.Base(path)) {
			t.Errorf("%q: name = %s, want suffix %s", original, filepath.Base(path), want)
		}
	}
}

func TestSavePermissions(t *testing.T) {
	s := testStore(t)
	path, size, err := s.Save("a.txt", strings.NewReader("hello"))
	if err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(path)
	if err != nil || string(got) != "hello" || size != 5 {
		t.Fatalf("content %q, size %d, err %v", got, size, err)
	}
	for p, want := range map[string]os.FileMode{s.Dir: 0o700, path: 0o600} {
		fi, err := os.Stat(p)
		if err != nil {
			t.Fatal(err)
		}
		if fi.Mode().Perm() != want {
			t.Errorf("%s mode = %o, want %o", p, fi.Mode().Perm(), want)
		}
	}
}

func TestSaveFailureLeavesNothing(t *testing.T) {
	s := testStore(t)
	boom := errors.New("connection lost")
	_, _, err := s.Save("a.txt", io.MultiReader(strings.NewReader("half"), iotest.ErrReader(boom)))
	if !errors.Is(err, boom) {
		t.Fatalf("err = %v, want %v", err, boom)
	}
	left, _ := os.ReadDir(s.Dir)
	if len(left) != 0 {
		t.Fatalf("left behind: %v", left)
	}
}

func TestSaveRemovesOldFiles(t *testing.T) {
	s := testStore(t)
	old, _, err := s.Save("old.txt", strings.NewReader("x"))
	if err != nil {
		t.Fatal(err)
	}
	recent, _, err := s.Save("recent.txt", strings.NewReader("x"))
	if err != nil {
		t.Fatal(err)
	}
	notOurs := filepath.Join(s.Dir, "keep.txt")
	sub := filepath.Join(s.Dir, "agentmon-dir")
	if err := os.MkdirAll(sub, 0o700); err != nil {
		t.Fatal(err)
	}
	for p, age := range map[string]time.Duration{old: 15 * 24 * time.Hour, notOurs: 15 * 24 * time.Hour, recent: 13 * 24 * time.Hour} {
		if err := os.WriteFile(p, nil, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, now.Add(-age), now.Add(-age)); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Chtimes(sub, now.Add(-30*24*time.Hour), now.Add(-30*24*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if _, _, err := s.Save("a.txt", strings.NewReader("x")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(old); !os.IsNotExist(err) {
		t.Errorf("15-day-old file still there (err %v)", err)
	}
	for _, p := range []string{recent, notOurs, sub} {
		if _, err := os.Stat(p); err != nil {
			t.Errorf("%s was removed: %v", p, err)
		}
	}
}
