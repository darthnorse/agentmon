package conversation

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// shellWithProfile is the named shell for a user with this profile, in which
// $HOME/programs has a claude.
func shellWithProfile(t *testing.T, name, profile string) (shell, home string) {
	t.Helper()
	path, err := exec.LookPath(name)
	if err != nil {
		t.Skip(name + " is not installed")
	}
	home = t.TempDir()
	write := func(name, text string) string {
		path := filepath.Join(home, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(text), 0o755); err != nil {
			t.Fatal(err)
		}
		return path
	}
	write("programs/claude", "#!/bin/sh\n")
	write(".bash_profile", profile)
	write(".zprofile", profile)
	return write("shell", fmt.Sprintf("#!/bin/sh\nexport HOME='%s' PATH=/usr/bin:/bin\nexec '%s' \"$@\"\n", home, path)), home
}

func TestFind(t *testing.T) {
	t.Parallel()
	// The host itself may have both programs in one of the usual folders.
	const onPath = "PATH=/nowhere:$HOME/programs\n"
	for _, shell := range []string{"bash", "zsh"} {
		for name, c := range map[string]struct {
			profile string
			want    []string
		}{
			"a greeting":                     {onPath + "echo codex; printf 'Welcome to claude and codex'", []string{"claude"}},
			"nothing":                        {"PATH=/nowhere", []string{}},
			"only an alias":                  {"PATH=/nowhere; alias claude=$HOME/programs/claude; codex() { :; }", []string{}},
			"a file that cannot run":         {onPath + "echo >$HOME/programs/codex", []string{"claude"}},
			"a relative folder":              {"cd $HOME/programs; PATH=programs:.", []string{}},
			"tmux started outside of tmux":   {onPath + `[ "$TMUX" = none ] || exit 1`, []string{"claude"}},
			"something left with its output": {onPath + "/bin/sleep 600 & echo $! >$HOME/pid", []string{"claude"}},
		} {
			t.Run(shell+"/"+name, func(t *testing.T) {
				t.Parallel()
				path, home := shellWithProfile(t, shell, c.profile)
				if got := Find(context.Background(), path); got == nil || !slices.Equal(got, c.want) {
					t.Errorf("found %#v, want %#v", got, c.want)
				}
				checkEnded(t, filepath.Join(home, "pid"))
			})
		}
	}
}

func TestFindEndsAShellThatHangs(t *testing.T) {
	t.Parallel()
	for _, shell := range []string{"bash", "zsh"} {
		t.Run(shell, func(t *testing.T) {
			t.Parallel()
			path, home := shellWithProfile(t, shell,
				"trap '' TERM HUP; echo $$ >$HOME/pid; sleep 600 & echo $! >>$HOME/pid; sh -c 'echo $$ >>$HOME/pid; sleep 600'")
			began := time.Now()
			if got := Find(context.Background(), path); len(got) != 0 {
				t.Errorf("found %v", got)
			}
			if took := time.Since(began).Round(time.Second); took < 10*time.Second || took > 12*time.Second {
				t.Errorf("it took %s", took)
			}
			if n := checkEnded(t, filepath.Join(home, "pid")); n != 3 {
				t.Errorf("the profile started %d processes", n)
			}
		})
	}
}

// checkEnded waits for the processes whose ids are in a file.
func checkEnded(t *testing.T, file string) (n int) {
	t.Helper()
	ids, _ := os.ReadFile(file)
	for _, text := range strings.Fields(string(ids)) {
		pid, err := strconv.Atoi(text)
		if err != nil {
			t.Fatal(err)
		}
		for deadline := time.Now().Add(5 * time.Second); syscall.Kill(pid, 0) == nil; time.Sleep(5 * time.Millisecond) {
			if time.Now().After(deadline) {
				syscall.Kill(pid, syscall.SIGKILL)
				t.Fatalf("process %d still runs", pid)
			}
		}
		n++
	}
	return n
}
