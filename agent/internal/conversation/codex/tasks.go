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

// listTasks is called when a turn has ended. Codex leaves the commands that
// still run in the background, unless the user stopped the turn.
func (r *run) listTasks(turn string) {
	if turn == r.stopped {
		return
	}
	var tasks []conversation.Task
	for id, c := range r.commands {
		if c.turn == turn && c.process != "" {
			tasks = append(tasks, conversation.Task{
				ID: id, Kind: "shell", Title: c.text, Command: c.text, Started: c.started.UnixMilli(), State: conversation.TaskRunning,
			})
		}
	}
	slices.SortFunc(tasks, func(a, b conversation.Task) int { return cmp.Compare(a.Started, b.Started) })
	for _, t := range tasks {
		r.c.PutTask(t)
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
	r.mu.Unlock()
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
