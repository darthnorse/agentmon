package conversation_test

import (
	"slices"
	"strings"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/claude"
	"agentmon/agent/internal/conversation/codex"
	"agentmon/agent/internal/conversation/conversationtest"
)

func TestMain(m *testing.M) { conversationtest.Main(m) }

// program is what differs between the two for the same behaviour.
type program struct {
	name    string
	new     func(*conversation.Conversation, string) conversation.Adapter
	command func() string

	mode      string // in which it asks before a command
	asks      string // the command as a request shows it
	reason    string
	choices   []string
	answers   map[string]string // what it gets for a choice
	unknown   string            // what it gets when something unknown is refused
	afterDeny string            // state of the step that was not allowed
	steers    bool              // takes a message in the running turn
	limit     string
	signin    string

	// Those of the recording "background". One ends by itself, one fails, and
	// one runs until it is stopped.
	ends, fails, runs conversation.Task
}

const (
	failing = `printf "€%.0s" $(seq 30000); echo x; sleep 1; exit 3`
	serving = `i=0; while [ $i -lt 600 ]; do echo tick $i; i=$((i+1)); sleep 0.1; done`
)

var programs = []program{
	{
		name: "Claude", new: claude.New, command: func() string { return conversationtest.Claude },
		mode: "default", asks: "npm view left-pad version", reason: "Show the newest version\n\nThis command requires approval",
		choices:   []string{"allow: Allow", "always: Always allow in this project npm view *", "deny: Don't allow"},
		answers:   map[string]string{"allow": `"behavior":"allow"`, "always": `"behavior":"allow"`, "deny": `"behavior":"deny"`},
		unknown:   `"subtype":"error"`,
		afterDeny: "done",
		limit:     "You've hit your session limit · resets 3pm",
		signin:    "Not logged in · Please run /login",
		ends:      conversation.Task{Kind: "helper", Title: "Read the docs", Activity: "The docs describe the grid."},
		fails:     conversation.Task{Kind: "shell", Title: "Check the links", Command: failing},
		runs:      conversation.Task{Kind: "shell", Title: "Serve the site", Command: serving},
	},
	{
		name: "Codex", new: codex.New, command: func() string { return conversationtest.Codex },
		mode: "on-request/workspace-write", asks: "npm view left-pad version",
		reason:    "May I ask the registry for the newest version?\n\nIn /work",
		choices:   []string{"allow: Allow", "always: Allow for this conversation this command", "deny: Don't allow"},
		answers:   map[string]string{"allow": `"decision":"accept"`, "always": `"decision":"acceptForSession"`, "deny": `"decision":"decline"`},
		unknown:   `"error":{"code":`,
		afterDeny: "failed",
		steers:    true,
		limit:     "You've hit your usage limit. Try again at 3pm.",
		signin:    "Your session has ended. Please run codex login.",
		ends:      conversation.Task{Kind: "shell", Title: "sleep 1; echo built", Command: "sleep 1; echo built"},
		fails:     conversation.Task{Kind: "shell", Title: failing, Command: failing},
		runs:      conversation.Task{Kind: "shell", Title: serving, Command: serving},
	},
}

func (p program) open(t *testing.T) *conversationtest.App {
	t.Helper()
	t.Setenv("STANDIN_LOG", t.TempDir())
	c := conversation.New(strings.ToLower(p.name), time.Now)
	return conversationtest.Open(t, c, p.new(c, p.command()), conversation.Start{Mode: p.mode})
}

func TestBothPrograms(t *testing.T) {
	for name, test := range map[string]func(*testing.T, program){
		"talking":                 talking,
		"sending while it works":  sendingWhileItWorks,
		"steps":                   steps,
		"stop":                    stop,
		"crash and start again":   crashAndStartAgain,
		"restart before anything": restartBeforeAnything,
		"restart while it works":  restartWhileItWorks,
		"allow":                   func(t *testing.T, p program) { answering(t, p, "allow", "done") },
		"allow more":              func(t *testing.T, p program) { answering(t, p, "always", "done") },
		"refuse":                  func(t *testing.T, p program) { answering(t, p, "deny", p.afterDeny) },
		"refuse by message":       refuseByMessage,
		"two requests":            twoRequests,
		"cancel":                  cancel,
		"unknown request":         unknownRequest,
		"sign-in":                 func(t *testing.T, p program) { ownError(t, p, "signin", p.signin) },
		"limit":                   func(t *testing.T, p program) { ownError(t, p, "limit", p.limit) },
	} {
		for _, p := range programs {
			t.Run(name+"/"+p.name, func(t *testing.T) { test(t, p) })
		}
	}
}

func talking(t *testing.T, p program) {
	a := p.open(t)
	id := a.Say("hello <b> & \"you\"\nand me")
	a.UntilStatus("idle", "working", "done")
	a.Check("user hello <b> & \"you\"\nand me", "text You wrote: hello <b> & \"you\"\nand me")
	a.CheckTurns(1)
	if a.Items[0].ID != id {
		t.Errorf("the message has id %s, want %s", a.Items[0].ID, id)
	}
	a.Tell(conversation.FromApp{T: "send", ID: id, Text: "hello"})
	a.Say("again")
	a.Until("the second turn", func() bool { return a.State.Turns == 2 })
	if got := a.Shown(); len(got) != 4 || got[3] != "text You wrote: again" {
		t.Errorf("shows %q", got)
	}
}

func sendingWhileItWorks(t *testing.T, p program) {
	a := p.open(t)
	a.Say("long")
	a.Until("some text", func() bool { return len(a.Items) == 2 })
	a.Say("second")
	a.Until("the second message", func() bool { return len(a.Items) == 3 })
	if got := a.Shown()[2]; got != "user (unread) second" {
		t.Errorf("shows %q", got)
	}
	a.CheckTurns(0)
	turns := uint64(2)
	if p.steers {
		turns = 1
	}
	a.Until("the second answer", func() bool { return a.State.Turns == turns })
	if got := a.Shown(); len(got) != 4 || got[2] != "user second" || got[3] != "text You wrote: second" {
		t.Errorf("shows %q", got[2:])
	}
	if text := a.Items[1].Text; strings.Count(text, "\n") != 100 || !strings.HasSuffix(text, "Line 100 of a long reply.\n") {
		t.Errorf("the long reply is %q", text)
	}
}

func steps(t *testing.T, p program) {
	a := p.open(t)
	a.Say("steps")
	a.UntilStatus("idle", "working", "done")
	a.Check(
		"user steps",
		"text I'll read the brief, then make the change.",
		"step read, done: brief.md",
		"step edit, done: brief.md",
		"step run, done: go test ./...",
		"step run, failed: ls missing.txt",
		"step search, done: two columns",
		"text The brief now says **three columns**. `docs/layout.md` still says two.",
	)
	want := conversation.Change{
		Path: "/work/docs/brief.md",
		Diff: "@@ -1,3 +1,4 @@\n # Brief\n \n-The grid has two columns.\n+The grid has three columns.\n+Each is at least 320 points wide.\n",
	}
	if changes := a.Items[3].Step.Changes; len(changes) != 1 || changes[0] != want {
		t.Errorf("changes %+v", changes)
	}
	if out := a.Items[5].Step.Output; !strings.Contains(out, "ls: missing.txt: No such file or directory") {
		t.Errorf("output %q", out)
	}
}

func stop(t *testing.T, p program) {
	a := p.open(t)
	a.Say("long")
	a.Until("some text", func() bool { return len(a.Items) == 2 && strings.Count(a.Items[1].Text, "\n") > 3 })
	a.Tell(conversation.FromApp{T: "stop"})
	a.UntilStatus("idle", "working", "idle")
	a.CheckTurns(0)
	got := a.Shown()
	if len(got) != 3 || !strings.HasPrefix(got[1], "text Line 1 of a long reply.\nLine 2") || got[2] != "notice Stopped" {
		t.Errorf("shows %q", got)
	}
	a.Say("hello")
	a.UntilStatus("idle", "working", "idle", "working", "done")
}

func crashAndStartAgain(t *testing.T, p program) {
	a := p.open(t)
	a.Say("crash")
	a.UntilStatus("idle", "working", "ended")
	a.CheckTurns(1)
	before := []string{"user crash", "text The build needs a moment, ", "notice " + p.name + " ended: Fatal error: out of memory (offers restart)"}
	a.Check(before...)
	id := a.Now().ID
	if a.Now().EndedBecause != "Fatal error: out of memory" {
		t.Errorf("ended because %q", a.Now().EndedBecause)
	}

	a.Tell(conversation.FromApp{T: "restart"})
	a.UntilStatus("idle", "working", "ended", "idle")
	a.Say("hello")
	a.UntilStatus("idle", "working", "ended", "idle", "working", "done")
	a.Check(append(before, "user hello", "text You wrote: hello")...)
	if a.Now().ID != id || a.Now().EndedBecause != "" {
		t.Errorf("state %+v", a.Now())
	}
}

func restartBeforeAnything(t *testing.T, p program) {
	a := p.open(t)
	a.Tell(conversation.FromApp{T: "restart"})
	a.Say("hello")
	a.UntilStatus("idle", "working", "done")
	a.Check("user hello", "text You wrote: hello")
}

func restartWhileItWorks(t *testing.T, p program) {
	a := p.open(t)
	a.Say("long")
	a.Until("some text", func() bool { return len(a.Items) == 2 })
	a.Say("second")
	a.Until("the second message", func() bool { return len(a.Items) == 3 })
	a.Tell(conversation.FromApp{T: "restart"})
	a.UntilRefused("The agent is working or waiting for an answer.")
	a.Tell(conversation.FromApp{T: "restart", Stop: true})
	a.UntilStatus("idle", "working", "idle", "working", "done")
	a.CheckTurns(1)
	if got := a.Shown(); got[0] != "user long" || !slices.Contains(got, "user second") || got[len(got)-1] != "text You wrote: second" {
		t.Errorf("shows %q", got)
	}
}

func answering(t *testing.T, p program, choice, step string) {
	a := p.open(t)
	a.Say("command")
	id, got := a.Request()
	if got.Ask != "command" || got.Title != p.name+" wants to run a command" || got.Command != p.asks || got.Text != p.reason || got.Warning != "" ||
		!slices.Equal(conversationtest.Labels(got.Choices), p.choices) {
		t.Errorf("request %+v", got)
	}
	a.Check("user command", "text I'll look up the newest version.", "step run, running: npm view left-pad version", "request "+got.Title+" []")
	a.Answer(id, "edits")
	a.Answer(id, "")
	a.UntilRefused(conversation.ErrNoChoice.Error(), conversation.ErrNoChoice.Error())
	a.Answer(id, choice)
	a.UntilStatus("idle", "working", "waiting", "working", "done")
	a.CheckTurns(1)
	a.Check("user command", "text I'll look up the newest version.", "step run, "+step+": npm view left-pad version",
		"request "+got.Title+" ["+choice+"]", "text The request has been answered.")
	if got := a.Told(p.answers[choice], 1); len(got) != 1 {
		t.Errorf("%s got %q", p.name, got)
	}
	a.Answer(id, "allow")
	a.Until("the refusal", func() bool { return len(a.Refused) == 3 && a.Refused[2] == conversation.ErrNotWaiting.Error() })
}

func refuseByMessage(t *testing.T, p program) {
	a := p.open(t)
	a.Say("command")
	id, _ := a.Request()
	a.Say("Use yarn")
	a.UntilOutcome(id, "refused")
	a.Until("an answer to the message", func() bool {
		return a.State.Status == "done" && conversationtest.Words(a.Items[len(a.Items)-1]) == "text You wrote: Use yarn"
	})
	if len(a.Refused) != 0 {
		t.Errorf("refused %q", a.Refused)
	}
	a.Told(p.answers["deny"], 1)
	for _, line := range a.Told("", 1) {
		if strings.Contains(line, p.answers["allow"]) || strings.Contains(line, p.answers["always"]) {
			t.Errorf("%s got %s", p.name, line)
		}
	}
}

func twoRequests(t *testing.T, p program) {
	a := p.open(t)
	a.Say("two")
	a.Until("both", func() bool { return len(a.Items) == 5 })
	first, second := a.Items[3], a.Items[4]
	if !strings.Contains(first.Request.Command, "ls") || !strings.Contains(second.Request.Command, "pwd") {
		t.Fatalf("shows %q", a.Shown())
	}
	a.Answer(second.ID, "allow")
	a.UntilOutcome(second.ID, "allow")
	if id, _ := a.Request(); id != first.ID {
		t.Errorf("%s waits", id)
	}
	a.Answer(first.ID, "deny")
	a.UntilOutcome(first.ID, "deny")
	a.UntilStatus("idle", "working", "waiting", "working", "done")
	if p.afterDeny == "failed" {
		if got := a.Shown(); got[1] != "step run, failed: ls" || got[2] != "step run, done: pwd" {
			t.Errorf("shows %q", got)
		}
	}
	if len(a.Told(p.answers["allow"], 1)) != 1 || len(a.Told(p.answers["deny"], 1)) != 1 {
		t.Errorf("%s got %q", p.name, a.Told("", 1))
	}
}

func cancel(t *testing.T, p program) {
	a := p.open(t)
	a.Say("command")
	id, got := a.Request()
	a.Tell(conversation.FromApp{T: "stop"})
	a.UntilStatus("idle", "working", "waiting", "working", "idle")
	a.CheckTurns(0)
	a.Check("user command", "text I'll look up the newest version.", "step run, failed: npm view left-pad version",
		"request "+got.Title+" [cancelled]", "notice Stopped")
	a.Answer(id, "allow")
	a.UntilRefused(conversation.ErrNotWaiting.Error())
	a.Say("hello")
	a.UntilStatus("idle", "working", "waiting", "working", "idle", "working", "done")
}

func unknownRequest(t *testing.T, p program) {
	a := p.open(t)
	a.Say("unknown")
	a.Until("waiting", func() bool { return a.State.Status == "waiting" })
	a.Check("user unknown", "text One moment.", "notice "+p.name+" asked for something this version of AgentMon doesn't know. (offers terminal)")
	a.Answer(a.Items[2].ID, "allow")
	a.UntilRefused(conversation.ErrNotWaiting.Error())
	a.Say("What was that?")
	a.Until("the message", func() bool { return len(a.Items) == 4 })
	if got := a.Told(p.unknown, 0); len(got) != 0 || a.Now().Status != "waiting" {
		t.Errorf("%s got %q and is %s", p.name, got, a.Now().Status)
	}
	a.Tell(conversation.FromApp{T: "stop"})
	a.Told(p.unknown, 1)
	a.Until("an answer to the message", func() bool {
		return a.State.Status == "done" && conversationtest.Words(a.Items[len(a.Items)-1]) == "text You wrote: What was that?"
	})
}

func ownError(t *testing.T, p program, message, words string) {
	a := p.open(t)
	a.Say(message)
	a.UntilStatus("idle", "working", "done")
	a.CheckTurns(1)
	a.Check("user "+message, "notice "+words+" (offers terminal)")
}
