package conversation_test

import (
	"io/fs"
	"os"
	"regexp"
	"testing"
)

var private = regexp.MustCompile(`\w@\w|/Users/|/home/|/root/|(?i:organization|apiKey)`)

func TestRecordingsArePublic(t *testing.T) {
	for _, secret := range []string{"dev@example.com", "/Users/dev", "/home/dev", "/root/x", "organizationUuid", "apiKeySource"} {
		if !private.MatchString(secret) {
			t.Errorf("%s is not found", secret)
		}
	}
	files := 0
	testdata := os.DirFS("testdata")
	err := fs.WalkDir(testdata, ".", func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		files++
		data, err := fs.ReadFile(testdata, path)
		if found := private.Find(data); found != nil {
			t.Errorf("%s contains %q", path, found)
		}
		return err
	})
	if err != nil || files == 0 {
		t.Errorf("read %d files: %v", files, err)
	}
}
