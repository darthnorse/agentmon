// Command agentmon-standin takes the place of Claude Code or Codex in tests and
// when trying the app. It is the program whose name it is run under, through a
// link or a copy.
//
// Everything it is sent is added to $STANDIN_LOG/<name of the folder>. A message
// that starts with the name of a recording plays that recording, except in a
// terminal, where each line is a message with the usual reply.
package main

import (
	"bufio"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"

	"agentmon/agent/internal/conversation"
	claudecode "agentmon/agent/internal/conversation/claude"
	"agentmon/agent/internal/conversation/testdata"
)

func main() {
	args := os.Args[1:]
	switch name := filepath.Base(os.Args[0]); {
	case name == "claude" && slices.Contains(args, "-p"):
		runClaude(args)
	case name == "codex" && slices.Contains(args, "app-server"):
		runCodex()
	case name == "claude":
		claudeInTerminal(args)
	case name == "codex":
		codexInTerminal(args)
	default:
		fail("run this as claude or codex")
	}
}

func fail(reason string) {
	fmt.Fprintln(os.Stderr, reason)
	os.Exit(1)
}

// eachLine reads what the program is sent until there is no more, and logs it.
func eachLine(do func(line []byte)) {
	input := bufio.NewReader(os.Stdin)
	for {
		line, err := input.ReadBytes('\n')
		if err != nil {
			return
		}
		if folder := os.Getenv("STANDIN_LOG"); folder != "" {
			os.MkdirAll(folder, 0o755)
			appendTo(filepath.Join(folder, filepath.Base(workingFolder())), line)
		}
		do(line[:len(line)-1])
	}
}

func appendTo(path string, data []byte) {
	file, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		fail(err.Error())
	}
	defer file.Close()
	if _, err := file.Write(data); err != nil {
		fail(err.Error())
	}
}

func workingFolder() string {
	folder, err := os.Getwd()
	if err == nil {
		folder, err = filepath.EvalSymlinks(folder)
	}
	if err != nil {
		fail(err.Error())
	}
	return folder
}

type message = map[string]any

// line is one line of a recording: a message to write, a kind of message to
// wait for, a shell command to run, one to leave in the background, a pause in
// milliseconds, or an end with its error output.
type line struct {
	Out        json.RawMessage `json:"out"`
	In         string          `json:"in"`
	Run        string          `json:"run"`
	Background *task           `json:"background"`
	Wait       int             `json:"wait"`
	Exit       *int            `json:"exit"`
	Error      string          `json:"error"`
}

// task has an id that is the process id for Codex, which needs nothing else but
// the command. One with a report is a helper.
type task struct {
	ID      string `json:"id"`
	Call    string `json:"call"`
	Title   string `json:"title"`
	Command string `json:"command"`
	Report  string `json:"report"`

	started time.Time
	cmd     *exec.Cmd
}

func kill(cmd *exec.Cmd) { syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }

// recording finds the one that a message asks for, or else the usual reply.
func recording(program, text string) string {
	name, _, _ := strings.Cut(strings.TrimSpace(text), " ")
	data, err := fs.ReadFile(testdata.Recordings, program+"/"+name+".ndjson")
	if err != nil {
		data, err = fs.ReadFile(testdata.Recordings, program+"/reply.ndjson")
	}
	if err != nil {
		fail(err.Error())
	}
	return string(data)
}

// commands runs one command at a time. Each has a process group of its own, as
// with the real programs, so ending this one's group does not end it.
type commands struct {
	mu      sync.Mutex
	current *exec.Cmd
}

func (c *commands) run(ctx context.Context, command string) {
	cmd := exec.Command("sh", "-c", command)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	c.mu.Lock()
	if err := cmd.Start(); err != nil {
		fail(err.Error())
	}
	c.current = cmd
	c.mu.Unlock()
	defer context.AfterFunc(ctx, c.kill)()
	cmd.Wait()
	c.mu.Lock()
	c.current = nil
	c.mu.Unlock()
}

func (c *commands) kill() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.current != nil {
		kill(c.current)
	}
}

// player is what a program does for the lines of a recording.
type player struct {
	arrived    <-chan string
	run        func(context.Context, string)
	background func(task)
	out        func(message)
	exit       func(code int)
}

// play stops when ctx ends, and returns Claude's word for what that cut off.
// The names in values are filled in, inside JSON strings.
func (p player) play(ctx context.Context, recording string, values map[string]string) (aborted string) {
	var pairs []string
	// Longest first, or $model would be read as $mode and an l.
	for _, name := range slices.SortedFunc(maps.Keys(values), func(a, b string) int { return len(b) - len(a) }) {
		quoted, _ := json.Marshal(values[name])
		pairs = append(pairs, "$"+name, string(quoted[1:len(quoted)-1]))
	}
	fill := strings.NewReplacer(pairs...)
	for text := range strings.Lines(recording) {
		aborted = "aborted_streaming"
		var l line
		if err := json.Unmarshal([]byte(fill.Replace(text)), &l); err != nil {
			fail(err.Error() + ": " + text)
		}
		switch {
		case l.Out != nil:
			var m message
			json.Unmarshal(l.Out, &m)
			p.out(m)
		case l.Run != "":
			aborted = "aborted_tools"
			p.run(ctx, l.Run)
		case l.Background != nil:
			p.background(*l.Background)
		case l.In != "":
			aborted = "aborted_tools"
			for waiting := true; waiting; {
				select {
				case kind := <-p.arrived:
					waiting = kind != l.In
				case <-ctx.Done():
					waiting = false
				}
			}
		case l.Exit != nil:
			fmt.Fprintln(os.Stderr, l.Error)
			p.exit(*l.Exit)
		default:
			select {
			case <-time.After(time.Duration(l.Wait) * time.Millisecond):
			case <-ctx.Done():
			}
		}
		if ctx.Err() != nil {
			return aborted
		}
	}
	return ""
}

type claude struct {
	session string
	folder  string
	replay  bool
	history string // path
	parent  any    // uuid of the last record in the history
	run     commands

	mu      sync.Mutex
	model   string
	mode    string
	effort  string
	request string          // the last request id it was sent
	asked   map[string]bool // its own requests that wait for an answer
	input   any             // of the tool that was allowed last
	unsafe  bool            // may skip all checks
	tasks   []task          // that run in the background
	stop    context.CancelFunc
}

type userMessage struct{ id, text string }

func newClaude(args []string) *claude {
	c := &claude{
		folder: workingFolder(), session: value(args, "--session-id"), replay: slices.Contains(args, "--replay-user-messages"),
		model: value(args, "--model"), mode: value(args, "--permission-mode"), asked: map[string]bool{},
		unsafe: slices.Contains(args, "--allow-dangerously-skip-permissions"),
	}
	if c.model == "" {
		c.model = "claude-standin"
	}
	if c.mode == "" {
		c.mode = "default"
	}
	c.effort = cmp.Or(value(args, "--effort"), "high")
	c.openHistory(value(args, "--resume"))
	return c
}

func runClaude(args []string) {
	c := newClaude(args)
	_, err := os.Stat(c.history)
	switch resume := value(args, "--resume"); {
	case resume != "" && err != nil:
		fail("No conversation found with session ID: " + resume)
	case resume == "" && err == nil:
		fail("Error: Session ID " + c.session + " is already in use.")
	}

	terminated := make(chan os.Signal, 1)
	signal.Notify(terminated, syscall.SIGTERM)
	go func() {
		<-terminated
		c.run.kill()
		c.exit(143)
	}()

	said := make(chan userMessage, 100)
	arrived := make(chan string, 100)
	finished := make(chan struct{})
	go func() {
		defer close(finished)
		for m := range said {
			c.turn(m, arrived)
		}
	}()
	eachLine(func(line []byte) {
		var m struct {
			Type     string `json:"type"`
			UUID     string `json:"uuid"`
			ID       string `json:"request_id"`
			Request  message
			Message  struct{ Content any }
			Response struct {
				ID       string `json:"request_id"`
				Response struct {
					Input   any       `json:"updatedInput"`
					Updated []message `json:"updatedPermissions"`
				}
			}
		}
		if err := json.Unmarshal(line, &m); err != nil {
			fail("not a message: " + err.Error())
		}
		switch m.Type {
		case "user":
			if m.UUID == "" {
				m.UUID = conversation.NewID()
			}
			c.write(message{"type": "command_lifecycle", "command_uuid": m.UUID, "state": "queued"})
			said <- userMessage{id: m.UUID, text: textOf(m.Message.Content)}
		case "control_request":
			c.control(m.ID, m.Request)
		case "control_response":
			c.mu.Lock()
			c.request = m.Response.ID
			c.input = m.Response.Response.Input
			delete(c.asked, c.request)
			before := c.mode
			for _, update := range m.Response.Response.Updated {
				if update["type"] == "setMode" {
					c.setMode(fmt.Sprint(update["mode"]))
				}
			}
			mode := c.mode
			c.mu.Unlock()
			if mode != before {
				c.write(message{"type": "system", "subtype": "status", "status": nil, "permissionMode": mode})
			}
		}
		select {
		case arrived <- m.Type:
		default:
		}
	})
	close(said)
	<-finished
	c.exit(0)
}

// exit also ends the background tasks, as Claude does.
func (c *claude) exit(code int) {
	c.mu.Lock()
	for _, t := range c.tasks {
		kill(t.cmd)
	}
	os.Exit(code)
}

// resets is the same for a while, as with the real programs.
func resets(in time.Duration) time.Time { return time.Now().UTC().Add(in).Truncate(time.Hour) }

func value(args []string, name string) string {
	if i := slices.Index(args, name); i >= 0 && i+1 < len(args) {
		return args[i+1]
	}
	return ""
}

func textOf(content any) string {
	blocks, isList := content.([]any)
	if !isList {
		return fmt.Sprint(content)
	}
	var texts []string
	for _, block := range blocks {
		if block, _ := block.(message); block["type"] == "text" {
			texts = append(texts, fmt.Sprint(block["text"]))
		}
	}
	return strings.Join(texts, "\n")
}

func (c *claude) turn(m userMessage, arrived <-chan string) {
	ctx, stop := context.WithCancel(context.Background())
	defer stop()
	c.mu.Lock()
	c.stop = stop
	values := map[string]string{
		"session": c.session, "turn": conversation.NewID()[:8], "message": m.id, "request": c.request,
		"model": c.model, "mode": c.mode, "text": m.text, "outputs": c.outputs(),
	}
	c.mu.Unlock()

	said := message{"type": "user", "uuid": m.id, "message": message{"role": "user", "content": m.text}, "parent_tool_use_id": nil}
	c.write(message{"type": "command_lifecycle", "command_uuid": m.id, "state": "started"})
	if c.replay {
		said["isReplay"] = true
		c.write(said)
		delete(said, "isReplay")
	}
	c.keep(said)
	c.write(message{
		"type": "system", "subtype": "init", "cwd": c.folder, "model": values["model"], "permissionMode": values["mode"],
		"tools": []any{}, "slash_commands": []any{},
	})
	for len(arrived) > 0 {
		<-arrived
	}
	p := player{arrived: arrived, run: c.run.run, background: c.background, out: c.say, exit: c.exit}
	if aborted := p.play(ctx, recording("claude", m.text), values); aborted != "" {
		c.withdraw()
		c.say(message{
			"type": "user", "parent_tool_use_id": nil,
			"message": message{"role": "user", "content": []any{message{"type": "text", "text": "[Request interrupted by user]"}}},
		})
		c.write(message{"type": "result", "subtype": "error_during_execution", "is_error": true, "errors": []any{}, "terminal_reason": aborted})
	}
	c.write(message{"type": "command_lifecycle", "command_uuid": m.id, "state": "completed"})
}

func (c *claude) outputs() string { return filepath.Join(filepath.Dir(c.history), c.session, "tasks") }

func (c *claude) background(t task) {
	if err := os.MkdirAll(c.outputs(), 0o700); err != nil {
		fail(err.Error())
	}
	output, err := os.Create(filepath.Join(c.outputs(), t.ID+".output"))
	if err != nil {
		fail(err.Error())
	}
	defer output.Close()
	t.started = time.Now()
	t.cmd = exec.Command("sh", "-c", t.Command)
	t.cmd.Stdout = output
	t.cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	c.mu.Lock()
	if err := t.cmd.Start(); err != nil {
		fail(err.Error())
	}
	c.tasks = append(c.tasks, t)
	c.mu.Unlock()
	c.listTasks()
	c.write(message{
		"type": "system", "subtype": "task_started", "task_id": t.ID, "tool_use_id": t.Call, "description": t.Title,
		"is_backgrounded": true, "task_type": t.kind(),
	})
	go func() {
		t.cmd.Wait()
		c.ended(t, output.Name())
	}()
}

func (t task) kind() string {
	if t.Report != "" {
		return "local_agent"
	}
	return "local_bash"
}

func (c *claude) listTasks() {
	list := []any{}
	c.mu.Lock()
	for _, t := range c.tasks {
		list = append(list, message{"task_id": t.ID, "task_type": t.kind(), "description": t.Title, "start_time": t.started.UnixMilli()})
	}
	c.mu.Unlock()
	c.write(message{"type": "system", "subtype": "background_tasks_changed", "tasks": list})
}

func (c *claude) ended(t task, output string) {
	c.mu.Lock()
	c.tasks = slices.DeleteFunc(c.tasks, func(other task) bool { return other.ID == t.ID })
	c.mu.Unlock()
	code := t.cmd.ProcessState.ExitCode()
	status, summary := "completed", fmt.Sprintf("Background command %q completed (exit code 0)", t.Title)
	switch {
	case code > 0:
		status, summary = "failed", fmt.Sprintf("Background command %q failed with exit code %d", t.Title, code)
	case code < 0:
		status, summary = "killed", t.Title
	case t.Report != "":
		summary = t.Report
	}
	c.write(message{"type": "system", "subtype": "task_updated", "task_id": t.ID, "patch": message{"status": status, "end_time": time.Now().UnixMilli()}})
	if status == "killed" {
		status = "stopped"
	}
	c.say(message{
		"type": "system", "subtype": "task_notification", "task_id": t.ID, "tool_use_id": t.Call, "status": status,
		"output_file": output, "summary": summary, "duration_ms": time.Since(t.started).Milliseconds(),
	})
	c.listTasks()
}

func (c *claude) control(id string, request message) {
	response := message{"subtype": "success", "request_id": id}
	c.mu.Lock()
	c.request = id
	stop := c.stop
	switch request["subtype"] {
	case "initialize":
		response["response"] = message{
			"commands": []any{
				message{"name": "compact", "description": "Shorten the conversation", "argumentHint": "[instructions]"},
				message{"name": "review", "description": "Review the changes", "argumentHint": ""},
			},
			"models": []any{
				message{"value": "default", "displayName": "Default", "description": "The recommended model"},
				message{"value": "opus", "displayName": "Opus", "description": "For hard work"},
				message{"value": "haiku", "displayName": "Haiku", "description": "For quick answers"},
			},
			"account":                 message{"email": "someone@example.com", "organization": "Example"},
			"current_permission_mode": c.mode,
		}
	case "set_permission_mode":
		if err := c.setMode(fmt.Sprint(request["mode"])); err != nil {
			response["subtype"], response["error"] = "error", err.Error()
		} else {
			response["response"] = message{"mode": c.mode}
		}
	case "set_model":
		c.model = fmt.Sprint(request["model"])
	case "get_settings":
		effort := any(c.effort)
		if c.model == "haiku" {
			effort = nil // it has none
		}
		response["response"] = message{"effective": message{}, "sources": []any{}, "applied": message{"model": c.model, "effort": effort}}
	case "get_usage":
		if os.Getenv("STANDIN_NO_PLAN") != "" {
			response["response"] = message{"rate_limits_available": false, "rate_limits": nil}
			break
		}
		response["response"] = message{"rate_limits_available": true, "rate_limits": message{
			"five_hour": message{"utilization": 12.4, "resets_at": resets(3 * time.Hour).Format(time.RFC3339Nano)},
			"seven_day": message{"utilization": 61, "resets_at": resets(76 * time.Hour).Format(time.RFC3339Nano)},
		}}
	case "stop_task":
		i := slices.IndexFunc(c.tasks, func(t task) bool { return t.ID == request["task_id"] })
		if i < 0 {
			response["subtype"], response["error"] = "error", fmt.Sprintf("No task found with ID: %v", request["task_id"])
			break
		}
		response["response"] = message{}
		kill(c.tasks[i].cmd)
	case "interrupt":
		response["response"] = message{"still_queued": []any{}}
	default:
		response["subtype"], response["error"] = "error", fmt.Sprintf("Unknown request %v", request["subtype"])
	}
	c.mu.Unlock()
	c.write(message{"type": "control_response", "response": response})
	if request["subtype"] == "set_model" {
		c.write(message{"type": "user", "isReplay": true, "parent_tool_use_id": nil, "message": message{
			"role": "user", "content": fmt.Sprintf("<local-command-stdout>Set model to %v</local-command-stdout>", request["model"])}})
	}
	if request["subtype"] == "interrupt" && stop != nil {
		stop()
	}
}

// setMode is called with c.mu held.
func (c *claude) setMode(mode string) error {
	switch mode {
	case "manual":
		mode = "default"
	case "default", "acceptEdits", "plan", "auto", "dontAsk":
	case "bypassPermissions":
		if !c.unsafe {
			return errors.New("Cannot set permission mode to bypassPermissions because the session was not launched with --dangerously-skip-permissions")
		}
	default:
		return fmt.Errorf("Unknown permission mode %s", mode)
	}
	c.mode = mode
	return nil
}

// withdraw takes back the requests of a turn that was stopped.
func (c *claude) withdraw() {
	c.mu.Lock()
	asked := slices.Collect(maps.Keys(c.asked))
	clear(c.asked)
	c.mu.Unlock()
	for _, id := range asked {
		c.write(message{"type": "control_cancel_request", "request_id": id})
	}
}

// say writes a message and keeps it in the history if it belongs there. Claude
// stores the end of a task in the words that the model gets, and the output of
// a slash command as something other than a reply.
func (c *claude) say(m message) {
	if m["tool_use_result"] == "$answered" {
		c.mu.Lock()
		m["tool_use_result"] = c.input
		c.mu.Unlock()
	}
	c.write(m)
	if m["subtype"] == "task_notification" {
		c.keep(message{"type": "user", "uuid": conversation.NewID(), "message": message{"role": "user", "content": fmt.Sprintf(
			"<task-notification>\n<task-id>%v</task-id>\n<tool-use-id>%v</tool-use-id>\n<status>%v</status>\n<summary>%v</summary>\n</task-notification>",
			m["task_id"], m["tool_use_id"], m["status"], m["summary"])}})
	}
	if said, _ := m["message"].(message); said["model"] == "<synthetic>" && m["error"] == nil {
		c.keep(message{"type": "system", "subtype": "local_command", "uuid": m["uuid"],
			"content": "<local-command-stdout>" + textOf(said["content"]) + "</local-command-stdout>"})
		return
	}
	if (m["type"] == "assistant" || m["type"] == "user") && m["parent_tool_use_id"] == nil {
		c.keep(m)
	}
}

func (c *claude) write(m message) {
	kind := fmt.Sprint(m["type"])
	if !strings.HasPrefix(kind, "control_") {
		m["session_id"] = c.session
		if m["uuid"] == nil {
			m["uuid"] = conversation.NewID()
		}
	}
	data, err := json.Marshal(m)
	if err != nil {
		fail(err.Error())
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if kind == "control_request" {
		c.asked[fmt.Sprint(m["request_id"])] = true
	}
	os.Stdout.Write(append(data, '\n'))
}

var notInFolderNames = regexp.MustCompile(`[^a-zA-Z0-9]`)

// openHistory finds a conversation only from the folder it was started in, as
// Claude does.
func (c *claude) openHistory(resume string) {
	project := filepath.Join(claudecode.Home(), "projects", notInFolderNames.ReplaceAllString(c.folder, "-"))
	if resume != "" {
		c.session = resume
	} else if c.session == "" {
		c.session = conversation.NewID()
	}
	c.history = filepath.Join(project, c.session+".jsonl")
	if err := os.MkdirAll(project, 0o700); err != nil {
		fail(err.Error())
	}
	for _, record := range records(c.history) {
		c.parent = record["uuid"]
	}
}

// records are the lines of a history, none if there is no such file.
func records(path string) (out []message) {
	data, _ := os.ReadFile(path)
	for text := range strings.Lines(string(data)) {
		var record message
		json.Unmarshal([]byte(text), &record)
		out = append(out, record)
	}
	return out
}

// keep adds a message to the history, where some fields have other names.
func (c *claude) keep(m message) {
	c.mu.Lock()
	defer c.mu.Unlock()
	record := message{
		"type": m["type"], "message": m["message"], "uuid": m["uuid"], "parentUuid": c.parent, "isSidechain": false,
		"cwd": c.folder, "sessionId": c.session, "timestamp": time.Now().UTC().Format(time.RFC3339Nano),
	}
	if m["type"] == "system" {
		record["subtype"], record["content"] = m["subtype"], m["content"]
		delete(record, "message")
	}
	if detail := m["tool_use_result"]; detail != nil {
		record["toolUseResult"] = detail
	}
	if m["error"] != nil {
		record["error"], record["isApiErrorMessage"] = m["error"], true
	}
	c.parent = m["uuid"]
	data, err := json.Marshal(record)
	if err != nil {
		fail(err.Error())
	}
	appendTo(c.history, append(data, '\n'))
}
