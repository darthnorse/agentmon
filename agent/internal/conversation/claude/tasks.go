package claude

import (
	"cmp"
	"encoding/json"
	"time"

	"agentmon/agent/internal/conversation"
)

// tasks is what Claude says about background tasks in other messages than those
// about the task.
type tasks struct {
	commands map[string]string // of shells, by tool call
	outputs  map[string]string // files, by task
}

type listedTask struct {
	ID      string `json:"task_id"`
	Type    string `json:"task_type"`
	Title   string `json:"description"`
	Started int64  `json:"start_time"`
}

var taskStates = map[string]string{
	"completed": conversation.TaskDone,
	"failed":    conversation.TaskFailed,
	"killed":    conversation.TaskStopped,
}

// followTasks is also given what helpers say, as they start tasks too.
func (r *run) followTasks(m message) {
	switch {
	case m.Type == "assistant":
		for _, b := range m.Message.Content {
			if b.Name == "Bash" || b.Name == "Monitor" {
				r.commands[b.ID] = b.Input.Command
			}
		}
	case m.Type == "user":
		var d struct {
			Task   string `json:"backgroundTaskId"`
			Output string `json:"backgroundOutputPath"`
		}
		json.Unmarshal(m.Detail, &d)
		for _, b := range m.Message.Content {
			// The details of other tools, such as those of an MCP server, are
			// not Claude's own words and could name any file.
			if _, isShell := r.commands[b.ToolUseID]; isShell && d.Output != "" {
				r.outputs[d.Task] = d.Output
			}
		}
	case m.Subtype == "background_tasks_changed":
		for _, t := range m.Tasks {
			r.listed(t)
		}
	case m.TaskID != "":
		if t, listed := r.c.Task(m.TaskID); listed {
			r.taskChanged(t, m)
		}
	}
}

// listed is called with every running task whenever the list changes. A helper
// that has ended runs again, under the same id, when it is sent a message.
func (r *run) listed(t listedTask) {
	if known, _ := r.c.Task(t.ID); known.State == conversation.TaskRunning {
		return
	}
	kind := "helper"
	if t.Type == "local_bash" {
		kind = "shell"
	}
	r.c.PutTask(conversation.Task{ID: t.ID, Kind: kind, Title: t.Title, Started: orNow(t.Started), State: conversation.TaskRunning})
}

func (r *run) taskChanged(t conversation.Task, m message) {
	switch m.Subtype {
	case "task_started":
		t.Command = r.commands[m.ToolUseID]
	case "task_progress":
		t.Activity = m.Description
	case "task_updated":
		state, ended := taskStates[m.Patch.Status]
		if !ended {
			return
		}
		t.State, t.Ended, t.Activity = state, orNow(m.Patch.Ended), ""
	case "task_notification":
		if t.Kind == "shell" {
			r.outputs[t.ID] = cmp.Or(m.OutputFile, r.outputs[t.ID])
			return
		}
		if t.State == conversation.TaskStopped {
			return // the summary is only its title
		}
		t.Activity = m.Summary
	}
	r.c.PutTask(t)
}

// orNow is for older versions of Claude, which do not give every time.
func orNow(ms int64) int64 { return cmp.Or(ms, time.Now().UnixMilli()) }

func (r *run) stopTask(id string, patience time.Duration) error {
	return r.change(patience, map[string]any{"subtype": "stop_task", "task_id": id}, func(json.RawMessage) {})
}

func (r *run) output(id string) (string, error) {
	r.mu.Lock()
	path := r.outputs[id]
	r.mu.Unlock()
	return conversation.ReadOutputEnd(path)
}
