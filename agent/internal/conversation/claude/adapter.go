// Package claude speaks to Claude Code through its stream-json format.
package claude

import (
	"bufio"
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"

	"agentmon/agent/internal/conversation"
)

// Shown to the user as they are.
var (
	errNotRunning = errors.New("Claude is not running.")
	errNotReading = errors.New("Claude did not take the message.")
)

type adapter struct {
	c        *conversation.Conversation
	command  string
	patience time.Duration // for Claude to take a message, to confirm a change, and to end
	root     bool

	run     *run   // nil unless the last start succeeded
	created string // id of the conversation that began here, if one did
}

// New returns an adapter that runs command, the name or path of Claude Code.
func New(c *conversation.Conversation, command string) conversation.Adapter {
	return &adapter{c: c, command: command, patience: 5 * time.Second, root: os.Geteuid() == 0}
}

func (a *adapter) Start(s conversation.Start) error {
	a.run = nil
	if s.ID == "" {
		s.ID = conversation.NewID()
		a.created = s.ID
	}
	items, folder, err := history(claudeHome(), s.ID)
	s.Folder, s.Mode = cmp.Or(folder, s.Folder), usual(s.Mode)
	modes := availableModes(settingsFiles(claudeHome(), s.Folder, managedSettings()))
	// Also when it fails: these are what the next start is given.
	a.c.Update(func(state *conversation.State) {
		state.ID, state.Folder, state.Model, state.Mode = s.ID, s.Folder, s.Model, s.Mode
		state.Modes = offered(modes, s.Mode)
	})
	stored := err == nil
	switch {
	case stored:
		a.c.Restore(items)
	case !errors.Is(err, fs.ErrNotExist):
		return err
	case s.ID != a.created:
		return fmt.Errorf("Claude has no conversation %s on this host", s.ID)
	}
	r, err := a.start(s, stored)
	if err != nil {
		return err
	}
	r.modes = modes
	a.run = r
	a.c.SetStatus(conversation.StatusIdle)
	go r.listen()
	r.initialize(a.patience)
	return nil
}

func (a *adapter) Send(id, text string) error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.send(id, text, a.patience)
}

func (a *adapter) Stop() error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.stop(a.patience)
}

func (a *adapter) Answer(id string, answer conversation.Answer) error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.answer(id, answer, a.patience)
}

func (a *adapter) SetModel(value string) error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.setModel(value, a.patience)
}

func (a *adapter) SetMode(value string) error {
	if a.run == nil {
		return errNotRunning
	}
	return a.run.setMode(value, a.patience)
}

func (a *adapter) Close() {
	if a.run != nil {
		a.run.close(a.patience)
	}
}

// run is one process, from its start to its end.
type run struct {
	c      *conversation.Conversation
	cmd    *exec.Cmd
	stdin  *os.File
	stdout *io.PipeReader
	stderr tail
	exited chan error
	gone   chan struct{} // closed once it says nothing more to the conversation

	mu      sync.Mutex
	unread  map[string]string         // texts of the user's messages, by id
	asked   map[string]request        // what waits for the user, by item id
	sent    map[string]func(response) // our requests that Claude has not answered
	turn    string                    // the status when nothing waits
	modes   []string
	model   string // as Claude last named it
	closing bool
	replies
}

func (a *adapter) start(s conversation.Start, stored bool) (*run, error) {
	args := []string{
		"-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
		"--include-partial-messages", "--permission-prompt-tool", "stdio", "--replay-user-messages",
		"--allow-dangerously-skip-permissions", // permits changing to that mode, and does not start in it
	}
	if stored {
		args = append(args, "--resume", s.ID)
	} else {
		args = append(args, "--session-id", s.ID)
	}
	if s.Mode != "" {
		args = append(args, "--permission-mode", s.Mode)
	}
	if s.Model != "" {
		args = append(args, "--model", s.Model)
	}

	in, stdin, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	defer in.Close()
	stdout, out := io.Pipe()
	r := &run{
		c: a.c, cmd: exec.Command(a.command, args...), stdin: stdin, stdout: stdout,
		exited: make(chan error, 1), gone: make(chan struct{}),
		unread: map[string]string{}, asked: map[string]request{}, sent: map[string]func(response){},
		turn: conversation.StatusIdle, replies: newReplies(a.c.Put),
	}
	r.cmd.Dir = s.Folder
	r.cmd.Env = slices.DeleteFunc(r.cmd.Environ(), func(variable string) bool {
		name, _, _ := strings.Cut(variable, "=")
		return slices.Contains([]string{"TMUX", "TMUX_PANE", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"}, name)
	})
	if a.root {
		// Without it Claude refuses to start as root with the flag above.
		r.cmd.Env = append(r.cmd.Env, "IS_SANDBOX=1")
	}
	r.cmd.Stdin, r.cmd.Stdout, r.cmd.Stderr = in, out, &r.stderr
	r.cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	// Something that Claude left running may keep its output open.
	r.cmd.WaitDelay = time.Second
	if err := r.cmd.Start(); err != nil {
		stdin.Close()
		return nil, err
	}
	go func() {
		err := r.cmd.Wait()
		r.kill()
		r.exited <- err
		out.Close()
	}()
	return r, nil
}

// kill ends every process in Claude's group.
func (r *run) kill() { syscall.Kill(-r.cmd.Process.Pid, syscall.SIGKILL) }

// close asks Claude to end with SIGTERM, on which it also ends the commands it
// runs. They have process groups of their own, so killing Claude leaves them,
// and with only its input closed it goes on until they have finished.
func (r *run) close(patience time.Duration) {
	r.mu.Lock()
	r.closing = true
	r.mu.Unlock()
	r.stdin.Close()
	r.cmd.Process.Signal(syscall.SIGTERM)
	select {
	case <-r.gone:
	case <-time.After(patience):
		r.kill()
		<-r.gone
	}
}

func (r *run) send(id, text string, patience time.Duration) error {
	r.mu.Lock()
	r.unread[id] = text
	r.c.Put(conversation.Item{ID: id, Kind: "user", Text: text, Unread: true})
	r.mu.Unlock()
	err := r.write(patience, map[string]any{
		"type":               "user",
		"uuid":               id,
		"message":            map[string]any{"role": "user", "content": text},
		"parent_tool_use_id": nil,
	})
	if err != nil {
		r.c.Remove(id)
	}
	return err
}

func (r *run) interrupt(patience time.Duration) error {
	return r.write(patience, map[string]any{
		"type":       "control_request",
		"request_id": conversation.NewID(),
		"request":    map[string]any{"subtype": "interrupt"},
	})
}

func (r *run) write(patience time.Duration, message any) error {
	data, err := encode(message)
	if err != nil {
		return err
	}
	r.stdin.SetWriteDeadline(time.Now().Add(patience))
	_, err = r.stdin.Write(append(data, '\n'))
	if errors.Is(err, os.ErrDeadlineExceeded) {
		// Half of the message may be in the pipe, so no other can follow it.
		r.kill()
		return errNotReading
	}
	if err != nil {
		return errNotRunning
	}
	return nil
}

func (r *run) listen() {
	defer close(r.gone)
	lines := bufio.NewReader(r.stdout)
	for {
		line, err := lines.ReadBytes('\n')
		// An error is ignored: a field of an unexpected type stays empty while
		// the others are read, and what is not JSON gives an empty message.
		var m message
		json.Unmarshal(line, &m)
		r.unlessClosing(func() { r.handle(m) })
		if err != nil {
			break
		}
	}
	err := <-r.exited
	r.mu.Lock()
	r.steps.end(true)
	for item := range r.asked {
		r.c.Resolve(item, "cancelled")
	}
	clear(r.asked)
	r.mu.Unlock()
	r.unlessClosing(func() { r.ended(err) })
}

func (r *run) unlessClosing(do func()) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.closing {
		do()
	}
}

func (r *run) ended(err error) {
	reason := r.stderr.lastLine()
	if reason == "" && err != nil {
		reason = err.Error()
	}
	if reason == "" {
		reason = "it gave no reason"
	}
	r.notice(conversation.NewID(), fmt.Sprintf("Claude ended: %s", reason), "restart")
	r.c.Update(func(state *conversation.State) { state.EndedBecause = reason })
	r.c.SetStatus(conversation.StatusEnded)
}

// message is any message from Claude; Type and Subtype say which fields count.
type message struct {
	Type      string          `json:"type"`
	Subtype   string          `json:"subtype"`
	UUID      string          `json:"uuid"`
	Helper    string          `json:"parent_tool_use_id"` // set on what a helper says
	Message   reply           `json:"message"`
	Error     string          `json:"error"`
	Detail    json.RawMessage `json:"tool_use_result"`
	Event     event           `json:"event"`
	Command   string          `json:"command_uuid"`
	State     string          `json:"state"`
	ToolUseID string          `json:"tool_use_id"`
	Status    string          `json:"status"`
	IsError   bool            `json:"is_error"`
	Reason    string          `json:"terminal_reason"`
	Result    string          `json:"result"`
	Errors    []string        `json:"errors"`
	Mode      string          `json:"permissionMode"`
	Model     string          `json:"model"`
	RequestID string          `json:"request_id"`
	Request   request         `json:"request"`
	Response  response        `json:"response"`
}

type response struct {
	Subtype   string          `json:"subtype"`
	RequestID string          `json:"request_id"`
	Error     string          `json:"error"`
	Response  json.RawMessage `json:"response"`
}

type reply struct {
	ID      string  `json:"id"`
	Model   string  `json:"model"`
	Content []block `json:"content"`
}

type block struct {
	Type      string          `json:"type"`
	Text      string          `json:"text"`
	ID        string          `json:"id"`
	Name      string          `json:"name"`
	Input     input           `json:"input"`
	ToolUseID string          `json:"tool_use_id"`
	Content   json.RawMessage `json:"content"`
	IsError   bool            `json:"is_error"`
}

type event struct {
	Type    string `json:"type"`
	Message reply  `json:"message"`
	Block   block  `json:"content_block"`
	Delta   block  `json:"delta"`
}

func (r *run) handle(m message) {
	switch m.Type {
	case "control_request":
		r.asks(m.RequestID, m.Request)
	case "control_cancel_request":
		r.withdrawn(m.RequestID)
	case "control_response":
		if answered := r.sent[m.Response.RequestID]; answered != nil {
			delete(r.sent, m.Response.RequestID)
			answered(m.Response)
		}
	}
	if m.Helper != "" {
		return
	}
	switch m.Type {
	case "command_lifecycle":
		if text, unread := r.unread[m.Command]; unread && m.State == "started" {
			delete(r.unread, m.Command)
			r.c.Put(conversation.Item{ID: m.Command, Kind: "user", Text: text})
		}
	case "system":
		switch m.Subtype {
		case "init":
			r.inMode(m.Mode)
			r.withModel(m.Model)
			r.turn = conversation.StatusWorking
			r.showStatus()
		case "status":
			r.inMode(m.Mode)
		case "task_notification":
			r.steps.helperEnded(m.ToolUseID, m.Status != "completed")
		}
	case "stream_event":
		r.stream(m.Event)
	case "assistant":
		r.replied(m)
	case "user":
		for _, b := range m.Message.Content {
			if b.Type == "tool_result" {
				r.steps.result(b, m.Detail)
			}
		}
	case "result":
		r.turnEnded(m)
	}
}

func (r *run) stream(e event) {
	switch {
	case e.Type == "message_start":
		r.reply, r.texts, r.writing = e.Message.ID, 0, ""
	case e.Type == "content_block_start":
		r.writing = ""
	case e.Type == "content_block_delta" && e.Delta.Type == "text_delta":
		if r.writing != "" {
			r.c.Append(r.writing, e.Delta.Text)
			return
		}
		r.writing = r.nextText()
		r.steps.closeGroup()
		r.c.Put(conversation.Item{ID: r.writing, Kind: "text", Text: e.Delta.Text})
	}
}

// synthetic is the model of messages that Claude Code wrote itself.
const synthetic = "<synthetic>"

// replies turns what Claude says into items, live and from its history.
type replies struct {
	put     func(conversation.Item)
	steps   *steps
	reply   string // id of the reply being written
	texts   int    // how many it has so far
	writing string // id of the item that is being written
	failed  bool   // this turn has shown Claude's own error
}

func newReplies(put func(conversation.Item)) replies {
	return replies{put: put, steps: newSteps(put)}
}

func (r *replies) notice(id, text, offer string) {
	r.put(conversation.Item{ID: id, Kind: "notice", Text: text, Offer: offer})
}

// replied gets each part of a reply once it is complete, whether or not it was
// streamed before.
func (r *replies) replied(m message) {
	if m.Message.Model == synthetic {
		// The history keeps the output of a slash command without this id.
		m.Message.ID = m.UUID
	}
	for _, b := range m.Message.Content {
		switch {
		case b.Type == "tool_use" && (b.Name == questionTool || b.Name == planTool):
			r.steps.closeGroup()
		case b.Type == "tool_use":
			r.steps.use(b)
		case b.Type == "text" && m.Error != "":
			r.failed = true
			r.notice(m.UUID, b.Text, "terminal")
		case b.Type == "text" && b.Text != "":
			if r.writing == "" {
				if r.reply != m.Message.ID {
					r.reply, r.texts = m.Message.ID, 0
				}
				r.writing = r.nextText()
				r.steps.closeGroup()
			}
			r.put(conversation.Item{ID: r.writing, Kind: "text", Text: b.Text})
			r.writing = ""
		}
	}
}

// nextText makes ids that can be made again from Claude's history.
func (r *replies) nextText() string {
	r.texts++
	if r.texts == 1 {
		return r.reply
	}
	return fmt.Sprintf("%s/%d", r.reply, r.texts)
}

func (r *run) turnEnded(m message) {
	r.steps.end(false)
	if m.Subtype == "error_during_execution" && strings.HasPrefix(m.Reason, "aborted_") {
		r.notice(m.UUID, "Stopped", "")
		r.turn = conversation.StatusIdle
	} else {
		if m.IsError && !r.failed {
			r.notice(m.UUID, cmp.Or(m.Result, strings.Join(m.Errors, "\n"), m.Subtype), "terminal")
		}
		r.turn = conversation.StatusDone
	}
	r.showStatus()
	r.writing, r.failed = "", false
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
