package main

import (
	"bufio"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"slices"
	"strconv"
	"sync"
	"syscall"
	"time"

	"agentmon/agent/internal/conversation"
)

// codex is one thread of codex app-server.
type codex struct {
	folder  string
	arrived chan string // methods, and "answer" for an answer to a request

	mu       sync.Mutex
	thread   string
	history  string  // path, of a file that is there once the thread has an item
	settings message // as the answer to thread/start names them
	turn     string  // id, empty when none runs
	stop     context.CancelFunc
	steered  []message          // user's items that the model has not seen
	asked    map[string]string  // item ids, by the id of a request that waits
	next     int                // id of the next request
	declined map[string]bool    // by item id
	running  map[string]process // by process id
	command  message            // item of the last command that started
}

type process struct {
	cmd    *exec.Cmd
	item   message
	thread string
}

func newCodex() *codex {
	return &codex{
		folder: workingFolder(), arrived: make(chan string, 100), asked: map[string]string{}, declined: map[string]bool{}, running: map[string]process{},
		settings: ownSettings(),
	}
}

func ownSettings() message {
	return message{"model": "codex-standin", "approvalPolicy": "on-request", "sandbox": message{"type": "workspaceWrite", "networkAccess": false}, "reasoningEffort": "medium"}
}

func runCodex() {
	c := newCodex()
	terminated := make(chan os.Signal, 1)
	signal.Notify(terminated, syscall.SIGTERM)
	go func() {
		<-terminated
		c.exit(0)
	}()
	eachLine(func(line []byte) {
		var m struct {
			ID     json.RawMessage
			Method string
			Params message
			Result message
		}
		if err := json.Unmarshal(line, &m); err != nil {
			fail("not a message: " + err.Error())
		}
		switch {
		case m.Method == "":
			c.answered(string(m.ID), m.Result)
		case m.ID != nil:
			result, err := c.request(m.Method, m.Params)
			if err != nil {
				c.write(message{"id": m.ID, "error": message{"code": -32600, "message": err.Error()}})
				return
			}
			c.write(message{"id": m.ID, "result": result})
			c.after(m.Method)
		}
		kind := cmp.Or(m.Method, "answer")
		select {
		case c.arrived <- kind:
		default:
		}
	})
	c.exit(0)
}

// exit also ends the commands, as Codex does, and no turn is finished first.
func (c *codex) exit(code int) {
	c.mu.Lock()
	for _, p := range c.running {
		kill(p.cmd)
	}
	os.Exit(code)
}

func (c *codex) write(m message) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.writeLocked(m)
}

func (c *codex) writeLocked(m message) {
	data, err := json.Marshal(m)
	if err != nil {
		fail(err.Error())
	}
	os.Stdout.Write(append(data, '\n'))
}

func (c *codex) notify(method string, params message) {
	c.write(message{"method": method, "params": params})
}

func (c *codex) request(method string, p message) (any, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	switch method {
	case "initialize":
		return message{"userAgent": "codex-standin", "codexHome": codexHome(), "platformFamily": "unix", "platformOs": "standin"}, nil
	case "model/list":
		return message{"nextCursor": nil, "data": []any{
			message{"id": "big", "model": "codex-big", "displayName": "Big", "description": "For hard work", "hidden": false, "isDefault": true, "supportedReasoningEfforts": efforts("low", "medium", "high", "ultra", "persistent")},
			message{"id": "small", "model": "codex-small", "displayName": "Small", "description": "For quick answers", "hidden": false, "isDefault": false, "supportedReasoningEfforts": efforts("low", "medium")},
			message{"id": "old", "model": "codex-old", "displayName": "Old", "description": "Not offered", "hidden": true, "isDefault": false},
		}}, nil
	case "account/rateLimits/read":
		if os.Getenv("STANDIN_NO_PLAN") != "" {
			return nil, errors.New("chatgpt authentication required to read rate limits")
		}
		return message{"rateLimits": message{"limitId": "codex", "planType": "standin-plan",
			"primary":   message{"usedPercent": 61, "windowDurationMins": 10080, "resetsAt": resets(76 * time.Hour).Unix()},
			"secondary": message{"usedPercent": 12, "windowDurationMins": 300, "resetsAt": resets(3 * time.Hour).Unix()},
		}}, nil
	case "skills/list":
		return message{"data": []any{message{"cwd": c.folder, "errors": []any{}, "skills": []any{
			message{"name": "review", "description": "Review the changes, in many words", "shortDescription": "Review the changes", "path": "/skills/review/SKILL.md", "scope": "user", "enabled": true},
			message{"name": "deploy", "description": "Deploy it", "path": "/skills/deploy/SKILL.md", "scope": "user", "enabled": true},
			message{"name": "off", "description": "Turned off", "path": "/skills/off/SKILL.md", "scope": "user", "enabled": false},
		}}}}, nil
	case "thread/start":
		c.settings = ownSettings()
		c.open(conversation.NewID())
		c.settle(p)
		return c.described(), nil
	case "thread/resume":
		c.open(fmt.Sprint(p["threadId"]))
		if _, err := os.Stat(c.history); err != nil {
			return nil, fmt.Errorf("no rollout found for thread id %s", c.thread)
		}
		c.settle(p)
		return c.described(), nil
	case "thread/turns/list":
		turns := []any{}
		for _, record := range c.stored("turn") {
			turn := record["turn"].(message)
			if turn["status"] == "inProgress" {
				turn["status"] = "interrupted" // the program ended in it
			}
			if i := slices.IndexFunc(turns, func(t any) bool { return t.(message)["id"] == turn["id"] }); i >= 0 {
				turns[i] = turn
			} else {
				turns = append(turns, turn)
			}
		}
		return page(turns, p)
	case "thread/items/list":
		items := []any{}
		for _, record := range c.stored("item") {
			items = append(items, record)
		}
		return page(items, p)
	case "turn/start":
		if c.turn != "" {
			return nil, fmt.Errorf("turn %s is still running", c.turn)
		}
		c.turn = conversation.NewID()
		c.settle(p)
		ctx, stop := context.WithCancel(context.Background())
		c.stop = stop
		said := userItem(p)
		go c.play(ctx, said)
		return message{"turn": turn(c.turn, "inProgress")}, nil
	case "turn/steer":
		if c.turn == "" {
			return nil, fmt.Errorf("no active turn to steer")
		}
		if p["expectedTurnId"] != c.turn {
			return nil, fmt.Errorf("expected active turn id `%v` but found `%s`", p["expectedTurnId"], c.turn)
		}
		c.steered = append(c.steered, userItem(p))
		return message{"turnId": c.turn}, nil
	case "turn/interrupt":
		if c.turn == "" || p["turnId"] != c.turn {
			return nil, fmt.Errorf("no active turn to interrupt")
		}
		return message{}, nil
	case "thread/backgroundTerminals/list":
		terminals := []any{}
		for id, running := range c.running {
			if running.thread == p["threadId"] {
				terminals = append(terminals, message{"itemId": running.item["id"], "processId": id, "command": running.item["command"], "cwd": c.folder})
			}
		}
		return message{"data": terminals, "nextCursor": nil}, nil
	case "thread/backgroundTerminals/terminate":
		running, found := c.running[fmt.Sprint(p["processId"])]
		if found = found && running.thread == p["threadId"]; found {
			kill(running.cmd)
		}
		return message{"terminated": found}, nil
	}
	return nil, fmt.Errorf("unknown request %s", method)
}

// open takes the settings that the thread was used with last.
func (c *codex) open(thread string) {
	c.thread, c.history = thread, filepath.Join(codexHome(), "standin", thread+".jsonl")
	for _, record := range c.stored("settings") {
		c.settings = record["settings"].(message)
	}
}

// after does what follows the answer to a request.
func (c *codex) after(method string) {
	switch method {
	case "initialize":
		c.notify("account/updated", message{"authMode": "chatgpt", "planType": "standin-plan"})
	case "turn/interrupt":
		c.mu.Lock()
		c.stop()
		c.mu.Unlock()
	}
}

func codexHome() string {
	return cmp.Or(os.Getenv("CODEX_HOME"), filepath.Join(os.Getenv("HOME"), ".codex"))
}

func efforts(levels ...string) (out []any) {
	for _, level := range levels {
		out = append(out, message{"reasoningEffort": level, "description": ""})
	}
	return out
}

func turn(id, status string) message {
	t := message{"id": id, "items": []any{}, "itemsView": "notLoaded", "status": status, "error": nil, "completedAt": nil}
	if status != "inProgress" {
		t["completedAt"] = time.Now().Unix()
	}
	return t
}

func userItem(p message) message {
	return message{"type": "userMessage", "id": conversation.NewID(), "clientId": p["clientUserMessageId"], "content": p["input"]}
}

// page takes a cursor that is the index of the first entry. Pages are small, so
// that tests need more than one.
func page(all []any, p message) (any, error) {
	if p["sortDirection"] != "asc" {
		return nil, fmt.Errorf("only ascending pages are supported")
	}
	first := 0
	if cursor, _ := p["cursor"].(string); cursor != "" {
		first, _ = strconv.Atoi(cursor)
	}
	last := min(len(all), first+3)
	answer := message{"data": all[first:last], "nextCursor": nil}
	if last < len(all) {
		answer["nextCursor"] = strconv.Itoa(last)
	}
	return answer, nil
}

// settle takes over the settings of a request. Which names they have depends on
// the request.
func (c *codex) settle(p message) {
	before, _ := json.Marshal(c.settings)
	c.settings = maps.Clone(c.settings)
	for _, name := range []string{"model", "approvalPolicy", "collaborationMode"} {
		if p[name] != nil {
			c.settings[name] = p[name]
		}
	}
	if effort := p["effort"]; effort != nil {
		c.settings["reasoningEffort"] = effort
	}
	if config, _ := p["config"].(message); config["model_reasoning_effort"] != nil {
		c.settings["reasoningEffort"] = config["model_reasoning_effort"]
	}
	if mode, _ := p["collaborationMode"].(message); mode != nil {
		c.settings["reasoningEffort"] = mode["settings"].(message)["reasoning_effort"]
	}
	if policy := p["sandboxPolicy"]; policy != nil {
		c.settings["sandbox"] = policy
	}
	if name, _ := p["sandbox"].(string); name != "" {
		kind := map[string]string{"read-only": "readOnly", "workspace-write": "workspaceWrite", "danger-full-access": "dangerFullAccess"}[name]
		c.settings["sandbox"] = message{"type": kind}
	}
	if after, _ := json.Marshal(c.settings); string(after) != string(before) && c.turn != "" {
		c.writeLocked(message{"method": "thread/settings/updated", "params": message{"threadId": c.thread, "threadSettings": message{
			"cwd": c.folder, "model": c.settings["model"], "approvalPolicy": c.settings["approvalPolicy"], "sandboxPolicy": c.settings["sandbox"],
			"collaborationMode": c.settings["collaborationMode"], "effort": c.settings["reasoningEffort"],
		}}})
	}
}

func (c *codex) described() message {
	answer := maps.Clone(c.settings)
	answer["cwd"] = c.folder
	answer["thread"] = message{"id": c.thread, "cwd": c.folder, "historyMode": "paginated", "status": message{"type": "idle"}, "turns": []any{}}
	return answer
}

// answered is for an answer to one of the requests in a recording.
func (c *codex) answered(id string, result message) {
	c.mu.Lock()
	defer c.mu.Unlock()
	item, waiting := c.asked[id]
	if !waiting {
		return
	}
	delete(c.asked, id)
	if decision := result["decision"]; decision != "accept" && decision != "acceptForSession" {
		c.declined[item] = true
	}
	c.resolved(id)
}

func (c *codex) resolved(id string) {
	c.writeLocked(message{"method": "serverRequest/resolved", "params": message{"threadId": c.thread, "requestId": json.RawMessage(id)}})
}

// play plays the recordings for a message and for those that steered the turn.
func (c *codex) play(ctx context.Context, said message) {
	c.mu.Lock()
	id := c.turn
	values := map[string]string{"thread": c.thread, "turn": id, "model": fmt.Sprint(c.settings["model"]), "process": strconv.Itoa(os.Getpid()) + id[:4]}
	c.mu.Unlock()
	for len(c.arrived) > 0 {
		<-c.arrived
	}
	c.notify("thread/status/changed", message{"threadId": c.thread, "status": message{"type": "active", "activeFlags": []any{}}})
	c.say(message{"method": "turn/started", "params": message{"threadId": c.thread, "turn": turn(id, "inProgress")}})
	p := player{
		arrived: c.arrived, background: c.background, out: c.say, exit: c.exit,
		run: func(ctx context.Context, command string) { c.run(ctx, values["process"], command) },
	}
	for i := 1; said != nil; i++ {
		c.user(said)
		values["text"], values["play"] = textOf(said["content"]), fmt.Sprintf("%s-%d", id[:8], i)
		p.play(ctx, recording("codex", values["text"]), values)
		if ctx.Err() != nil {
			break
		}
		said = c.steer()
	}
	c.over(ctx)
}

func (c *codex) steer() message {
	c.mu.Lock()
	defer c.mu.Unlock()
	if len(c.steered) == 0 {
		return nil
	}
	said := c.steered[0]
	c.steered = c.steered[1:]
	return said
}

func (c *codex) user(item message) {
	for _, method := range []string{"item/started", "item/completed"} {
		c.say(message{"method": method, "params": message{"threadId": c.thread, "turnId": c.turn, "item": item}})
	}
}

// over ends the turn, unless the recording did. An interrupted one takes its
// requests back, and drops what the model has not seen.
func (c *codex) over(ctx context.Context) {
	c.mu.Lock()
	id, status := c.turn, "completed"
	if ctx.Err() != nil {
		status = "interrupted"
		for _, request := range slices.Sorted(maps.Keys(c.asked)) {
			c.resolved(request)
		}
		clear(c.asked)
		c.steered = nil
	}
	c.mu.Unlock()
	if id != "" {
		c.notify("thread/status/changed", message{"threadId": c.thread, "status": message{"type": "idle"}})
		c.say(message{"method": "turn/completed", "params": message{"threadId": c.thread, "turn": turn(id, status)}})
	}
}

// run returns when the command has ended, or when the turn is interrupted, after
// which the command goes on.
func (c *codex) run(ctx context.Context, id, command string) {
	cmd := exec.Command("sh", "-c", command)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	c.mu.Lock()
	if err := cmd.Start(); err != nil {
		fail(err.Error())
	}
	item := maps.Clone(c.command)
	c.running[id] = process{cmd, item, c.thread}
	turn, thread := c.turn, c.thread
	c.mu.Unlock()
	ended := make(chan struct{})
	go func() {
		cmd.Wait()
		c.mu.Lock()
		delete(c.running, id)
		c.mu.Unlock()
		if ctx.Err() != nil {
			item["status"], item["exitCode"], item["processId"] = "failed", -1, id
			c.say(message{"method": "item/completed", "params": message{"threadId": thread, "turnId": turn, "item": item}})
		}
		close(ended)
	}()
	select {
	case <-ended:
	case <-ctx.Done():
	}
}

// background leaves a command running, whose item has just been started.
func (c *codex) background(t task) {
	cmd := exec.Command("sh", "-c", t.Command)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	output, err := cmd.StdoutPipe()
	if err != nil {
		fail(err.Error())
	}
	c.mu.Lock()
	if err := cmd.Start(); err != nil {
		fail(err.Error())
	}
	item := maps.Clone(c.command)
	c.running[t.ID] = process{cmd, item, c.thread}
	turn, thread := c.turn, c.thread
	c.mu.Unlock()
	go func() {
		all := ""
		for lines := bufio.NewReader(output); ; {
			line, err := lines.ReadString('\n')
			if err != nil {
				break
			}
			all += line
			c.notify("item/commandExecution/outputDelta", message{"threadId": thread, "turnId": turn, "itemId": item["id"], "delta": line})
		}
		cmd.Wait()
		c.mu.Lock()
		delete(c.running, t.ID)
		c.mu.Unlock()
		item["status"], item["exitCode"], item["aggregatedOutput"], item["processId"] = "completed", cmd.ProcessState.ExitCode(), all, t.ID
		if item["exitCode"] != 0 {
			item["status"] = "failed"
		}
		c.say(message{"method": "item/completed", "params": message{"threadId": thread, "turnId": turn, "item": item}})
	}()
}

// say writes a message of a recording, and keeps what belongs in the history.
func (c *codex) say(m message) {
	p, _ := m["params"].(message)
	item, _ := p["item"].(message)
	if item["id"] == "$steered" {
		if said := c.steer(); said != nil {
			c.user(said)
		}
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if _, isRequest := m["id"]; isRequest {
		m["id"] = c.next
		c.asked[strconv.Itoa(c.next)] = fmt.Sprint(p["itemId"])
		c.next++
	}
	if item["type"] == "commandExecution" && m["method"] == "item/started" {
		c.command = item
	}
	if item != nil && c.declined[fmt.Sprint(item["id"])] {
		item["status"], item["aggregatedOutput"], item["exitCode"] = "declined", nil, nil
	}
	ours := p["threadId"] == c.thread
	of, _ := p["turn"].(message)
	if ours && m["method"] == "turn/started" {
		c.turn = fmt.Sprint(of["id"])
	}
	if ours && m["method"] == "turn/completed" {
		c.turn = ""
	}
	c.writeLocked(m)
	switch {
	case !ours:
	case of != nil:
		c.keep(message{"turn": of})
	case m["method"] == "item/completed":
		c.keep(message{"turnId": p["turnId"], "item": item})
	}
}

// keep writes a file only once the thread has something to resume.
func (c *codex) keep(record message) {
	if err := os.MkdirAll(filepath.Dir(c.history), 0o700); err != nil {
		fail(err.Error())
	}
	for _, record := range []message{{"settings": c.settings}, record} {
		data, err := json.Marshal(record)
		if err != nil {
			fail(err.Error())
		}
		appendTo(c.history, append(data, '\n'))
	}
}

func (c *codex) stored(kind string) (out []message) {
	for _, record := range records(c.history) {
		if record[kind] != nil {
			out = append(out, record)
		}
	}
	return out
}
