package codex

import (
	"slices"
	"strings"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

const started = `"method":"thread/start"`

func (a app) cleared() {
	a.T.Helper()
	a.Say("/clear")
	a.untilShown("user /clear")
}

func (a app) untilShown(last string) {
	a.T.Helper()
	conversationtest.Eventually(a.T, last, func() bool {
		shown := a.Shown()
		return len(shown) > 0 && shown[len(shown)-1] == last
	})
}

func TestAClearGoesOnInANewThread(t *testing.T) {
	a := standinWithLog(t, conversation.Start{Model: "codex-big", Mode: SkipsChecks, Effort: "high"})
	first := a.Now()
	a.Said("hello")
	a.cleared()
	want := []string{"user hello", "text You wrote: hello", "user /clear"}
	a.Check(want...)
	begins := `"params":{"approvalPolicy":"never","approvalsReviewer":"user","config":{"model_reasoning_effort":"high"},"cwd":"` + a.Folder + `","model":"codex-big","sandbox":"danger-full-access"}}`
	if got := a.Told(started, 2)[1]; !strings.HasSuffix(got, begins) {
		t.Errorf("started with %s", got)
	}
	a.Until("no id", func() bool { return a.State.ID == "" })
	if now := a.Now(); now.Model != first.Model || now.Mode != first.Mode || now.Effort != first.Effort || now.Folder != first.Folder || now.Turns != 1 {
		t.Errorf("state %+v, was %+v", now, first)
	}
	a.Said("again")
	want = append(want, "user again", "text You wrote: again")
	a.Check(want...)
	second := a.Now().ID
	if second == "" || second == first.ID || !strings.Contains(a.Told("turn/start", 2)[1], `"threadId":"`+second+`"`) {
		t.Errorf("goes on as %q after %q", second, first.ID)
	}
	a.Tell(conversation.FromApp{T: "restart"})
	a.Until("the restart", func() bool { return a.State.Status == "idle" })
	a.Check(want...)
	if got := a.Told("thread/resume", 1)[0]; !strings.Contains(got, `"threadId":"`+second+`"`) {
		t.Errorf("resumed with %s", got)
	}
}

func TestARestartJustAfterAClear(t *testing.T) {
	a := standinWithLog(t, conversation.Start{Model: "codex-big"})
	a.Said("hello")
	a.cleared()
	a.Tell(conversation.FromApp{T: "restart"})
	a.Told(started, 3)
	a.Said("again")
	a.Check("user hello", "text You wrote: hello", "user /clear", "user again", "text You wrote: again")
	if resumed := a.Told("thread/resume", 0); len(resumed) != 0 || a.Now().Model != "codex-big" {
		t.Errorf("resumed %q with %s", resumed, a.Now().Model)
	}
	a.cleared()
	a.Tell(conversation.FromApp{T: "quit"})
	a.Until("the answer without an id", func() bool { return strings.Contains(a.Received.String(), `{"t":"quit","id":"",`) })
}

func TestAConversationWithoutAMessageHasNoID(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	if id := a.Now().ID; id != "" {
		t.Errorf("it starts as %q", id)
	}
	a.Said("hello")
	a.cleared()
	a.Tell(conversation.FromApp{T: "restart"})
	a.Told(started, 3)
	a.Until("the restart", func() bool { return a.State.Status == "idle" })
	a.Tell(conversation.FromApp{T: "quit"})
	a.Until("the answer", func() bool { return strings.Contains(a.Received.String(), `{"t":"quit",`) })
	if got := a.Received.String(); !strings.Contains(got, `{"t":"quit","id":"",`) {
		t.Errorf("answered %s", got[strings.Index(got, `{"t":"quit",`):])
	}
}

func TestWhatIsChosenWhileAClearIsUnderWay(t *testing.T) {
	for before, chosen := range map[string]string{SkipsChecks: plansOnly, plansOnly: SkipsChecks} {
		a := open(t, conversationtest.Script(t, begins+says(turnBegins)+conversationtest.WaitFor("go")+says(turnEnds("completed"))+
			`read start; echo "$start" >log; `+conversationtest.WaitFor("chosen")+
			`echo '{"id":6,"result":{"thread":{"id":"t2"},"model":"big","approvalPolicy":"on-request","sandbox":{"type":"workspaceWrite"}}}'; exec cat >>log`), conversation.Start{})
		a.UntilStatus("idle", "working")
		choose := func(mode string) {
			a.Tell(conversation.FromApp{T: "mode", Value: mode})
			a.Until("the mode", func() bool { return a.State.Mode == mode })
		}
		choose(before)
		a.Say("/clear")
		a.Until("the message", func() bool { return len(a.Items) == 1 })
		a.letGo()
		a.Told(started, 1)
		choose(chosen)
		a.create("chosen")
		a.untilShown("user /clear")
		a.Say("after")
		start := a.Told("turn/start", 1)[0]
		if now := a.Now().Mode; now != chosen || strings.Contains(start, `"mode":"plan"`) != (chosen == plansOnly) || strings.Contains(start, "never") != (chosen == SkipsChecks) {
			t.Errorf("from %s to %s: goes on in %s with %s", before, chosen, now, start)
		}
	}
}

func TestAClearKeepsWhatWasChosenForTheNextTurn(t *testing.T) {
	a := standinWithLog(t, conversation.Start{Mode: SkipsChecks})
	a.Said("hello")
	a.Tell(conversation.FromApp{T: "mode", Value: plansOnly})
	a.Until("the mode", func() bool { return a.State.Mode == plansOnly })
	a.cleared()
	a.Said("again")
	if got := a.overrides(2)[1]; !strings.Contains(got, `"mode":"plan"`) || a.Now().Mode != plansOnly {
		t.Errorf("mode %s, turn started with %s", a.Now().Mode, got)
	}
}

func TestAClearWaitsForTheTurn(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Say("long")
	a.Until("some text", func() bool { return len(a.Items) == 2 })
	a.Say("/clear")
	a.Say("after")
	a.Until("both", func() bool { return len(a.Items) == 4 })
	if got := a.Shown()[2:]; !slices.Equal(got, []string{"user (unread) /clear", "user (unread) after"}) || len(a.Told(started, 1)) != 1 {
		t.Errorf("shows %q", got)
	}
	a.Until("the second reply", func() bool { return a.State.Turns == 2 })
	if got := a.Shown()[2:]; !slices.Equal(got, []string{"user /clear", "user after", "text You wrote: after"}) {
		t.Errorf("shows %q", got)
	}
	if n := len(a.Told("turn/steer", 0)); n != 0 {
		t.Errorf("steered the turn %d times", n)
	}
	log := strings.Join(a.Told(`"method":`, 0), "\n")
	if strings.LastIndex(log, started) > strings.LastIndex(log, `"method":"turn/start"`) {
		t.Errorf("Codex got\n%s", log)
	}
}

func TestAStopLetsTheClearThrough(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Say("runs")
	a.UntilStatus("idle", "working")
	a.Say("/clear")
	a.Until("the message", func() bool { return strings.Contains(a.Received.String(), "/clear") })
	from := time.Now()
	a.Tell(conversation.FromApp{T: "stop"})
	a.Told(started, 2)
	if took := time.Since(from); took > 5*time.Second {
		t.Errorf("the stop took %s", took)
	}
	a.Said("again")
	if shown := a.Shown(); shown[len(shown)-1] != "text You wrote: again" {
		t.Errorf("shows %q", shown)
	}
}

func TestAClearThatCodexRefuses(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+`read message; echo '{"id":6,"error":{"code":-32600,"message":"not now"}}'; exec cat >log`), conversation.Start{})
	a.Say("/clear")
	a.UntilRefused("not now")
	a.Check()
	a.Say("after")
	if got := a.Told("turn/start", 1)[0]; !strings.Contains(got, `"threadId":"t1"`) {
		t.Errorf("goes on with %s", got)
	}
}

func TestAPlanIsNotImplementedAfterAClear(t *testing.T) {
	a := standinWithLog(t, conversation.Start{Mode: plansOnly})
	a.Say("plan")
	id, _ := a.Request()
	a.cleared()
	a.UntilOutcome(id, "refused")
	a.Until("idle", func() bool { return a.State.Status != "waiting" })
	if len(a.Refused) != 0 {
		t.Errorf("refused %q", a.Refused)
	}
}

func TestACardOfTheEndedTurnGoesWithTheClear(t *testing.T) {
	why := `{"type":"agentMessage","id":"m1","text":"","delivery":"async","questions":[{"title":"Why?","options":[]}]}`
	a := open(t, conversationtest.Script(t, begins+says(turnBegins)+conversationtest.WaitFor("go")+says(itemIs("completed", why), turnEnds("completed"))+
		`read start; echo '{"id":6,"result":{"thread":{"id":"t2"},"model":"big"}}'; exec cat >log`), conversation.Start{})
	a.UntilStatus("idle", "working")
	a.Say("/clear")
	a.Until("the message", func() bool { return len(a.Items) == 1 })
	a.letGo()
	a.UntilOutcome("request/m1", "cancelled")
	a.Until("idle", func() bool { return a.State.Status == "idle" })
}

func TestACommandLeftRunningGoesOnAfterAClear(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Say("background")
	a.Until("the end of the turn", func() bool { return a.State.Turns == 1 && len(a.State.Tasks) > 0 })
	a.cleared()
	var serves conversation.Task
	a.Until("a task that runs", func() bool {
		for _, task := range a.State.Tasks {
			if strings.Contains(task.Command, "echo tick") {
				serves = task
			}
		}
		return serves.State == conversation.TaskRunning
	})
	before := a.Output(serves.ID)
	conversationtest.Eventually(t, "more output", func() bool { return a.Output(serves.ID) != before })
	a.Tell(conversation.FromApp{T: "stopTask", ID: serves.ID})
	a.UntilTask(serves.Title, "running", "stopped")
	if len(a.Refused) != 0 {
		t.Errorf("refused %q", a.Refused)
	}
}
