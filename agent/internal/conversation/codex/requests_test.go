package codex

import (
	"encoding/json"
	"fmt"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

const allThree = `"availableDecisions":["accept","acceptForSession","decline","cancel"]`

// asksToRun has the id as it is written in JSON.
func asksToRun(id, item, command string) string {
	return fmt.Sprintf(`{"id":%s,"method":"item/commandExecution/requestApproval","params":{"kind":"command","threadId":"t1","turnId":"u1","itemId":%q,"command":%q,"cwd":"/work",%s}}`, id, item, command, allThree)
}

func resolved(id string) string {
	return `{"method":"serverRequest/resolved","params":{"threadId":"t1","requestId":` + id + `}}`
}

func TestTheSameCommandAskedTwice(t *testing.T) {
	a := asking(t, asksToRun("0", "c1", "ls"), asksToRun(`"b"`, "c1", "ls"))
	a.Until("both", func() bool { return len(a.Items) == 2 })
	first, second := a.Items[0].ID, a.Items[1].ID
	a.Answer(second, "always")
	a.UntilOutcome(second, "always")
	if id, _ := a.Request(); id != first {
		t.Errorf("%s waits", id)
	}
	a.Answer(first, "deny")
	a.UntilOutcome(first, "deny")
	a.UntilStatus("idle", "working", "waiting", "working")
	a.checkTold(`"id":`, `{"id":"b","result":{"decision":"acceptForSession"}}`, `{"id":0,"result":{"decision":"decline"}}`)
}

func TestRequestsOfTwoProcessesAreTwoItems(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+says(turnBegins, asksToRun("0", "c1", "ls"))+"exec cat >log"), conversation.Start{})
	first, _ := a.Request()
	a.Answer(first, "allow")
	a.UntilOutcome(first, "allow")
	a.adapter.run.process.Kill()
	a.UntilStatus("idle", "working", "waiting", "working", "ended")
	a.Tell(conversation.FromApp{T: "restart"})
	if second, _ := a.Request(); second == first {
		t.Errorf("both are %s", first)
	}
	a.UntilOutcome(first, "allow")
}

func TestTheChoicesForACommand(t *testing.T) {
	const allow, always, deny = "allow: Allow", "always: Allow for this conversation this command", "deny: Don't allow"
	for available, want := range map[string][]string{
		``:                           {allow, always, deny},
		`,"availableDecisions":null`: {allow, always, deny},
		`,"availableDecisions":["accept","acceptForSession","cancel"]`:                                                {allow, always, deny},
		`,"availableDecisions":["accept",{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["ls"]}},"cancel"]`: {allow, deny},
		`,"availableDecisions":[{"applyNetworkPolicyAmendment":{}},"acceptForever","decline"]`:                        {deny},
		`,"availableDecisions":[]`:       {deny},
		`,"availableDecisions":"accept"`: {deny},
	} {
		a := asking(t, `{"id":7,"method":"item/commandExecution/requestApproval","params":{"itemId":"c1","command":"ls"`+available+`}}`)
		id, got := a.Request()
		if labels := conversationtest.Labels(got.Choices); !slices.Equal(labels, want) {
			t.Errorf("%s offers %q, want %q", available, labels, want)
		}
		if !slices.Contains(want, always) {
			a.Answer(id, "always")
			a.UntilRefused(conversation.ErrNoChoice.Error())
			a.checkTold(`"id":7`)
		}
	}
}

func TestTheWiderButtonIsForACommandOnly(t *testing.T) {
	for in, want := range map[string]int{
		`{"command":"ls"}`: 3,
		`{"networkApprovalContext":{"host":"example.com"}}`:            2,
		`{"kind":"writeStdin","command":"python3","stdin":"exit()"}`:   2,
		`{"kind":"writeStdin","stdin":"exit()",` + allThree + `}`:      2,
		`{"command":["ls"],"availableDecisions":["acceptForSession"]}`: 1,
	} {
		if got := conversationtest.Labels(commandCard(fields(t, in), "/work").Choices); len(got) != want {
			t.Errorf("%s offers %q", in, got)
		}
	}
}

func fields(t *testing.T, text string) (in map[string]json.RawMessage) {
	t.Helper()
	if err := json.Unmarshal([]byte(text), &in); err != nil {
		t.Fatal(err)
	}
	return in
}

func TestWhatARequestForACommandShows(t *testing.T) {
	const ids = `"threadId":"t1","turnId":"u1","itemId":"c1","approvalId":"a1","startedAtMs":5,"environmentId":"local"`
	for _, c := range []struct{ in, want string }{
		{`{` + ids + `,"kind":"command","command":"rm -rf /data","cwd":"/work","reason":"May I?","commandActions":[{"type":"unknown","command":"ls"}],"proposedExecpolicyAmendment":["rm"]}`,
			"command|Codex wants to run a command|rm -rf /data|May I?"},
		{`{` + ids + `,"command":"ls","cwd":"/other"}`, "command|Codex wants to run a command|ls|In /other"},
		{`{"environmentId":"remote","command":"ls","Command":"rm","reason":["x"],"cwd":7,"new":1.0}`,
			`command|Codex wants to run a command|ls|{"Command":"rm","cwd":7,"environmentId":"remote","new":1.0,"reason":["x"]}`},
		{`{` + ids + `,"command":"curl <a>","networkApprovalContext":{"host":"example.com","protocol":"https"},"additionalPermissions":{"network":{"enabled":true}}}`,
			`command|Codex wants to run a command|curl <a>|{"additionalPermissions":{"network":{"enabled":true}},"networkApprovalContext":{"host":"example.com","protocol":"https"}}`},
		{`{` + ids + `,"kind":"command","networkApprovalContext":{"host":"example.com","protocol":"https"},"reason":"To look"}`,
			`tool|Codex wants to use the network|{"networkApprovalContext":{"host":"example.com","protocol":"https"}}|To look`},
		{`{` + ids + `,"kind":"writeStdin","command":"python3","cwd":"/work","stdin":"exit()"}`,
			`tool|Codex wants your approval|{"command":"python3","cwd":"/work","kind":"writeStdin","stdin":"exit()"}|`},
		{`{` + ids + `,"command":"/bin/zsh -lc 'touch a.txt'","cwd":"/work"}`, "command|Codex wants to run a command|touch a.txt|"},
		{`{` + ids + `,"command":"/tmp/zsh -lc 'touch a.txt'","cwd":"/work"}`, "command|Codex wants to run a command|/tmp/zsh -lc 'touch a.txt'|"},
		{`{` + ids + `,"command":["ls"]}`, `tool|Codex wants your approval|{"command":["ls"]}|`},
		{`{` + ids + `,"kind":"command"}`, ""},
		{`{}`, ""},
	} {
		got := ""
		if r := commandCard(fields(t, c.in), "/work"); r != nil {
			got = strings.Join([]string{r.Ask, r.Title, r.Command, r.Text}, "|")
		}
		if got != c.want {
			t.Errorf("%s\n%s\nwant\n%s", c.in, got, c.want)
		}
	}
}

func TestWhatARequestForAnEditShows(t *testing.T) {
	for _, c := range []struct{ changes, in, want string }{
		{`[{"path":"/work/a.md","kind":{"type":"update","move_path":null},"diff":"@@ -1,1 +1,1 @@\n-1\n+2\n"}]`, `{"itemId":"e1","reason":"To fix it"}`,
			"edit|Codex wants to change a file|To fix it|/work/a.md @@ -1,1 +1,1 @@\n-1\n+2\n"},
		{`[{"path":"/work/a.md","kind":{"type":"add"},"diff":"one\ntwo\n"},{"path":"/work/b.md","kind":{"type":"delete"},"diff":"gone"}]`, `{"grantRoot":"/work"}`,
			"edit|Codex wants to change 2 files|Creates /work/a.md\n\nDeletes /work/b.md\n\n" + `{"grantRoot":"/work"}` + "|/work/a.md @@ -0,0 +1,2 @@\n+one\n+two\n/work/b.md @@ -1,1 +0,0 @@\n-gone\n"},
		{`[{"path":"/work/a.md","kind":{"type":"update","move_path":"/etc/a.md"},"diff":""}]`, `{}`,
			"edit|Codex wants to change a file|Moves /work/a.md to /etc/a.md|/work/a.md "},
		{`[{"path":"/work/a.md","kind":{"type":"update"},"diff":"x"},{"path":"/work/b.md","kind":{"type":"link"},"diff":"/etc/x"}]`, `{}`, ""},
		{`[{"kind":{"type":"add"},"diff":"x"}]`, `{}`, ""},
		{`[]`, `{"itemId":"e1"}`, ""},
	} {
		var changes []change
		json.Unmarshal([]byte(c.changes), &changes)
		got := ""
		if r := editCard(fields(t, c.in), changes); r != nil {
			got = strings.Join([]string{r.Ask, r.Title, r.Text, ""}, "|")
			for _, change := range r.Changes {
				got += change.Path + " " + change.Diff
			}
		}
		if got != c.want {
			t.Errorf("%s\n%s\nwant\n%s", c.changes, got, c.want)
		}
	}
}

func TestAnEdit(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Say("edit")
	id, got := a.Request()
	want := conversation.Request{
		Ask: "edit", Title: "Codex wants to change a file",
		Changes: []conversation.Change{{Path: "/work/notes.md", Diff: "@@ -1,1 +1,1 @@\n-# Nots\n+# Notes\n"}},
		Choices: []conversation.Choice{{ID: "allow", Label: "Allow"}, {ID: "always", Label: "Allow for this conversation", Detail: "changes to these files"}, {ID: "deny", Label: "Don't allow"}},
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("request\n%+v\nwant\n%+v", got, want)
	}
	a.Check("user edit", "text I'll correct the title.", "step edit, running: notes.md", "request Codex wants to change a file []")
	a.Answer(id, "always")
	a.UntilStatus("idle", "working", "waiting", "working", "done")
	a.checkTold(`"decision"`, `{"id":0,"result":{"decision":"acceptForSession"}}`)
}

func edit(diff string) string {
	return `{"type":"fileChange","id":"e1","status":"inProgress","changes":[{"path":"/work/a.md","kind":{"type":"update"},"diff":"` + diff + `"}]}`
}

const asksToEdit = `{"id":3,"method":"item/fileChange/requestApproval","params":{"threadId":"t1","turnId":"u1","itemId":"e1"}}`

func TestAnEditShowsItsLatestChanges(t *testing.T) {
	a := asking(t, itemIs("started", edit("first")),
		`{"method":"item/fileChange/patchUpdated","params":{"threadId":"t1","turnId":"u1","itemId":"e1","changes":[{"path":"/work/b.md","kind":{"type":"update"},"diff":"second"}]}}`, asksToEdit)
	if _, got := a.Request(); len(got.Changes) != 1 || got.Changes[0] != (conversation.Change{Path: "/work/b.md", Diff: "second"}) {
		t.Errorf("request %+v", got)
	}
}

func TestAnEditThatCodexDidNotShow(t *testing.T) {
	a := asking(t, asksToEdit)
	a.Until("waiting", func() bool { return a.State.Status == "waiting" })
	a.Check("notice " + doesNotKnow + " (offers terminal)")
	a.Tell(conversation.FromApp{T: "stop"})
	a.UntilStatus("idle", "working", "waiting", "working")
	a.checkTold(`"id":3`, `{"error":{"code":-32601,"message":"AgentMon does not answer this."},"id":3}`)
}

func TestRequestsFromAHelper(t *testing.T) {
	helpers := strings.NewReplacer(`"t1"`, `"t2"`, `"u1"`, `"u2"`)
	a := asking(t, helpers.Replace(itemIs("started", edit("theirs"))), itemIs("started", edit("own")),
		helpers.Replace(asksToEdit), turnEnds("completed"))
	id, got := a.Request()
	if len(got.Changes) != 1 || got.Changes[0].Diff != "theirs" {
		t.Errorf("request %+v", got)
	}
	a.Answer(id, "allow")
	a.UntilStatus("idle", "working", "waiting", "done")
	a.CheckTurns(1)
	a.checkTold(`"id":3`, `{"id":3,"result":{"decision":"accept"}}`)
}

func TestCodexWithdrawsARequest(t *testing.T) {
	a := asking(t, asksToRun("0", "c1", "ls"), asksToRun("1", "c2", "pwd"), resolved("0"), resolved("9"))
	a.Until("both", func() bool { return len(a.Items) == 2 && a.Items[0].Request.Outcome == "cancelled" })
	a.Answer(a.Items[0].ID, "allow")
	a.UntilRefused(conversation.ErrNotWaiting.Error())
	if id, _ := a.Request(); id != a.Items[1].ID {
		t.Errorf("%s waits", id)
	}
	a.checkTold(`"id":`)
}

func TestAnAnsweredRequestIsNotWithdrawn(t *testing.T) {
	a := asking(t)
	a.Until("the turn", func() bool { return a.State.Status == "working" })
	r := a.adapter.run
	for range 200 {
		q := &request{id: json.RawMessage("0"), item: conversation.CardID(conversation.NewID()), card: &conversation.Request{Ask: "command", Choices: choices(nil, "")}}
		r.mu.Lock()
		r.ask(q)
		r.mu.Unlock()
		reported := make(chan struct{})
		go func() {
			defer close(reported)
			for {
				r.mu.Lock()
				answering := q.answering
				if answering {
					r.withdrawn(q.id)
				}
				r.mu.Unlock()
				if answering {
					return
				}
			}
		}()
		if err := a.adapter.Answer(q.item, conversation.Answer{Choice: "allow"}); err != nil {
			t.Fatal(err)
		}
		<-reported
		a.UntilOutcome(q.item, "allow")
	}
}

func TestRequestsAboutTheAccountAreTurnedDown(t *testing.T) {
	a := asking(t, `{"id":4,"method":"account/chatgptAuthTokens/refresh","params":{"reason":"unauthorized"}}`, `{"id":5,"method":"attestation/generate","params":{}}`)
	got := a.Told(`"error"`, 2)
	slices.Sort(got)
	if !slices.Equal(got, []string{`{"error":{"code":-32601,"message":"AgentMon does not answer this."},"id":4}`, `{"error":{"code":-32601,"message":"AgentMon does not answer this."},"id":5}`}) {
		t.Errorf("Codex got %q", got)
	}
	a.UntilStatus("idle", "working")
	a.Check()
}

func TestQuestionsInAMessage(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Say("questions")
	id, got := a.Request()
	want := conversation.Request{Ask: "question", Title: "Codex has questions", Questions: []conversation.Question{
		{Text: "Which colour should the button have?", Options: []conversation.Option{{Label: "Red"}, {Label: "Blue"}}},
		{Text: "Where should it appear?", Options: []conversation.Option{}},
	}}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("request\n%+v\nwant\n%+v", got, want)
	}
	a.Check("user questions", "request Codex has questions []")
	a.Answer(id, "", []string{"Blue"})
	a.Answer(id, "", []string{"Blue"}, []string{" "})
	a.Answer(id, "allow", []string{"Blue"}, []string{"Home"})
	a.UntilRefused(conversation.ErrNotAnswered.Error(), conversation.ErrNotAnswered.Error(), conversation.ErrNoChoice.Error())
	a.checkTold("turn/steer")

	a.Answer(id, "", []string{"Blue"}, []string{"Home", "Menu"})
	a.Until("the end", func() bool { return a.State.Status == "done" })
	a.CheckTurns(1)
	a.Check("user questions", "request Codex has questions [answered]", "text Thank you, I have your answers.")
	if answers := a.Items[1].Request.Answers; !reflect.DeepEqual(answers, [][]string{{"Blue"}, {"Home", "Menu"}}) {
		t.Errorf("answers %v", answers)
	}
	if got := a.Told("turn/steer", 1); len(got) != 1 || !strings.Contains(got[0],
		`"text":"Answers to your questions:\n\nWhich colour should the button have?\nBlue\n\nWhere should it appear?\nHome, Menu"`) {
		t.Errorf("Codex got %q", got)
	}

	a.Tell(conversation.FromApp{T: "restart"})
	a.Until("the restart", func() bool { return a.State.Status == "idle" })
	a.Check("user questions", "text Which colour should the button have?\nBlue\n\nWhere should it appear?\nHome, Menu",
		"text Thank you, I have your answers.")
}

func TestAMessageAloneAnswersQuestionsInAMessage(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Say("questions")
	id, _ := a.Request()
	a.Say("Blue, please")
	a.UntilOutcome(id, "refused")
	a.Until("the end", func() bool { return a.State.Status == "done" })
	a.CheckTurns(1)
	a.Check("user questions", "request Codex has questions [refused]", "user Blue, please", "text Thank you, I have your answers.")
	if got := a.Told("turn/steer", 1); len(got) != 1 {
		t.Errorf("Codex got %q", got)
	}
}

const why = `{"type":"agentMessage","id":"m1","text":"Why?","delivery":"async","questions":[{"title":"Why?","options":null}]}`

func TestAQuestionThatIsAnsweredAfterTheTurn(t *testing.T) {
	a := asking(t, itemIs("completed", why), turnEnds("completed"))
	id, _ := a.Request()
	a.untilTurnEnds()
	a.adapter.patience = 100 * time.Millisecond
	a.Answer(id, "", []string{"Because"})
	if got := a.Told("turn/start", 1)[0]; !strings.Contains(got, `Why?\nBecause`) {
		t.Errorf("Codex got %s", got)
	}
	a.UntilOutcome(id, "answered")
	a.CheckTurns(0)
}

func TestAnAnswerThatCodexConfirmsLate(t *testing.T) {
	const plan = `{"type":"plan","id":"m1","text":"Do it"}`
	for _, item := range []string{why, plan} {
		for _, refused := range []bool{false, true} {
			confirms := `"result":{"turn":{"id":"u2"}}`
			if refused {
				confirms = `"error":{"code":-32600,"message":"not now"}`
			}
			a := answersLate(t, says(turnBegins, itemIs("completed", item), turnEnds("completed")), confirms)
			id, _ := a.Request()
			a.untilTurnEnds()
			answer := func() { a.Answer(id, "yes") }
			outcome := "yes"
			if item == why {
				answer = func() { a.Answer(id, "", []string{"Because"}) }
				outcome = "answered"
			}
			answer()
			answer()
			a.UntilOutcome(id, outcome)
			a.UntilRefused(conversation.ErrNotWaiting.Error())
			a.letGo()
			if refused {
				if waiting, got := a.Request(); waiting != id || got.Answers != nil || a.Now().Mode != "plan" {
					t.Errorf("%s waits with %+v in mode %s", waiting, got, a.Now().Mode)
				}
			} else {
				a.UntilStatus("idle", "working", "waiting", "idle", "working")
				a.UntilOutcome(id, outcome)
			}
			if got := a.Told("clientUserMessageId", 1); len(got) != 1 {
				t.Errorf("Codex got %q", got)
			}
		}
	}
}

func TestQuestionsThatHoldCodexUp(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Say("input")
	id, got := a.Request()
	want := []conversation.Question{
		{Title: "Colour", Text: "Which colour should the button have?", Options: []conversation.Option{
			{Label: "Red", Detail: "Stands out the most."}, {Label: "Blue", Detail: "Matches the links."},
		}},
		{Title: "Place", Text: "Where should it appear?", Options: []conversation.Option{}},
	}
	if got.Ask != "question" || got.Title != "Codex has questions" || !reflect.DeepEqual(got.Questions, want) {
		t.Errorf("request %+v", got)
	}
	a.Answer(id, "", []string{"Blue"}, []string{"Home", "Menu"})
	a.UntilStatus("idle", "working", "waiting", "working", "done")
	a.checkTold(`"answers"`, `{"id":0,"result":{"answers":{"colour":{"answers":["Blue"]},"place":{"answers":["Home","Menu"]}}}}`)
	a.Check("user input", "request Codex has questions [answered]", "text Thank you, I have your answers.")
}

func TestAMessageWhileQuestionsHoldCodexUp(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.Say("input")
	id, _ := a.Request()
	a.Say("You choose")
	a.UntilOutcome(id, "refused")
	a.Until("an answer to the message", func() bool {
		return a.State.Status == "done" && conversationtest.Words(a.Items[len(a.Items)-1]) == "text You wrote: You choose"
	})
	log := a.Told(`"`, 1)
	answers := slices.Index(log, `{"id":0,"result":{"answers":{}}}`)
	message := slices.IndexFunc(log, func(line string) bool { return strings.Contains(line, "You choose") })
	if answers < 0 || message < answers || len(a.Told(`"answers"`, 1)) != 1 || len(a.Refused) != 0 {
		t.Errorf("Codex got %q, refused %q", log, a.Refused)
	}
}

func TestWhatCannotBeRead(t *testing.T) {
	ask := func(questions string) string {
		return `{"id":3,"method":"item/tool/requestUserInput","params":{"threadId":"t1","turnId":"u1","itemId":"q1","questions":` + questions + `}}`
	}
	for _, line := range []string{
		ask(`"none"`), ask(`[]`), ask(`[{"id":"a","question":" "}]`), ask(`[{"question":"Why?"}]`),
		ask(`[{"id":"a","question":"Password?","isSecret":true}]`),
		itemIs("completed", `{"type":"agentMessage","id":"m1","delivery":"async","questions":[]}`),
		itemIs("completed", `{"type":"agentMessage","id":"m1","delivery":"async","questions":[{"name":"Why?"}]}`),
		`{"id":3,"method":"item/permissions/requestApproval","params":{"threadId":"t1","permissions":{"network":{"enabled":true}}}}`,
	} {
		a := asking(t, line)
		a.Until("waiting", func() bool { return a.State.Status == "waiting" })
		a.Check("notice " + doesNotKnow + " (offers terminal)")
		if err := a.adapter.Answer(a.Items[0].ID, conversation.Answer{Choice: "allow", Answers: [][]string{{"x"}}}); err != conversation.ErrNoChoice {
			t.Errorf("error %v", err)
		}
		a.checkTold(`"id":3`)
	}
}

func TestAPlan(t *testing.T) {
	const plan = "# Three columns\n\n1. Change the grid in `layout.go`.\n2. Update the brief.\n3. Run the tests."
	for _, before := range []string{"on-request/workspace-write", "never/danger-full-access"} {
		a := standinWithLog(t, conversation.Start{Mode: before})
		a.Tell(conversation.FromApp{T: "mode", Value: "plan"})
		a.Say("plan")
		id, got := a.Request()
		if got.Ask != "plan" || got.Title != "Codex has a plan" || got.Text != plan ||
			!slices.Equal(conversationtest.Labels(got.Choices), []string{"yes: Yes, implement this plan", "keep: Keep planning"}) {
			t.Errorf("request %+v", got)
		}
		a.UntilStatus("idle", "working", "waiting")
		a.CheckTurns(0)
		a.Answer(id, "allow")
		a.UntilRefused(conversation.ErrNoChoice.Error())
		a.Answer(id, "yes")
		a.Until("the end", func() bool { return a.State.Status == "done" })
		a.CheckTurns(1)
		if mode := a.Now().Mode; mode != before {
			t.Errorf("mode %s, want %s", mode, before)
		}
		a.Check("user plan", "request Codex has a plan [yes]", "text You wrote: Implement the plan.")
		started := a.Told("turn/start", 2)
		if len(started) != 2 || !strings.Contains(started[1], `"text":"Implement the plan."`) || !strings.Contains(a.overrides(2)[1], `"collaborationMode":{"mode":"default"`) {
			t.Errorf("Codex got %q", started)
		}
		a.Tell(conversation.FromApp{T: "restart"})
		a.Until("the restart", func() bool { return a.State.Status == "idle" })
		a.Check("user plan", "text "+plan, "text You wrote: Implement the plan.")
	}
}

func inU2(line string) string { return strings.ReplaceAll(line, "u1", "u2") }

const aPlan = `{"type":"plan","id":"m1","text":"Do it"}`

// A card that only a message answers is settled once Codex has answered
// turn/start, here after the turn.
func TestATurnThatEndsBeforeTheCardThatBeganItIsSettled(t *testing.T) {
	for _, c := range []struct {
		name, item, outcome string
		answer              func(a app, id string)
	}{
		{"plan", aPlan, "yes", func(a app, id string) { a.Answer(id, "yes") }},
		{"question", why, "answered", func(a app, id string) { a.Answer(id, "", []string{"Because"}) }},
		{"message instead of a plan's answer", aPlan, "refused", func(a app, _ string) { a.Say("No") }},
		{"message instead of a question's answer", why, "refused", func(a app, _ string) { a.Say("No") }},
	} {
		a := open(t, conversationtest.Script(t, begins+says(turnBegins, itemIs("completed", c.item), turnEnds("completed"))+
			"read message\n"+says(inU2(turnBegins), inU2(turnEnds("completed")), `{"id":6,"result":{"turn":{"id":"u2"}}}`)+
			`read start; echo '{"id":7,"result":{"thread":{"id":"t2"},"model":"big"}}'; exec cat >log`), conversation.Start{})
		id, _ := a.Request()
		a.untilTurnEnds()
		a.CheckTurns(0)
		c.answer(a, id)
		a.UntilOutcome(id, c.outcome)
		a.afterThat()
		if now := a.Now(); now.Status != "done" || now.Turns != 1 {
			t.Errorf("%s: %s after %d turns", c.name, now.Status, now.Turns)
		}
		a.cleared()
		a.Say("after")
		if got := a.Told("turn/start", 1); !strings.Contains(got[0], `"threadId":"t2"`) {
			t.Errorf("%s: after the clear Codex got %s", c.name, got)
		}
	}
}

func TestATurnThatEndsWhileARefusedAnswerWaitsAgain(t *testing.T) {
	for _, late := range []bool{false, true} {
		a := open(t, conversationtest.Script(t, begins+says(turnBegins, itemIs("completed", aPlan), turnEnds("completed"))+
			"read message\n"+conversationtest.WaitFor("go")+says(`{"id":6,"error":{"code":-32600,"message":"not now"}}`)+
			conversationtest.WaitFor("refused")+says(inU2(turnBegins), inU2(turnEnds("completed")), `{"method":"warning","params":{"threadId":"t1","message":"After it"}}`)+
			"exec cat >log"), conversation.Start{})
		id, _ := a.Request()
		if late {
			a.adapter.patience = 50 * time.Millisecond
			a.Answer(id, "yes")
			a.UntilOutcome(id, "yes")
			a.letGo()
			a.UntilOutcome(id, "")
		} else {
			a.letGo()
			a.Answer(id, "yes")
			a.UntilRefused("not now")
		}
		a.create("refused")
		a.Until("the end of the second turn", func() bool { return a.Items[len(a.Items)-1].Text == "After it" })
		a.Answer(id, "keep")
		a.UntilOutcome(id, "keep")
		a.afterThat()
		if now := a.Now(); now.Status != "idle" || now.Turns != 0 {
			t.Errorf("late %v: %s after %d turns", late, now.Status, now.Turns)
		}
	}
}

func (a app) untilTurnEnds() {
	a.T.Helper()
	a.Until("the end of the turn", func() bool {
		a.adapter.run.mu.Lock()
		defer a.adapter.run.mu.Unlock()
		return a.adapter.run.turn == ""
	})
}

func TestAPlanThatIsNotImplemented(t *testing.T) {
	a := standinWithLog(t, conversation.Start{Mode: "plan"})
	a.Say("plan")
	first, _ := a.Request()
	a.Answer(first, "keep")
	a.UntilStatus("idle", "working", "waiting", "idle")
	a.Say("plan")
	second, _ := a.Request()
	a.Say("Four columns")
	a.UntilOutcome(second, "refused")
	a.Until("the answer", func() bool { return a.State.Status == "done" })
	a.Say("plan")
	third, _ := a.Request()
	a.Tell(conversation.FromApp{T: "stop"})
	a.UntilOutcome(third, "cancelled")
	a.Until("the end", func() bool { return a.State.Status == "idle" })
	if mode := a.Now().Mode; mode != "plan" || slices.ContainsFunc(a.Told("turn/start", 4), func(line string) bool { return strings.Contains(line, implement) }) {
		t.Errorf("mode %s, Codex got %q", mode, a.Told("turn/start", 4))
	}
}

func TestAPlanOfAStoppedTurnIsNotOffered(t *testing.T) {
	a := asking(t, itemIs("completed", `{"type":"plan","id":"u1-plan","text":"Do it"}`), turnEnds("interrupted"))
	a.UntilStatus("idle", "working", "idle")
	a.Check("notice Stopped", "text Do it")
}

func TestAPlanThatCodexDoesNotStartOn(t *testing.T) {
	a := open(t, conversationtest.Script(t, begins+says(turnBegins, itemIs("completed", `{"type":"plan","id":"u1-plan","text":"Do it"}`), turnEnds("completed"))+
		`read message; echo '{"id":6,"error":{"code":-32600,"message":"not now"}}'; exec cat >log`), conversation.Start{Mode: "plan"})
	id, _ := a.Request()
	a.Answer(id, "yes")
	a.UntilRefused("not now")
	if waiting, _ := a.Request(); waiting != id || a.Now().Mode != "plan" {
		t.Errorf("%s waits in mode %s", waiting, a.Now().Mode)
	}
}

func TestStopRefusesWhatWaits(t *testing.T) {
	a := asking(t, asksToRun("0", "c1", "ls"),
		`{"id":1,"method":"item/tool/requestUserInput","params":{"questions":[{"id":"a","question":"Why?"}]}}`,
		`{"id":2,"method":"hologram/request","params":{}}`, itemIs("completed", why))
	a.Until("all four", func() bool { return len(a.Items) == 4 })
	a.Tell(conversation.FromApp{T: "stop"})
	a.UntilStatus("idle", "working", "waiting", "working")
	got := a.Told(`"id":`, 4)
	if !strings.Contains(got[0], "turn/interrupt") {
		t.Errorf("Codex first got %s", got[0])
	}
	slices.Sort(got)
	want := []string{`{"error":{"code":-32601,"message":"AgentMon does not answer this."},"id":2}`, `{"id":0,"result":{"decision":"decline"}}`, `{"id":1,"result":{"answers":{}}}`}
	if len(got) != 4 || !slices.Equal(got[:3], want) {
		t.Errorf("Codex got %q", got)
	}
	for _, i := range []int{0, 1, 3} {
		if outcome := a.Items[i].Request.Outcome; outcome != "cancelled" {
			t.Errorf("%s is %q", a.Items[i].Request.Title, outcome)
		}
	}
}

func TestCloseCancelsWhatWaits(t *testing.T) {
	a := asking(t, asksToRun("0", "c1", "ls"))
	id, _ := a.Request()
	a.adapter.Close()
	a.UntilOutcome(id, "cancelled")
	if err := a.adapter.Answer(id, conversation.Answer{Choice: "allow"}); err != conversation.ErrNotWaiting {
		t.Errorf("error %v", err)
	}
}

func TestAnAnswerThatCodexDoesNotGet(t *testing.T) {
	for _, line := range []string{asksToRun("0", "c1", "ls"), itemIs("completed", why)} {
		a := open(t, conversationtest.Script(t, begins+"exec </dev/null; "+says(turnBegins, line)+"exec sleep 60"), conversation.Start{})
		id, got := a.Request()
		if got.Ask == "question" {
			a.Answer(id, "", []string{"Because"})
		} else {
			a.Answer(id, "allow")
		}
		a.UntilRefused("Codex is not running.")
		if waiting, got := a.Request(); waiting != id || got.Answers != nil {
			t.Errorf("%s waits with %+v", waiting, got)
		}
	}
}

func TestInTerminal(t *testing.T) {
	for _, c := range []struct {
		start conversation.Start
		want  string
	}{
		{conversation.Start{ID: "1", Model: "big", Mode: "on-request/workspace-write"}, "codex resume 1 -a on-request -s workspace-write -m big"},
		{conversation.Start{Model: "big", Mode: "never/danger-full-access"}, "codex -a never -s danger-full-access -m big"},
		{conversation.Start{ID: "1", Model: "big", Effort: "high"}, "codex resume 1 -m big -c model_reasoning_effort=high"},
		{conversation.Start{ID: "1", Mode: "plan"}, "codex resume 1 -a on-request -s read-only"},
		{conversation.Start{ID: "1", Mode: "granular/workspace-write"}, "codex resume 1"},
		{conversation.Start{ID: "1", Mode: "never/external-sandbox"}, "codex resume 1"},
		{conversation.Start{}, "codex"},
	} {
		if got := strings.Join(InTerminal(c.start), " "); got != c.want {
			t.Errorf("%+v gives %s, want %s", c.start, got, c.want)
		}
	}
}
