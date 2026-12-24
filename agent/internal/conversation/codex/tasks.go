package codex

import (
	"cmp"
	"encoding/json"
	"slices"
	"time"

	"agentmon/agent/internal/conversation"
)

type tasks struct {
	outputs  map[string]string // of commands that run and of tasks, by item
	stopping map[string]bool   // tasks that the user has ended, by item
}

// goesOn is called when Codex starts an item. It does not say that it has left
// a command in the background, but if it still waited for one, it would only
// start what belongs with it, at the same time.
func (r *run) goesOn() {
	now := time.Now()
	left := func(c command) bool { return now.Sub(c.started) > time.Second }
	runs := func(c command) bool { return left(c) && c.process != "" }
	r.listTasks(runs)
	for _, c := range r.commands {
		if left(c) && c.process == "" {
			go r.post(time.Second, listProcesses, r.ofThread(), func(result json.RawMessage, _ error) {
				r.learnProcesses(result)
				r.listTasks(runs)
			})
			return
		}
	}
}

const listProcesses = "thread/backgroundTerminals/list"

func (r *run) ofThread() map[string]any { return map[string]any{"threadId": r.thread} }

// learnProcesses is for commands that needed approval. Codex reports those as
// started without a process id, before it asks, and lists them once they run.
func (r *run) learnProcesses(result json.RawMessage) {
	var list struct {
		Data []struct {
			Item    string `json:"itemId"`
			Process string `json:"processId"`
		} `json:"data"`
	}
	json.Unmarshal(result, &list)
	for _, p := range list.Data {
		if c, runs := r.commands[p.Item]; runs {
			c.process = p.Process
			r.commands[p.Item] = c
		}
	}
}

func (r *run) findProcesses(patience time.Duration) error {
	return r.call(patience, patience, listProcesses, r.ofThread(), r.learnProcesses)
}

// listTasks lists the running commands that are left in the background. Those
// of a turn that the user stopped are about to end.
func (r *run) listTasks(left func(command) bool) {
	var ids []string
	for id, c := range r.commands {
		if _, listed := r.c.Task(id); !listed && c.turn != r.stopped && left(c) {
			ids = append(ids, id)
		}
	}
	slices.SortFunc(ids, func(a, b string) int { return r.commands[a].started.Compare(r.commands[b].started) })
	for _, id := range ids {
		c := r.commands[id]
		r.c.PutTask(conversation.Task{
			ID: id, Kind: "shell", Title: c.text, Command: c.text, Started: c.started.UnixMilli(), State: conversation.TaskRunning,
		})
	}
}

func (r *run) taskEnded(i item) {
	t, listed := r.c.Task(i.ID)
	if !listed {
		delete(r.outputs, i.ID)
		return
	}
	r.outputs[i.ID] = cmp.Or(conversation.OutputEnd(i.Output), r.outputs[i.ID])
	t.State, t.Ended = conversation.TaskDone, time.Now().UnixMilli()
	if i.Status == "failed" {
		t.State = conversation.TaskFailed
		if r.stopping[i.ID] {
			t.State = conversation.TaskStopped
		}
	}
	r.c.PutTask(t)
}

func (r *run) stopTask(id string, patience time.Duration) error {
	r.mu.Lock()
	process := r.commands[id].process
	r.stopping[id] = true
	r.mu.Unlock()
	if process == "" {
		if err := r.findProcesses(patience); err != nil {
			return err
		}
		r.mu.Lock()
		process = r.commands[id].process
		r.mu.Unlock()
	}
	return r.call(patience, patience, "thread/backgroundTerminals/terminate", map[string]any{"threadId": r.thread, "processId": process}, func(result json.RawMessage) {
		var answer struct {
			Terminated bool `json:"terminated"`
		}
		json.Unmarshal(result, &answer)
		r.stopping[id] = answer.Terminated
	})
}

func (r *run) output(id string) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.outputs[id]
}
