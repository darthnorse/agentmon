package main

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"
)

type thread struct {
	*program
	id string
}

// openThread starts Codex with a thread, a new one if id is empty.
func openThread(t *testing.T, home, id string) thread {
	t.Helper()
	p := start(t, home, "codex", "app-server")
	p.write(`{"id":1,"method":"initialize","params":{"clientInfo":{"name":"test","version":"1"}}}`)
	p.write(`{"method":"initialized"}`)
	if id == "" {
		p.write(`{"id":2,"method":"thread/start","params":{"cwd":"/work"}}`)
	} else {
		p.write(fmt.Sprintf(`{"id":2,"method":"thread/resume","params":{"threadId":%q}}`, id))
	}
	c := thread{program: p}
	c.id = fmt.Sprint(c.answerTo(2)["thread"].(message)["id"])
	return c
}

func (c *thread) next() message {
	c.t.Helper()
	line, err := c.out.ReadBytes('\n')
	if err != nil {
		c.t.Fatalf("%v\n%s", err, c.errors.String())
	}
	var m message
	if err := json.Unmarshal(line, &m); err != nil {
		c.t.Fatalf("%v: %s", err, line)
	}
	return m
}

func (c *thread) answerTo(id float64) message {
	c.t.Helper()
	for {
		if m := c.next(); m["id"] == id && m["method"] == nil {
			if m["error"] != nil {
				return m["error"].(message)
			}
			return m["result"].(message)
		}
	}
}

// untilMethod returns what there was up to the first message of a method, each
// as its method with the type of its item.
func (c *thread) untilMethod(method string) (kinds []string, params message) {
	c.t.Helper()
	for {
		m := c.next()
		if m["method"] == nil {
			continue
		}
		params, _ = m["params"].(message)
		kind := fmt.Sprint(m["method"])
		if item, _ := params["item"].(message); item != nil {
			kind += " " + fmt.Sprint(item["type"])
		}
		kinds = append(kinds, kind)
		if m["method"] == method {
			return kinds, params
		}
	}
}

// begin starts a turn and returns its id.
func (c *thread) begin(clientID, text string) string {
	c.t.Helper()
	c.write(fmt.Sprintf(`{"id":3,"method":"turn/start","params":{"threadId":%q,"clientUserMessageId":%q,"input":[{"type":"text","text":%q}]}}`, c.id, clientID, text))
	return fmt.Sprint(c.answerTo(3)["turn"].(message)["id"])
}

func TestCodexAnswersAndKeepsAHistory(t *testing.T) {
	home := t.TempDir()
	c := openThread(t, home, "")
	id := c.begin("m1", `say "hi" $thread`)
	kinds, params := c.untilMethod("turn/completed")
	want := []string{
		"thread/status/changed", "turn/started", "item/started userMessage", "item/completed userMessage", "item/started agentMessage",
		"item/agentMessage/delta", "item/agentMessage/delta", "item/completed agentMessage", "thread/status/changed", "turn/completed",
	}
	if turn := params["turn"].(message); !slices.Equal(kinds, want) || turn["id"] != id || turn["status"] != "completed" {
		t.Errorf("got %q and %v", kinds, turn)
	}
	if log := read(t, filepath.Join(home, "log", "work")); strings.Count(log, "\n") != 4 || !strings.Contains(log, `"clientUserMessageId":"m1"`) {
		t.Errorf("logged %s", log)
	}
	c.in.Close()
	if err := c.cmd.Wait(); err != nil {
		t.Error(err)
	}

	c = openThread(t, home, c.id)
	c.write(`{"id":4,"method":"thread/items/list","params":{"sortDirection":"asc"}}`)
	items := c.answerTo(4)["data"].([]any)
	first, second := items[0].(message)["item"].(message), items[1].(message)["item"].(message)
	if len(items) != 2 || first["clientId"] != "m1" || second["text"] != `You wrote: say "hi" $thread` {
		t.Errorf("items %v", items)
	}
	c.write(`{"id":5,"method":"thread/turns/list","params":{"sortDirection":"asc"}}`)
	if turns := c.answerTo(5)["data"].([]any); len(turns) != 1 || turns[0].(message)["status"] != "completed" {
		t.Errorf("turns %v", turns)
	}
	c.begin("m2", "steps")
	c.untilMethod("turn/completed")
	c.write(`{"id":6,"method":"thread/items/list","params":{"sortDirection":"asc","cursor":"3"}}`)
	if page := c.answerTo(6); page["nextCursor"] != "6" {
		t.Errorf("page %v", page)
	}
}

func TestCodexTakesMessagesWhileItWorks(t *testing.T) {
	c := openThread(t, t.TempDir(), "")
	steer := func(id int, turn, text string) {
		c.write(fmt.Sprintf(`{"id":%d,"method":"turn/steer","params":{"threadId":%q,"expectedTurnId":%q,"clientUserMessageId":"m%d","input":[{"type":"text","text":%q}]}}`, id, c.id, turn, id, text))
	}
	steer(10, "t1", "too early")
	if err := c.answerTo(10); err["message"] != "no active turn to steer" {
		t.Errorf("answered %v", err)
	}
	turn := c.begin("m1", "questions")
	c.untilMethod("item/started") // the user's own
	steer(11, turn, "Blue")
	if answer := c.answerTo(11); answer["turnId"] != turn {
		t.Errorf("answered %v", answer)
	}
	kinds, _ := c.untilMethod("turn/completed")
	if n := len(kinds); n < 4 || kinds[n-3] != "item/completed agentMessage" || !slices.Contains(kinds, "item/completed userMessage") {
		t.Errorf("got %q", kinds)
	}
}

func TestCodexAsksWithItsOwnIDs(t *testing.T) {
	c := openThread(t, t.TempDir(), "")
	for i, decision := range []string{"accept", "decline"} {
		c.begin("m1", "command")
		c.untilMethod("item/commandExecution/requestApproval")
		c.write(fmt.Sprintf(`{"id":%d,"result":{"decision":%q}}`, i, decision))
		if _, params := c.untilMethod("serverRequest/resolved"); params["requestId"] != float64(i) {
			t.Errorf("resolved %v", params)
		}
		_, params := c.untilMethod("item/completed")
		if status := params["item"].(message)["status"]; status != map[string]string{"accept": "completed", "decline": "declined"}[decision] {
			t.Errorf("after %s the command is %v", decision, status)
		}
		c.untilMethod("turn/completed")
	}
}

func TestAnInterruptOfCodexLeavesItsCommand(t *testing.T) {
	c := openThread(t, t.TempDir(), "")
	turn := c.begin("m1", "runs")
	c.untilMethod("item/started")
	_, params := c.untilMethod("item/started")
	process := params["item"].(message)["processId"]
	c.write(fmt.Sprintf(`{"id":4,"method":"turn/interrupt","params":{"threadId":%q,"turnId":%q}}`, c.id, turn))
	kinds, params := c.untilMethod("turn/completed")
	if status := params["turn"].(message)["status"]; status != "interrupted" || slices.Contains(kinds, "item/completed commandExecution") {
		t.Errorf("%v after %q", status, kinds)
	}
	c.write(fmt.Sprintf(`{"id":5,"method":"thread/backgroundTerminals/terminate","params":{"threadId":%q,"processId":%q}}`, c.id, process))
	if answer := c.answerTo(5); answer["terminated"] != true {
		t.Errorf("answered %v", answer)
	}
	if _, params := c.untilMethod("item/completed"); params["item"].(message)["status"] != "failed" {
		t.Errorf("completed %v", params)
	}
}

func TestCodexEndsAtOnceWhenTerminated(t *testing.T) {
	c := openThread(t, t.TempDir(), "")
	c.begin("m1", "runs")
	c.untilMethod("item/started")
	c.untilMethod("item/started")
	begun := time.Now()
	c.cmd.Process.Signal(syscall.SIGTERM)
	c.cmd.Wait()
	if code := c.cmd.ProcessState.ExitCode(); code != 0 || time.Since(begun) > 3*time.Second {
		t.Errorf("exit code %d after %v", code, time.Since(begun))
	}
}

func TestCodexKnowsNoThreadWithoutAMessage(t *testing.T) {
	home := t.TempDir()
	c := openThread(t, home, "")
	p := start(t, home, "codex", "app-server")
	p.write(fmt.Sprintf(`{"id":2,"method":"thread/resume","params":{"threadId":%q}}`, c.id))
	c = thread{program: p, id: c.id}
	if err := c.answerTo(2); err["message"] != "no rollout found for thread id "+c.id {
		t.Errorf("answered %v", err)
	}
}

func TestCodexReportsChangedSettings(t *testing.T) {
	c := openThread(t, t.TempDir(), "")
	c.write(fmt.Sprintf(`{"id":3,"method":"turn/start","params":{"threadId":%q,"model":"codex-small","approvalPolicy":"never","sandboxPolicy":{"type":"dangerFullAccess"},"input":[]}}`, c.id))
	_, params := c.untilMethod("thread/settings/updated")
	now := params["threadSettings"].(message)
	if now["model"] != "codex-small" || now["approvalPolicy"] != "never" || now["sandboxPolicy"].(message)["type"] != "dangerFullAccess" {
		t.Errorf("settings %v", now)
	}
}
