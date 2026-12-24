package conversation

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"slices"
	"strings"
	"syscall"
	"time"
)

// ErrNotRunning is in the error of Write when the program no longer reads. Why it
// ended may only be known a little later.
var ErrNotRunning = errors.New("is not running.")

// Process is a program that an adapter speaks to in lines of JSON.
type Process struct {
	Pid int // also of its group

	name   string
	cmd    *exec.Cmd
	stdin  *os.File
	stdout *io.PipeReader
	stderr tail
	exited chan error
}

// StartProcess runs a program in a process group of its own. The name is what
// the user reads in errors, and env is added to the environment.
func StartProcess(name, folder string, env []string, command string, args ...string) (*Process, error) {
	in, stdin, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	defer in.Close()
	stdout, out := io.Pipe()
	p := &Process{name: name, cmd: exec.Command(command, args...), stdin: stdin, stdout: stdout, exited: make(chan error, 1)}
	p.cmd.Dir = folder
	p.cmd.Env = append(slices.DeleteFunc(p.cmd.Environ(), func(variable string) bool {
		name, _, _ := strings.Cut(variable, "=")
		return slices.Contains([]string{"TMUX", "TMUX_PANE", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"}, name)
	}), env...)
	p.cmd.Stdin, p.cmd.Stdout, p.cmd.Stderr = in, out, &p.stderr
	p.cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	// Something that the program left running may keep its output open.
	p.cmd.WaitDelay = time.Second
	if err := p.cmd.Start(); err != nil {
		stdin.Close()
		if errors.Is(err, exec.ErrNotFound) {
			return nil, fmt.Errorf("%s was not found on this host", command)
		}
		return nil, err
	}
	p.Pid = p.cmd.Process.Pid
	go func() {
		err := p.cmd.Wait()
		p.Kill()
		p.exited <- err
		out.Close()
	}()
	return p, nil
}

// Kill ends every process in the program's group.
func (p *Process) Kill() { syscall.Kill(-p.Pid, syscall.SIGKILL) }

// Read gives do each line until the program has gone, and returns why it ended.
func (p *Process) Read(do func(line []byte)) (reason string) {
	lines := bufio.NewReader(p.stdout)
	for {
		line, err := lines.ReadBytes('\n')
		do(line)
		if err != nil {
			break
		}
	}
	err := <-p.exited
	if reason := p.stderr.lastLine(); reason != "" {
		return reason
	}
	if err != nil {
		return err.Error()
	}
	return "it gave no reason"
}

// Write sends one message. The text of an error is shown to the user.
func (p *Process) Write(patience time.Duration, message any) error {
	data, err := EncodeJSON(message)
	if err != nil {
		return err
	}
	p.stdin.SetWriteDeadline(time.Now().Add(patience))
	_, err = p.stdin.Write(append(data, '\n'))
	if errors.Is(err, os.ErrDeadlineExceeded) {
		// Half of the message may be in the pipe, so no other can follow it.
		p.Kill()
		return errors.New(p.name + " did not take the message.")
	}
	if err != nil {
		return fmt.Errorf("%s %w", p.name, ErrNotRunning)
	}
	return nil
}

// Close asks the program to end with SIGTERM, on which it also ends the
// commands it runs. They have process groups of their own, so killing the
// program leaves them, and with only its input closed Claude goes on until they
// have finished. It returns once gone is closed.
func (p *Process) Close(patience time.Duration, gone <-chan struct{}) {
	p.stdin.Close()
	p.cmd.Process.Signal(syscall.SIGTERM)
	select {
	case <-gone:
	case <-time.After(patience):
		p.Kill()
		<-gone
	}
}

// tail keeps the end of what is written to it.
type tail struct{ data []byte }

func (t *tail) Write(data []byte) (int, error) {
	t.data = append(t.data, data...)
	t.data = t.data[max(0, len(t.data)-4<<10):]
	return len(data), nil
}

func (t *tail) lastLine() string {
	text := strings.TrimSpace(string(t.data))
	return text[strings.LastIndex(text, "\n")+1:]
}
