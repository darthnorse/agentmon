package conversation_test

import (
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"
	"unicode/utf8"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

func TestTasksOfBothPrograms(t *testing.T) {
	for name, test := range map[string]func(*testing.T, program){
		"from start to end":   tasksFromStartToEnd,
		"stop one":            stopOneTask,
		"output":              outputOfTasks,
		"stop the turn":       stopLeavesTasks,
		"restart":             restartWithTasks,
		"quit":                quitWithTasks,
		"the program crashes": crashWithTasks,
	} {
		for _, p := range programs {
			t.Run(name+"/"+p.name, func(t *testing.T) { test(t, p) })
		}
	}
}

// inBackground returns once the turn is over and the tasks go on.
func (p program) inBackground(t *testing.T) (a *conversationtest.App, runs conversation.Task) {
	t.Helper()
	a = p.open(t)
	a.Say("background")
	a.UntilStatus("idle", "working", "done")
	return a, a.UntilTask(p.runs.Title, "running")
}

func tasksFromStartToEnd(t *testing.T, p program) {
	before := time.Now().UnixMilli()
	a, runs := p.inBackground(t)
	ends, fails := a.UntilTask(p.ends.Title, "running", "done"), a.UntilTask(p.fails.Title, "running", "failed")
	a.Until("the report", func() bool {
		i := slices.IndexFunc(a.State.Tasks, func(task conversation.Task) bool { return task.ID == ends.ID })
		ends = a.State.Tasks[i]
		return ends.Activity == p.ends.Activity
	})
	for _, task := range []conversation.Task{ends, fails} {
		if task.Started < before || task.Ended < task.Started+900 || task.Ended > time.Now().UnixMilli() {
			t.Errorf("times of %+v, begun at %d", task, before)
		}
	}
	if runs.Started < before || runs.Ended != 0 {
		t.Errorf("times of %+v", runs)
	}
	for _, c := range []struct{ got, want conversation.Task }{{ends, p.ends}, {fails, p.fails}, {runs, p.runs}} {
		c.want.ID, c.want.Started, c.want.Ended, c.want.State = c.got.ID, c.got.Started, c.got.Ended, c.got.State
		if c.got != c.want || c.got.ID == "" {
			t.Errorf("got  %+v\nwant %+v", c.got, c.want)
		}
	}
	a.Lock()
	defer a.Unlock()
	if len(a.Tasks) != 3 || a.State.Status != "done" {
		t.Errorf("%s with the tasks %v", a.State.Status, a.Tasks)
	}
}

func stopOneTask(t *testing.T, p program) {
	a, runs := p.inBackground(t)
	start := time.Now()
	a.Tell(conversation.FromApp{T: "stopTask", ID: runs.ID})
	if task := a.UntilTask(p.runs.Title, "running", "stopped"); task.Ended == 0 || time.Since(start) > time.Second {
		t.Errorf("after %v: %+v", time.Since(start), task)
	}
	a.UntilTask(p.fails.Title, "running", "failed")
	a.UntilTask(p.ends.Title, "running", "done")
	a.Tell(conversation.FromApp{T: "stopTask", ID: runs.ID})
	a.Tell(conversation.FromApp{T: "stopTask", ID: "unknown"})
	a.UntilRefused("This task is not running.", "This task is not running.")
}

func outputOfTasks(t *testing.T, p program) {
	a, runs := p.inBackground(t)
	first := ""
	conversationtest.Eventually(t, "some output", func() bool {
		first = a.Output(runs.ID)
		return strings.HasPrefix(first, "tick 0\ntick 1\n")
	})
	conversationtest.Eventually(t, "more output", func() bool {
		now := a.Output(runs.ID)
		return strings.HasPrefix(now, first) && len(now) > len(first)
	})
	fails := a.UntilTask(p.fails.Title, "running", "failed")
	want := strings.Repeat("€", (64<<10-2)/3) + "x\n"
	if text := a.Output(fails.ID); text != want {
		t.Errorf("got %d bytes, valid: %v, want %d", len(text), utf8.ValidString(text), len(want))
	}
	a.Tell(conversation.FromApp{T: "output", ID: "unknown"})
	refused := []string{"There is no output to show."}
	if p.ends.Kind == "helper" {
		a.Tell(conversation.FromApp{T: "output", ID: a.UntilTask(p.ends.Title, "running", "done").ID})
		refused = append(refused, refused[0])
	}
	a.UntilRefused(refused...)
}

// stillRuns is true for a task that goes on writing.
func stillRuns(t *testing.T, a *conversationtest.App, id string) {
	t.Helper()
	before := a.Output(id)
	conversationtest.Eventually(t, "more output", func() bool { return len(a.Output(id)) > len(before) })
}

func stopLeavesTasks(t *testing.T, p program) {
	a, runs := p.inBackground(t)
	a.Say("long")
	a.UntilStatus("idle", "working", "done", "working")
	a.Tell(conversation.FromApp{T: "stop"})
	a.UntilStatus("idle", "working", "done", "working", "idle")
	stillRuns(t, a, runs.ID)
	a.UntilTask(p.runs.Title, "running")
}

func restartWithTasks(t *testing.T, p program) {
	a, runs := p.inBackground(t)
	a.Tell(conversation.FromApp{T: "restart"})
	a.UntilRefused("Background tasks are still running.")
	stillRuns(t, a, runs.ID)
	a.Tell(conversation.FromApp{T: "restart", Stop: true})
	a.UntilStatus("idle", "working", "done", "idle")
	a.Say("hello")
	a.UntilStatus("idle", "working", "done", "idle", "working", "done")
	if tasks := a.Now().Tasks; len(tasks) != 0 {
		t.Errorf("the new program has %+v", tasks)
	}
}

func quitWithTasks(t *testing.T, p program) {
	a, runs := p.inBackground(t)
	a.Tell(conversation.FromApp{T: "quit"})
	a.UntilRefused("Background tasks are still running.")
	stillRuns(t, a, runs.ID)
	a.Tell(conversation.FromApp{T: "quit", Stop: true})
	a.UntilStatus("idle", "working", "done", "ended")
	if task := a.UntilTask(p.runs.Title, "running", "stopped"); task.Ended == 0 {
		t.Errorf("got %+v", task)
	}
}

func crashWithTasks(t *testing.T, p program) {
	a, _ := p.inBackground(t)
	a.Say("crash")
	a.UntilStatus("idle", "working", "done", "working", "ended")
	if task := a.UntilTask(p.runs.Title, "running", "stopped"); task.Ended == 0 {
		t.Errorf("got %+v", task)
	}
	a.Tell(conversation.FromApp{T: "restart"})
	a.UntilStatus("idle", "working", "done", "working", "ended", "idle")
}

func TestAPipeIsNoOutput(t *testing.T) {
	path := filepath.Join(t.TempDir(), "output")
	if err := syscall.Mkfifo(path, 0o600); err != nil {
		t.Fatal(err)
	}
	read := make(chan error, 1)
	go func() {
		_, err := conversation.ReadOutputEnd(path)
		read <- err
	}()
	select {
	case err := <-read:
		if err != conversation.ErrNoOutput {
			t.Errorf("error %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Error("it hangs")
	}
}

func TestTheListKeepsWhatRunsAndTheLatest50ThatEnded(t *testing.T) {
	c := conversation.New("claude", time.Now)
	a := conversationtest.Open(t, c, programs[0].new(c, conversationtest.Claude), conversation.Start{})
	var want []conversation.Task
	for i := range 60 {
		task := conversation.Task{ID: fmt.Sprint(i), Kind: "shell", Title: fmt.Sprint("task ", i), Started: 1, State: "running"}
		c.PutTask(task)
		if i > 0 {
			// The one that was started last is the first to end.
			task.State, task.Ended = "done", int64(100-i)
		}
		if i <= 50 {
			want = append(want, task)
		}
	}
	for i := 59; i > 0; i-- {
		task, _ := c.Task(fmt.Sprint(i))
		task.State, task.Ended = "done", int64(100-i)
		c.PutTask(task)
	}
	a.UntilTask("task 1", "running", "done")
	for _, app := range []*conversationtest.App{a, a.Another()} {
		if got := app.Now().Tasks; !slices.Equal(got, want) {
			t.Errorf("got %d tasks: %+v", len(got), got)
		}
	}
}
