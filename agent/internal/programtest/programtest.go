// Package programtest writes the programs that tests run.
package programtest

import (
	"os"
	"syscall"
	"testing"
)

// Write writes a program that can be run at once. Without the lock, a process
// that another test starts meanwhile could inherit the open file, and Linux does
// not run a file that is open for writing.
func Write(t *testing.T, path, text string) {
	t.Helper()
	syscall.ForkLock.RLock()
	err := os.WriteFile(path, []byte(text), 0o755)
	syscall.ForkLock.RUnlock()
	if err != nil {
		t.Fatal(err)
	}
}
