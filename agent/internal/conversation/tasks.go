package conversation

import (
	"errors"
	"io"
	"os"
	"slices"
	"syscall"
	"unicode/utf8"
)

const (
	TaskRunning = "running"
	TaskDone    = "done"
	TaskFailed  = "failed"
	TaskStopped = "stopped"
)

const (
	keptTasks   = 50 // that have ended
	shownOutput = 64 << 10
)

// Shown to the user as they are.
var (
	ErrNoOutput = errors.New("There is no output to show.")
	errNoTask   = errors.New("This task is not running.")
)

// PutTask adds a background task, or replaces the one with its id.
func (c *Conversation) PutTask(task Task) {
	c.Update(func(s *State) {
		s.Tasks = slices.Clone(s.Tasks)
		if i := slices.IndexFunc(s.Tasks, func(t Task) bool { return t.ID == task.ID }); i >= 0 {
			s.Tasks[i] = task
		} else {
			s.Tasks = append(s.Tasks, task)
		}
		s.Tasks = latestTasks(s.Tasks)
	})
}

func (c *Conversation) Task(id string) (task Task, listed bool) {
	for _, t := range c.State().Tasks {
		if t.ID == id {
			return t, true
		}
	}
	return Task{}, false
}

func (c *Conversation) tasksRun() bool {
	return slices.ContainsFunc(c.State().Tasks, func(t Task) bool { return t.State == TaskRunning })
}

// endTasks is called with c.mu held.
func (c *Conversation) endTasks() {
	tasks := slices.Clone(c.state.Tasks)
	for i, t := range tasks {
		if t.State == TaskRunning {
			tasks[i].State, tasks[i].Ended = TaskStopped, c.now().UnixMilli()
		}
	}
	c.state.Tasks = latestTasks(tasks)
}

func latestTasks(tasks []Task) []Task {
	for {
		oldest, ended := 0, 0
		for i, t := range tasks {
			if t.State == TaskRunning {
				continue
			}
			if ended++; ended == 1 || t.Ended < tasks[oldest].Ended {
				oldest = i
			}
		}
		if ended <= keptTasks {
			return tasks
		}
		tasks = slices.Delete(tasks, oldest, oldest+1)
	}
}

// OutputEnd is as much of the end of an output as is shown.
func OutputEnd(output string) string {
	start := max(0, len(output)-shownOutput)
	for start > 0 && start < len(output) && !utf8.RuneStart(output[start]) {
		start++
	}
	return output[start:]
}

// ReadOutputEnd is OutputEnd for a file, which may be growing.
func ReadOutputEnd(path string) (string, error) {
	// Without the flag, opening a named pipe would wait for a writer.
	file, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return "", ErrNoOutput
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return "", ErrNoOutput
	}
	const limit = shownOutput + 1 // one more, so that OutputEnd knows of the cut
	data, err := io.ReadAll(io.NewSectionReader(file, max(0, info.Size()-limit), limit))
	if err != nil {
		return "", ErrNoOutput
	}
	return OutputEnd(string(data)), nil
}
