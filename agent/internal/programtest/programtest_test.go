package programtest

import (
	"os/exec"
	"path/filepath"
	"strconv"
	"sync"
	"testing"
)

func TestAProgramRunsWhileOthersStart(t *testing.T) {
	folder := t.TempDir()
	var tests sync.WaitGroup
	for i := range 8 {
		tests.Go(func() {
			for j := range 20 {
				path := filepath.Join(folder, strconv.Itoa(i)+"-"+strconv.Itoa(j))
				Write(t, path, "#!/bin/sh\n")
				if err := exec.Command(path).Run(); err != nil {
					t.Error(err)
				}
			}
		})
	}
	tests.Wait()
}
