package codex

import (
	"slices"
	"strings"
	"testing"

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
	pid := a.runningCommand()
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
read list; answer 5; read list; answer 6
read stop; read list; answer 8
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

func TestAStoppedTaskThatEndsBeforeTheAnswer(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+says(turnBegins, itemIs("started", serving("c1", `"101"`)), turnEnds("completed"))+
		"read terminate\n"+says(itemIs("completed", strings.Replace(serving("c1", `"101"`), "inProgress", "failed", 1)))+
		`echo '{"id":5,"result":{"terminated":true}}'; exec cat >/dev/null`), conversation.Start{})
	a.UntilTask("serve c1", "running")
	a.Tell(conversation.FromApp{T: "stopTask", ID: "c1"})
	a.UntilTask("serve c1", "running", "stopped")
}
