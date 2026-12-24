package conversation

import (
	"bytes"
	"context"
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// Finder looks for claude and codex on this host.
type Finder struct {
	// Folders is called until it has succeeded once. It runs the user's profile,
	// which may start something that stays each time.
	Folders func() ([]string, error)

	folders []string
}

func (f *Finder) Find() ([]string, error) {
	if f.folders == nil {
		var err error
		if f.folders, err = f.Folders(); err != nil {
			return nil, err
		}
	}
	found := []string{}
	for _, name := range []string{"claude", "codex"} {
		for _, folder := range f.folders {
			if _, err := exec.LookPath(filepath.Join(folder, name)); err == nil {
				found = append(found, name)
				break
			}
		}
	}
	return found, nil
}

// SearchPath returns the folders in which a conversation finds programs in a
// pane with this shell. The shell is not asked for the programs themselves: it
// would also name aliases and functions, which a conversation cannot start.
func SearchPath(ctx context.Context, shell string) ([]string, error) {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	const mark = "agentmon found PATH="
	cmd := exec.CommandContext(ctx, shell, "-lic", `printf '\n%s\n' "`+mark+`$PATH"`)
	// As in a pane: some profiles start tmux when they are not in it.
	cmd.Env = append(cmd.Environ(), "TMUX=none")
	var out bytes.Buffer
	cmd.Stdout = &out
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	// Something that the profile left running may keep the output open.
	cmd.WaitDelay = time.Second
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	err := cmd.Wait()
	cmd.Cancel()

	for line := range strings.Lines(out.String()) {
		if path, ok := strings.CutPrefix(line, mark); ok {
			folders := []string{}
			for _, folder := range filepath.SplitList(strings.TrimSuffix(path, "\n")) {
				if filepath.IsAbs(folder) {
					folders = append(folders, folder)
				}
			}
			return folders, nil
		}
	}
	if ctx.Err() != nil {
		err = ctx.Err()
	}
	if err != nil {
		return nil, fmt.Errorf("%s: %w", shell, err)
	}
	return nil, fmt.Errorf("%s did not tell its PATH", shell)
}
