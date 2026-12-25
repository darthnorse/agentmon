package codex

import (
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

func (a app) approve(recording string) {
	a.T.Helper()
	a.Say(recording)
	id, _ := a.Request()
	a.Answer(id, "allow")
}

func TestAnApprovedCommandLeftRunning(t *testing.T) {
	a := open(t, conversationtest.Codex, conversation.Start{})
	a.approve("approved")
	a.UntilStatus("idle", "working", "waiting", "working", "done")
	command := a.Items[1].Step.Title
	task := a.UntilTask(command, "running")
	if got := a.Shown()[1]; got != "step run, running: "+command {
		t.Errorf("shows %q", got)
	}
	a.Tell(conversation.FromApp{T: "quit"})
	a.Tell(conversation.FromApp{T: "restart"})
	a.UntilRefused("Background tasks are still running.", "Background tasks are still running.")
	a.Tell(conversation.FromApp{T: "stopTask", ID: task.ID})
	a.UntilTask(command, "running", "stopped")
}

func TestStopEndsAnApprovedCommand(t *testing.T) {
	a := open(t, conversationtest.Codex, conversation.Start{})
	a.approve("approved-waits")
	pid := conversationtest.Command(t, a.adapter.run.process.Pid)
	a.Tell(conversation.FromApp{T: "stop"})
	untilGone(t, pid)
	a.UntilStatus("idle", "working", "waiting", "working", "idle")
	a.Until("the step to end", func() bool { return a.Items[1].Step.State == "failed" })
	if tasks := a.Now().Tasks; len(tasks) != 0 {
		t.Errorf("tasks %+v", tasks)
	}
}

// c1 and c2 go on in the background, c3 waits for approval, and Codex waits for
// c4 and c5.
func TestACommandIsATaskOnceCodexGoesOn(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+says(turnBegins,
		itemIs("started", serving("c1", `"101"`)), itemIs("started", serving("c2", "null")), itemIs("started", serving("c3", "null")),
	)+"sleep 1.1\n"+says(itemIs("started", serving("c4", `"104"`)), itemIs("started", serving("c5", `"105"`)))+
		`answer() { echo '{"id":'$1',"result":{"data":[{"itemId":"c1","processId":"101"},{"itemId":"c2","processId":"102"},{"itemId":"c4","processId":"104"}],"nextCursor":null}}'; }
read list; answer 6; read list; answer 7
read stop; read list; answer 9
`+says(turnEnds("interrupted"))+"exec cat >log"), conversation.Start{})
	running := func() (titles []string) {
		for _, task := range a.State.Tasks {
			titles = append(titles, task.Title+" "+task.State)
		}
		return titles
	}
	want := []string{"serve c1 running", "serve c2 running"}
	a.Until("the tasks", func() bool { return slices.Equal(running(), want) && a.State.Status == "working" })
	a.Tell(conversation.FromApp{T: "stop"})
	a.UntilStatus("idle", "working", "idle")
	a.Until("the same tasks", func() bool { return slices.Equal(running(), want) })
	a.Check("step run, running: serve c1", "step run, running: serve c2", "step run, failed: serve c3",
		"step run, running: serve c4", "step run, running: serve c5", "notice Stopped")
	got := strings.Join(a.Told("terminate", 2), "\n")
	if strings.Count(got, "\n") != 1 || !strings.Contains(got, `"104"`) || !strings.Contains(got, `"105"`) {
		t.Errorf("Codex got %s", got)
	}
}

func TestACommandThatNeverRanIsNotAskedAbout(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+says(turnBegins, itemIs("started", serving("c1", "null")))+
		`read stop; read list; echo '{"id":7,"result":{"data":[]}}'
`+says(turnEnds("interrupted"))+"sleep 1.1\n"+says(inU2(turnBegins), inU2(itemIs("started", serving("c2", `"102"`))))+"exec cat >log"), conversation.Start{})
	a.Until("the command", func() bool { return len(a.Items) == 1 })
	a.Tell(conversation.FromApp{T: "stop"})
	a.Until("the second command", func() bool { return len(a.Items) == 3 })
	a.adapter.patience = 100 * time.Millisecond
	a.Say("hello")
	a.Told("turn/steer", 1)
	a.checkTold(listProcesses)
}

func TestATaskThatCodexDoesNotStop(t *testing.T) {
	for _, c := range []struct{ answer, refused, state string }{
		{`echo '{"id":6,"result":{"terminated":false}}'`, "Codex could not stop this task.", "failed"},
		{`echo '{"id":6,"error":{"code":-32600,"message":"not now"}}'`, "not now", "failed"},
		{"", errNoAnswer.Error(), "stopped"},
	} {
		a := open(t, conversationtest.Script(t, begins+says(turnBegins, itemIs("started", serving("c1", `"101"`)), turnEnds("completed"))+
			"read terminate; "+c.answer+"\n"+conversationtest.WaitFor("go")+
			says(itemIs("completed", strings.Replace(serving("c1", `"101"`), "inProgress", "failed", 1)))+"exec cat >/dev/null"), conversation.Start{})
		a.UntilTask("serve c1", "running")
		if c.answer == "" {
			a.adapter.patience = 50 * time.Millisecond
		}
		a.Tell(conversation.FromApp{T: "stopTask", ID: "c1"})
		a.UntilRefused(c.refused)
		a.letGo()
		a.UntilTask("serve c1", "running", c.state)
	}
}

func TestAStoppedTaskThatEndsBeforeTheAnswer(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+says(turnBegins, itemIs("started", serving("c1", `"101"`)), turnEnds("completed"))+
		"read terminate\n"+says(itemIs("completed", strings.Replace(serving("c1", `"101"`), "inProgress", "failed", 1)))+
		`echo '{"id":6,"result":{"terminated":true}}'; exec cat >/dev/null`), conversation.Start{})
	a.UntilTask("serve c1", "running")
	a.Tell(conversation.FromApp{T: "stopTask", ID: "c1"})
	a.UntilTask("serve c1", "running", "stopped")
}

func TestOutputsAreKeptForTheListedTasksOnly(t *testing.T) {
	var lines []string
	for i := range 60 {
		lines = append(lines, itemIs("started", serving(fmt.Sprint("c", i), `"1"`)))
	}
	lines = append(lines, itemIs("started", serving("runs", `"2"`)), turnEnds("completed"))
	for i := range 60 {
		lines = append(lines, itemIs("completed", strings.Replace(serving(fmt.Sprint("c", i), `"1"`), `"inProgress"`, `"completed","aggregatedOutput":"text"`, 1)))
	}
	lines = append(lines,
		`{"method":"item/commandExecution/outputDelta","params":{"threadId":"t1","itemId":"runs","delta":"text"}}`,
		itemIs("completed", `{"type":"agentMessage","id":"m1","text":"the end"}`))
	a := asking(t, lines...)
	a.Until("the end", func() bool { n := len(a.Items); return n > 0 && a.Items[n-1].Text == "the end" })
	r := a.adapter.run
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.outputs) != 51 || r.outputs["runs"] != "text" || r.outputs["c59"] != "text" {
		t.Errorf("%d outputs: %v", len(r.outputs), r.outputs)
	}
}
