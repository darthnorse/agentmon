package conversation

import (
	"bytes"
	"context"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// Find returns which of claude and codex a conversation would find in a pane
// with this shell. The shell only tells its PATH: asked for the programs, it
// would also name aliases and functions, which a conversation cannot start.
func Find(ctx context.Context, shell string) []string {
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
	found := []string{}
	if cmd.Start() != nil {
		return found
	}
	cmd.Wait()
	cmd.Cancel()

	var folders []string
	for line := range strings.Lines(out.String()) {
		if path, ok := strings.CutPrefix(line, mark); ok {
			folders = filepath.SplitList(strings.TrimSuffix(path, "\n"))
		}
	}
	for _, name := range []string{"claude", "codex"} {
		for _, folder := range folders {
			if !filepath.IsAbs(folder) {
				continue
			}
			if _, err := exec.LookPath(filepath.Join(folder, name)); err == nil {
				found = append(found, name)
				break
			}
		}
	}
	return found
}
