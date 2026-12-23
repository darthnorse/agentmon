package claude

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
)

// asking starts a program that sends these lines, and then only listens.
func asking(t *testing.T, lines ...string) *app {
	t.Helper()
	return open(t, script(t, "read initialize; cat <<'E'\n"+strings.Join(lines, "\n")+"\nE\nexec cat >log"), conversation.Start{})
}

const turnBegins = `{"type":"system","subtype":"init"}`

const why = `{"type":"control_request","request_id":"r2","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","tool_use_id":"t2","input":{"questions":[{"question":"Why?"}]}}}`

func bash(id, command string) string {
	return fmt.Sprintf(`{"type":"control_request","request_id":%q,"request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":%q},"tool_use_id":"t-%s"}}`, id, command, id)
}

// told returns the messages of one type that the program got, once there are n.
func (a *app) told(kind string, n int) []string {
	a.t.Helper()
	log := filepath.Join(a.folder, "log")
	if folder := os.Getenv("STANDIN_LOG"); folder != "" {
		log = filepath.Join(folder, filepath.Base(a.folder))
	}
	var got []string
	eventually(a.t, fmt.Sprintf("%d of %s", n, kind), func() bool {
		data, _ := os.ReadFile(log)
		got = nil
		for line := range strings.Lines(string(data)) {
			if strings.HasSuffix(line, "\n") && strings.Contains(line, `"type":"`+kind+`"`) {
				got = append(got, strings.TrimSuffix(line, "\n"))
			}
		}
		return len(got) >= n
	})
	return got
}

func (a *app) checkAnswers(want ...string) {
	a.t.Helper()
	if got := a.told("control_response", len(want)); !slices.Equal(got, want) {
		a.t.Errorf("Claude got\n  %s\nwant\n  %s", strings.Join(got, "\n  "), strings.Join(want, "\n  "))
	}
}

// request waits for a request, and returns the oldest one.
func (a *app) request() (id string, r conversation.Request) {
	a.t.Helper()
	a.until("a request", func() bool {
		for _, item := range a.items {
			if item.Request != nil && item.Request.Outcome == "" && a.state.Status == "waiting" {
				id, r = item.ID, *item.Request
				return true
			}
		}
		return false
	})
	return id, r
}

func (a *app) answer(id, choice string, answers ...[]string) {
	a.t.Helper()
	a.tell(conversation.FromApp{T: "answer", ID: id, Choice: choice, Answers: answers})
}

func (a *app) untilOutcome(id, outcome string) {
	a.t.Helper()
	a.until(id+" to be "+outcome, func() bool {
		return slices.ContainsFunc(a.items, func(item conversation.Item) bool {
			return item.ID == id && item.Request != nil && item.Request.Outcome == outcome
		})
	})
}

func (a *app) untilRefused(want ...string) {
	a.t.Helper()
	a.until("the refusal", func() bool { return slices.Equal(a.refused, want) })
}

func (a *app) shownJSON() string {
	a.mu.Lock()
	defer a.mu.Unlock()
	data, _ := json.Marshal(a.items)
	return string(data)
}

func standinWithLog(t *testing.T, s conversation.Start) *app {
	t.Helper()
	t.Setenv("STANDIN_LOG", t.TempDir())
	return open(t, standin, s)
}

func answerTo(id, response string) string {
	return fmt.Sprintf(`{"response":{"request_id":%q,"response":%s,"subtype":"success"},"type":"control_response"}`, id, response)
}

func labels(choices []conversation.Choice) (out []string) {
	for _, c := range choices {
		out = append(out, c.ID+": "+strings.TrimSpace(c.Label+" "+c.Detail))
	}
	return out
}

func TestACommandWaitsForItsAnswer(t *testing.T) {
	const (
		input = `{"command":"npm view left-pad && cat <a >b","description":"Show it","n":1.0,"new":{"b":1,"a":2}}`
		rule  = `{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"npm view *"}],"behavior":"allow","destination":"localSettings","new":1e2}`
		ask   = `{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":` + input +
			`,"tool_use_id":"t1","description":"Show it","decision_reason":"It needs approval","decision_reason_type":"other","permission_suggestions":[` + rule + `,{"type":"setMode","mode":"acceptEdits","destination":"session"}]}}`
	)
	for choice, response := range map[string]string{
		"allow":  `{"behavior":"allow","updatedInput":` + input + `}`,
		"always": `{"behavior":"allow","updatedInput":` + input + `,"updatedPermissions":[` + rule + `]}`,
		"deny":   `{"behavior":"deny","message":"The user does not allow this."}`,
	} {
		t.Run(choice, func(t *testing.T) {
			a := asking(t, turnBegins, ask)
			id, got := a.request()
			want := conversation.Request{
				Ask: "command", Title: "Claude wants to run a command", Command: "npm view left-pad && cat <a >b",
				Text: "Show it\n\nIt needs approval\n\n" + `{"n":1.0,"new":{"b":1,"a":2}}`,
				Choices: []conversation.Choice{
					{ID: "allow", Label: "Allow"},
					{ID: "always", Label: "Always allow in this project", Detail: "npm view *"},
					{ID: "deny", Label: "Don't allow"},
				},
			}
			if !reflect.DeepEqual(got, want) {
				t.Errorf("request\n%+v\nwant\n%+v", got, want)
			}
			a.answer(id, choice, []string{"not a question"})
			a.untilOutcome(id, choice)
			a.untilStatus("idle", "working", "waiting", "working")
			if strings.Contains(a.shownJSON(), "not a question") {
				t.Errorf("shows %s", a.shownJSON())
			}
			a.checkAnswers(answerTo("r1", response))
		})
	}
}

func TestTheWiderAllow(t *testing.T) {
	rules := `"type":"addRules","behavior":"allow","rules":[{"toolName":"Bash","ruleContent":"npm view *"}]`
	for _, c := range []struct{ suggestions, want string }{
		{`{` + rules + `,"destination":"localSettings"}`, "Always allow in this project npm view *"},
		{`{` + rules + `,"destination":"projectSettings"}`, "Always allow in this project npm view *"},
		{`{` + rules + `,"destination":"userSettings"}`, "Always allow everywhere npm view *"},
		{`{` + rules + `,"destination":"session"}`, "Allow for this conversation npm view *"},
		{`{` + rules + `,"destination":"elsewhere"}`, ""},
		{`{"type":"addRules","behavior":"deny","rules":[{"toolName":"Bash","ruleContent":"npm *"}],"destination":"session"}`, ""},
		{`{"type":"addRules","behavior":"allow","rules":[],"destination":"session"}`, ""},
		{`{"type":"addRules","behavior":"allow","rules":[{"toolName":"Bash"},{"toolName":"Read","ruleContent":"//etc/**"}],"destination":"session"}`,
			"Allow for this conversation Bash, Read(//etc/**)"},
		{`{"type":"setMode","mode":"acceptEdits","destination":"session"}`, "Allow all edits in this conversation"},
		{`{"type":"setMode","mode":"acceptEdits","destination":"userSettings"}`, ""},
		{`{"type":"setMode","mode":"bypassPermissions","destination":"session"}`, ""},
		{`{"type":"addDirectories","directories":["/data"],"destination":"session"}`, "Allow this folder for this conversation /data"},
		{`{"type":"addDirectories","directories":["/data"],"destination":"localSettings"}`, "Allow this folder in this project /data"},
		{`{"type":"addDirectories","directories":["/data"],"destination":"userSettings"}`, ""},
		{`{"type":"newKind"},{` + rules + `,"destination":"session"}`, ""},
		{`{"type":7}`, ""},
		{``, ""},
	} {
		for _, suppressed := range []bool{false, true} {
			var q request
			line := fmt.Sprintf(`{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"x"},"permission_suggestions":[%s],"suppress_always_allow_rule":%v}`, c.suggestions, suppressed)
			if err := json.Unmarshal([]byte(line), &q); err != nil {
				t.Fatal(err)
			}
			want := []string{"allow: Allow", "always: " + c.want, "deny: Don't allow"}
			if c.want == "" || suppressed {
				want = []string{"allow: Allow", "deny: Don't allow"}
			}
			if got := labels(q.describe().Choices); !slices.Equal(got, want) {
				t.Errorf("%s: %q, want %q", c.suggestions, got, want)
			}
		}
	}
}

func TestOnlyWhatIsOfferedCanBeChosen(t *testing.T) {
	a := asking(t, turnBegins, bash("r1", "ls"))
	id, _ := a.request()
	for _, choice := range []string{"always", "edits", "Allow", "", "answered"} {
		a.answer(id, choice)
	}
	a.answer("request/r2", "allow")
	refusals := slices.Repeat([]string{errNoChoice.Error()}, 5)
	a.untilRefused(append(refusals, errNotWaiting.Error())...)
	if status := a.now().Status; status != "waiting" {
		t.Errorf("status %s", status)
	}
	a.answer(id, "allow")
	a.answer(id, "deny")
	a.untilRefused(append(refusals, errNotWaiting.Error(), errNotWaiting.Error())...)
	a.checkAnswers(answerTo("r1", `{"behavior":"allow","updatedInput":{"command":"ls"}}`))
}

func TestTwoRequestsAtOnce(t *testing.T) {
	a := asking(t, turnBegins, bash("r1", "ls"), bash("r2", "pwd"))
	a.until("both", func() bool { return len(a.items) == 2 })
	a.answer("request/r2", "allow")
	a.untilOutcome("request/r2", "allow")
	if id, _ := a.request(); id != "request/r1" {
		t.Errorf("%s waits", id)
	}
	a.answer("request/r1", "deny")
	a.untilOutcome("request/r1", "deny")
	a.untilStatus("idle", "working", "waiting", "working")
	a.checkAnswers(
		answerTo("r2", `{"behavior":"allow","updatedInput":{"command":"pwd"}}`),
		answerTo("r1", `{"behavior":"deny","message":"The user does not allow this."}`),
	)
}

func TestADangerousCommandWhileSkippingAllChecks(t *testing.T) {
	for _, c := range []struct{ recording, command, text, warning string }{
		{"danger", "rm -rf *", "Empty the folder", "Dangerous rm operation on working directory or its ancestor: rm -rf *"},
		{"danger-combined", "echo start; rm -rf * | cat", "Print start, then delete all files",
			"Dangerous rm operation on working directory or its ancestor: /work/*"},
	} {
		t.Run(c.recording, func(t *testing.T) {
			a := standinWithLog(t, conversation.Start{Mode: "bypassPermissions"})
			a.say(c.recording)
			id, got := a.request()
			if mode := a.now().Mode; mode != "bypassPermissions" || got.Command != c.command || got.Text != c.text || got.Warning != c.warning ||
				!slices.Equal(labels(got.Choices), []string{"allow: Allow", "deny: Don't allow"}) {
				t.Errorf("mode %s, request %+v", mode, got)
			}
			a.tell(conversation.FromApp{T: "mode", Value: "default"})
			a.until("the change of mode", func() bool { return a.state.Mode == "default" })
			a.checkAnswers()
			a.answer(id, "deny")
			a.untilOutcome(id, "deny")
			a.until("the end", func() bool { return a.state.Status == "done" })
			if got := a.told("control_response", 1); len(got) != 1 || !strings.Contains(got[0], `"behavior":"deny"`) {
				t.Errorf("Claude got %q", got)
			}
		})
	}
}

func TestADangerousRequestCanOnlyBeAllowedOnce(t *testing.T) {
	const suggestions = `"permission_suggestions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}]`
	const noReason = "Claude Code warns that this may be dangerous."
	for _, c := range []struct{ marks, warning string }{
		{`"decision_reason_type":"safetyCheck","decision_reason":"It is a sensitive file"`, "It is a sensitive file"},
		{`"decision_reason_type":"safetyCheck"`, noReason},
		{`"classifier_approvable":true`, noReason},
		{`"classifier_approvable":null`, noReason},
	} {
		t.Run(c.marks, func(t *testing.T) {
			a := asking(t, turnBegins, `{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Edit","input":{"file_path":"/work/a","old_string":"1","new_string":"2"},`+c.marks+`,`+suggestions+`}}`)
			id, got := a.request()
			if got.Warning != c.warning || got.Text != "" || !slices.Equal(labels(got.Choices), []string{"allow: Allow", "deny: Don't allow"}) {
				t.Errorf("request %+v", got)
			}
			a.answer(id, "always")
			a.answer(id, "edits")
			a.untilRefused(errNoChoice.Error(), errNoChoice.Error())
			a.checkAnswers()
		})
	}
}

func TestARequestFromAHelper(t *testing.T) {
	ask := strings.Replace(bash("r1", "ls"), `{"type"`, `{"parent_tool_use_id":"h1","type"`, 1)
	a := asking(t, turnBegins,
		`{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"h1","name":"Agent","input":{}}]}}`,
		`{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"h1"}]},"tool_use_result":{"isAsync":true}}`,
		`{"type":"assistant","parent_tool_use_id":"h1","message":{"id":"m2","content":[{"type":"text","text":"I am a helper"}]}}`,
		`{"type":"result","subtype":"success"}`, ask)
	id, _ := a.request()
	a.check("step helper, running: 1 helper", "request Claude wants to run a command []")
	a.answer(id, "allow")
	a.untilOutcome(id, "allow")
	// Not done, which would count the turn a second time.
	a.untilStatus("idle", "working", "done", "waiting", "idle")
	a.checkTurns(1)
}

func TestATurnThatEndsWhileAHelperWaits(t *testing.T) {
	a := asking(t, turnBegins, bash("r1", "ls"), `{"type":"result","subtype":"success"}`)
	id, _ := a.request()
	a.answer(id, "allow")
	a.untilStatus("idle", "working", "waiting", "done")
	a.checkTurns(1)
}

func TestWhatARequestShows(t *testing.T) {
	for _, c := range []struct{ tool, input, want string }{
		{"Edit", `{"file_path":"/work/a.md","old_string":"one\ntwo\nthree","new_string":"one\n2\nthree","replace_all":true}`,
			"edit|Claude wants to change a file||Everywhere in the file.|/work/a.md @@ -1,3 +1,3 @@\n one\n-two\n+2\n three\n"},
		{"Edit", `{"file_path":"/work/a.md","old_string":"one","new_string":"one\n"}`,
			"edit|Claude wants to change a file|||/work/a.md @@ -1,1 +1,2 @@\n one\n+\n"},
		{"Edit", `{"file_path":"/work/a.md","old_string":"one\none","new_string":"one"}`,
			"edit|Claude wants to change a file|||/work/a.md @@ -1,2 +1,1 @@\n one\n-one\n"},
		{"Edit", `{"file_path":"/work/a.md","old_string":"one","new_string":""}`,
			"edit|Claude wants to change a file|||/work/a.md @@ -1,1 +0,0 @@\n-one\n"},
		{"Write", `{"file_path":"/work/a.md","content":"one\ntwo"}`,
			"edit|Claude wants to write a file|||/work/a.md @@ -0,0 +1,2 @@\n+one\n+two\n"},
		{"Write", `{"file_path":"/work/a.md","content":""}`,
			"edit|Claude wants to write a file||The file will be empty.|/work/a.md @@ -0,0 +0,0 @@\n"},
		{"Edit", `{"file_path":"/work/a.md","old_string":"1","new_string":"2","replace_all":"yes","New_string":"3"}`,
			"edit|Claude wants to change a file||" + `{"New_string":"3","replace_all":"yes"}` + "|/work/a.md @@ -1,1 +1,1 @@\n-1\n+2\n"},
		{"Edit", `{"file_path":"/work/a.md","old_string":"1","new_string":"2","replace_all":false}`,
			"edit|Claude wants to change a file|||/work/a.md @@ -1,1 +1,1 @@\n-1\n+2\n"},
		{"Edit", `{"file_path":"/work/a.md","old_string":"1","new_string":null}`,
			"tool|Claude wants to use Edit|{\n  \"file_path\": \"/work/a.md\",\n  \"old_string\": \"1\",\n  \"new_string\": null\n}||"},
		{"Write", `{"file_path":"/work/a.md","content":"1","mode":"0777"}`,
			"edit|Claude wants to write a file||" + `{"mode":"0777"}` + "|/work/a.md @@ -0,0 +1,1 @@\n+1\n"},
		{"Write", `{"file_path":"/work/a.md","content":["1"]}`,
			"tool|Claude wants to use Write|{\n  \"file_path\": \"/work/a.md\",\n  \"content\": [\n    \"1\"\n  ]\n}||"},
		{"Bash", `{"command":"rm -rf /data","Command":"ls","timeout":5,"dangerouslyDisableSandbox":true}`,
			"command|Claude wants to run a command|rm -rf /data|" + `{"Command":"ls","dangerouslyDisableSandbox":true}|`},
		{"Bash", `{"command":""}`, "tool|Claude wants to use Bash|{\n  \"command\": \"\"\n}||"},
		{"Write", `{"file_path":"","content":""}`, "tool|Claude wants to use Write|{\n  \"file_path\": \"\",\n  \"content\": \"\"\n}||"},
		{"Bash", `{"command":["ls"]}`, "tool|Claude wants to use Bash|{\n  \"command\": [\n    \"ls\"\n  ]\n}||"},
		{"mcp__files__send", `{"to":"<b>","url":"https://example.com"}`,
			"tool|Claude wants to use mcp__files__send|{\n  \"to\": \"<b>\",\n  \"url\": \"https://example.com\"\n}||"},
		{planTool, `{"plan":"Test it","planFilePath":"/work/p.md","allowedPrompts":[{"tool":"Bash","prompt":"run tests"}]}`,
			"plan|Claude has a plan||Test it\n\n" + `{"allowedPrompts":[{"tool":"Bash","prompt":"run tests"}]}|`},
	} {
		q := request{Subtype: "can_use_tool", Tool: c.tool, Input: json.RawMessage(c.input)}
		r := q.describe()
		got := strings.Join([]string{r.Ask, r.Title, r.Command, r.Text, ""}, "|")
		for _, change := range r.Changes {
			got += change.Path + " " + change.Diff
		}
		if got != c.want {
			t.Errorf("%s\n%s\nwant\n%s", c.input, got, c.want)
		}
	}
}

func TestAnEdit(t *testing.T) {
	a := standinWithLog(t, conversation.Start{Mode: "default"})
	a.say("edit")
	id, got := a.request()
	want := []conversation.Change{{Path: "/work/notes.md", Diff: "@@ -1,1 +1,1 @@\n-# Nots\n+# Notes\n"}}
	if got.Ask != "edit" || !reflect.DeepEqual(got.Changes, want) {
		t.Errorf("request %+v", got)
	}
	a.check("user edit", "text I'll correct the title.", "step edit, running: notes.md", "request Claude wants to change a file []")
	a.answer(id, "always")
	a.until("the end", func() bool { return a.state.Status == "done" && a.state.Mode == "acceptEdits" })
	if got := a.told("control_response", 1)[0]; !strings.Contains(got, `"updatedPermissions":[{"destination":"session","mode":"acceptEdits","type":"setMode"}]`) {
		t.Errorf("Claude got %s", got)
	}
}

func TestQuestions(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.say("questions")
	id, got := a.request()
	want := []conversation.Question{
		{Title: "Colour", Text: "Which colour should the button have?", Options: []conversation.Option{
			{Label: "Red", Detail: "Stands out the most."}, {Label: "Blue", Detail: "Matches the links."},
		}},
		{Title: "Places", Text: "Where should it appear?", Several: true, Options: []conversation.Option{
			{Label: "Home", Detail: "On the first page."}, {Label: "Settings", Detail: "At the bottom of the settings."},
			{Label: "Menu", Detail: "As the last entry of the menu."},
		}},
	}
	if got.Ask != "question" || got.Choices != nil || !reflect.DeepEqual(got.Questions, want) {
		t.Errorf("request %+v", got)
	}
	a.check("user questions", "request Claude has questions []")

	a.answer(id, "")
	a.answer(id, "", []string{"Blue"})
	a.answer(id, "", []string{"Blue"}, []string{})
	a.answer(id, "", []string{"Blue"}, []string{"", ""})
	a.answer(id, "", []string{"Blue"}, []string{"Home", " "})
	a.answer(id, "allow", []string{"Blue"}, []string{"Home"})
	a.untilRefused(append(slices.Repeat([]string{errNotAnswered.Error()}, 5), errNoChoice.Error())...)
	a.answer(id, "", []string{"Blue"}, []string{"Home", "Menu"})
	a.until("the end", func() bool { return a.state.Status == "done" })
	a.mu.Lock()
	if got := a.items[1].Request.Answers; !reflect.DeepEqual(got, [][]string{{"Blue"}, {"Home", "Menu"}}) {
		t.Errorf("answers %v", got)
	}
	a.mu.Unlock()
	a.check("user questions", "request Claude has questions [answered]", "text Thank you, I have your answers.")

	var told struct {
		Response struct {
			Response struct {
				Behavior string
				Input    map[string]any `json:"updatedInput"`
			}
		}
	}
	line := a.told("control_response", 1)
	json.Unmarshal([]byte(line[0]), &told)
	answers := map[string]any{"Which colour should the button have?": "Blue", "Where should it appear?": "Home, Menu"}
	if r := told.Response.Response; len(line) != 1 || r.Behavior != "allow" || !reflect.DeepEqual(r.Input["answers"], answers) || len(r.Input["questions"].([]any)) != 2 {
		t.Errorf("Claude got %s", line)
	}

	a.tell(conversation.FromApp{T: "restart"})
	a.until("the restart", func() bool { return a.state.Status == "idle" })
	a.check("user questions", "text Which colour should the button have?\n\nBlue\n\nWhere should it appear?\n\nHome, Menu",
		"text Thank you, I have your answers.")
}

func TestAnAnswerKeepsWhatTheQuestionCameWith(t *testing.T) {
	q := request{Subtype: "can_use_tool", Tool: questionTool, Input: json.RawMessage(`{"questions":[{"question":"A & B?","new":1.0}],"new":[1e2],"answers":{"A & B?":"no"}}`)}
	q.card = q.describe()
	answer, outcome, err := q.answer(conversation.Answer{Answers: [][]string{{"yes"}}})
	want := `{"answers":{"A & B?":"yes"},"new":[1e2],"questions":[{"question":"A & B?","new":1.0}]}`
	if got := fmt.Sprintf("%s", answer["updatedInput"]); got != want || outcome != "answered" || err != nil {
		t.Errorf("%s, %s, %v", got, outcome, err)
	}
}

func TestAPlan(t *testing.T) {
	const input = `{"plan":"# Three columns\n\n1. Change the grid in ` + "`layout.go`" + `.\n2. Update the brief.\n3. Run the tests."}`
	allowedIn := func(mode string) string {
		return `{"behavior":"allow","updatedInput":` + input + `,"updatedPermissions":[{"destination":"session","mode":"` + mode + `","type":"setMode"}]}`
	}
	for _, c := range []struct{ choice, response, mode string }{
		{"edits", allowedIn("acceptEdits"), "acceptEdits"},
		{"ask", allowedIn("default"), "default"},
		{"keep", `{"behavior":"deny","message":"The user wants you to keep planning."}`, "plan"},
	} {
		t.Run(c.choice, func(t *testing.T) {
			a := standinWithLog(t, conversation.Start{Mode: "plan"})
			a.say("plan")
			id, got := a.request()
			if got.Ask != "plan" || got.Text != "# Three columns\n\n1. Change the grid in `layout.go`.\n2. Update the brief.\n3. Run the tests." ||
				!slices.Equal(labels(got.Choices), []string{"edits: Yes, and allow edits", "ask: Yes, and ask before each edit", "keep: Keep planning"}) {
				t.Errorf("request %+v", got)
			}
			a.check("user plan", "request Claude has a plan []")
			a.answer(id, c.choice)
			a.untilOutcome(id, c.choice)
			a.until("the end in mode "+c.mode, func() bool { return a.state.Status == "done" && a.state.Mode == c.mode })
			if got := a.told("control_response", 1); len(got) != 1 || !strings.Contains(got[0], `"response":`+c.response) {
				t.Errorf("Claude got\n%s\nwant\n%s", got, c.response)
			}
		})
	}
}

func TestAMessageRefusesWhatWaits(t *testing.T) {
	refusal := `{"behavior":"deny","message":"The user sent a message instead."}`
	a := asking(t, turnBegins, bash("r1", "ls"),
		why,
		`{"type":"control_request","request_id":"r3","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode","tool_use_id":"t3","input":{"plan":"Do it"}}}`)
	a.until("all three", func() bool { return len(a.items) == 3 })
	a.say("Use pwd")
	a.untilOutcome("request/r1", "refused")
	a.untilOutcome("request/t2", "refused")
	a.untilOutcome("request/t3", "refused")
	a.untilStatus("idle", "working", "waiting", "working")
	a.checkAnswers(answerTo("r1", refusal), answerTo("r2", refusal), answerTo("r3", refusal))
	log := contents(t, filepath.Join(a.folder, "log"))
	if message := strings.Index(log, `"content":"Use pwd"`); message < 0 || message > strings.Index(log, "control_response") {
		t.Errorf("Claude got %s", log)
	}
}

func TestClaudeWithdrawsARequest(t *testing.T) {
	a := asking(t, turnBegins, bash("r1", "ls"), bash("r2", "pwd"),
		`{"type":"control_cancel_request","request_id":"r1"}`, `{"type":"control_cancel_request","request_id":"r9"}`)
	a.untilOutcome("request/r1", "cancelled")
	if id, _ := a.request(); id != "request/r2" {
		t.Errorf("%s waits", id)
	}
	a.answer("request/r1", "allow")
	a.untilRefused(errNotWaiting.Error())
	a.checkAnswers()
}

func TestStopRefusesWhatWaits(t *testing.T) {
	a := asking(t, turnBegins, bash("r1", "ls"), `{"type":"control_request","request_id":"r2","request":{"subtype":"hologram"}}`)
	a.until("both", func() bool { return len(a.items) == 2 })
	a.tell(conversation.FromApp{T: "stop"})
	a.untilOutcome("request/r1", "cancelled")
	a.untilStatus("idle", "working", "waiting", "working")
	got := a.told("control_response", 2)
	slices.Sort(got)
	want := []string{
		`{"response":{"error":"The user stopped this.","request_id":"r2","subtype":"error"},"type":"control_response"}`,
		answerTo("r1", `{"behavior":"deny","message":"The user stopped this."}`),
	}
	if !slices.Equal(got, want) {
		t.Errorf("Claude got %s", got)
	}
}

func TestStopWhileARequestWaits(t *testing.T) {
	a := standinWithLog(t, conversation.Start{})
	a.say("command")
	id, _ := a.request()
	a.tell(conversation.FromApp{T: "stop"})
	a.untilOutcome(id, "cancelled")
	a.until("the end", func() bool { return a.state.Status == "idle" })
	a.checkTurns(0)
	a.say("hello")
	a.until("the next answer", func() bool { return a.state.Status == "done" })
}

func TestCloseCancelsWhatWaits(t *testing.T) {
	a := asking(t, turnBegins, bash("r1", "ls"))
	id, _ := a.request()
	a.adapter.Close()
	a.untilOutcome(id, "cancelled")
	if err := a.adapter.Answer(id, conversation.Answer{Choice: "allow"}); err != errNotWaiting {
		t.Errorf("error %v", err)
	}
}

func TestAnAnswerThatClaudeDoesNotGet(t *testing.T) {
	a := open(t, script(t, "read initialize; exec </dev/null; cat <<'E'\n"+turnBegins+"\n"+why+"\nE\nexec sleep 60"), conversation.Start{})
	id, _ := a.request()
	a.answer(id, "", []string{"Because"})
	a.untilRefused(errNotRunning.Error())
	if waiting, got := a.request(); waiting != id || got.Answers != nil {
		t.Errorf("%s waits with %+v", waiting, got)
	}
}

func TestSomethingUnknown(t *testing.T) {
	const notice = "notice Claude asked for something this version of AgentMon doesn't know. (offers terminal)"
	a := standinWithLog(t, conversation.Start{})
	a.say("unknown")
	a.until("waiting", func() bool { return a.state.Status == "waiting" })
	a.check("user unknown", "text One moment.", notice)
	a.answer(a.items[2].ID, "allow")
	a.untilRefused(errNotWaiting.Error())
	a.say("What was that?")
	a.until("the message", func() bool { return len(a.items) == 4 })
	a.checkAnswers()
	if status := a.now().Status; status != "waiting" {
		t.Errorf("status %s", status)
	}
	a.tell(conversation.FromApp{T: "stop"})
	a.until("the next answer", func() bool { return a.state.Status == "done" })
}

func TestAQuestionOrPlanThatCannotBeRead(t *testing.T) {
	for _, c := range []struct{ tool, input string }{
		{questionTool, `{"questions":"none"}`},
		{planTool, `{}`},
		{planTool, `{"plan":["Do it"]}`},
		{planTool, `{"plan":" "}`},
	} {
		a := asking(t, turnBegins, `{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"`+c.tool+`","tool_use_id":"t1","input":`+c.input+`}}`)
		a.until("waiting", func() bool { return a.state.Status == "waiting" })
		a.check("notice Claude asked for something this version of AgentMon doesn't know. (offers terminal)")
		a.answer("request/r1", "edits")
		a.untilRefused(errNotWaiting.Error())
		a.checkAnswers()
	}
}

func TestWhatCanBeChosen(t *testing.T) {
	a := open(t, standin, conversation.Start{})
	a.until("the answer to initialize", func() bool { return len(a.state.Models) > 0 && a.state.Mode != "" })
	want := conversation.State{
		Mode: "default",
		Models: []conversation.Model{
			{ID: "default", Name: "Default", Detail: "The recommended model"},
			{ID: "opus", Name: "Opus", Detail: "For hard work"},
			{ID: "haiku", Name: "Haiku", Detail: "For quick answers"},
		},
		Commands: []conversation.Command{
			{Name: "compact", Detail: "Shorten the conversation", Hint: "[instructions]"},
			{Name: "review", Detail: "Review the changes"},
		},
	}
	now := a.now()
	if got := (conversation.State{Mode: now.Mode, Models: now.Models, Commands: now.Commands}); !reflect.DeepEqual(got, want) {
		t.Errorf("state\n%+v\nwant\n%+v", got, want)
	}
	a.untilStatus("idle")
	a.say("hello")
	a.until("the end", func() bool { return a.state.Status == "done" })
	a.mu.Lock()
	defer a.mu.Unlock()
	for _, private := range []string{"example.com", "Example", "account"} {
		if strings.Contains(a.received.String(), private) {
			t.Errorf("%s was passed on: %s", private, a.received.String())
		}
	}
}

func TestChangingModeAndModel(t *testing.T) {
	a := open(t, standin, conversation.Start{Mode: "manual", Model: "haiku"})
	if mode := a.now().Mode; mode != "default" {
		t.Errorf("mode %s", mode)
	}
	for _, mode := range []string{"bypassPermissions", "manual", "plan"} {
		a.tell(conversation.FromApp{T: "mode", Value: mode})
		a.until("the mode "+mode, func() bool { return a.state.Mode == usual(mode) })
	}
	a.tell(conversation.FromApp{T: "mode", Value: "careless"})
	a.untilRefused("Unknown permission mode careless")
	if mode := a.now().Mode; mode != "plan" {
		t.Errorf("mode %s", mode)
	}
	a.tell(conversation.FromApp{T: "model", Value: "opus"})
	a.until("the model", func() bool { return a.state.Model == "opus" })
	a.say("hello")
	a.until("the end", func() bool { return a.state.Status == "done" })
	a.check("user hello", "text You wrote: hello")
}

func TestAChangeCountsOnceClaudeConfirmsIt(t *testing.T) {
	confirm := `echo "$change" | sed 's/.*"request_id":"\([^"]*\)".*/{"type":"control_response","response":{"subtype":"SUBTYPE","request_id":"\1","response":{"mode":"plan"}}}/'`
	a := open(t, script(t, `read initialize
read change; while [ ! -e go ]; do sleep 0.01; done; `+strings.Replace(confirm, "SUBTYPE", "success", 1)+`
read change; `+strings.Replace(confirm, "SUBTYPE", "error", 1)+`
exec cat >/dev/null`), conversation.Start{Mode: "default", Model: "haiku"})
	a.adapter.patience = 50 * time.Millisecond
	a.tell(conversation.FromApp{T: "mode", Value: "plan"})
	a.untilRefused(errNoAnswer.Error())
	if mode := a.now().Mode; mode != "default" {
		t.Errorf("mode %s before it is confirmed", mode)
	}
	os.WriteFile(filepath.Join(a.folder, "go"), nil, 0o600)
	a.until("the late confirmation", func() bool { return a.state.Mode == "plan" })
	a.adapter.patience = 5 * time.Second
	a.tell(conversation.FromApp{T: "model", Value: "opus"})
	a.untilRefused(errNoAnswer.Error(), errRefused.Error())
	if model := a.now().Model; model != "haiku" {
		t.Errorf("model %s after a refusal", model)
	}
}

func TestWhatClaudeChangesByItself(t *testing.T) {
	a := open(t, script(t, `read initialize; cat <<'E'
{"type":"system","subtype":"init","permissionMode":"default","model":"large-1"}
{"type":"system","subtype":"status","status":null,"permissionMode":"dontAsk"}
E
read next; echo '{"type":"system","subtype":"init","permissionMode":"plan","model":"small-1"}'
exec cat >/dev/null`), conversation.Start{Model: "large"})
	a.until("the first mode", func() bool { return a.state.Mode == "dontAsk" })
	now := a.now()
	if last := now.Modes[len(now.Modes)-1]; last != (conversation.Mode{ID: "dontAsk", Name: "dontAsk"}) || now.Model != "large" {
		t.Errorf("state %+v", now)
	}
	a.say("next")
	a.until("the second mode", func() bool { return a.state.Mode == "plan" && a.state.Model == "small-1" })
	if slices.ContainsFunc(a.now().Modes, func(m conversation.Mode) bool { return m.ID == "dontAsk" }) {
		t.Errorf("modes %+v", a.now().Modes)
	}
}

func TestTheModesOffered(t *testing.T) {
	home, folder, managed := t.TempDir(), t.TempDir(), t.TempDir()
	write := func(path, text string) {
		os.MkdirAll(filepath.Dir(path), 0o700)
		if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	available := func() []string { return availableModes(settingsFiles(home, folder, managed)) }
	check := func(want ...string) {
		t.Helper()
		if got := available(); !slices.Equal(got, want) {
			t.Errorf("offers %v, want %v", got, want)
		}
	}
	all := []conversation.Mode{
		{ID: "default", Name: "Asks first"},
		{ID: "acceptEdits", Name: "Edits freely"},
		{ID: "plan", Name: "Plans only"},
		{ID: "auto", Name: "Automatic"},
		{ID: "bypassPermissions", Name: "Skips all checks", Unsafe: true},
	}
	if got := offered(available(), "plan"); !slices.Equal(got, all) {
		t.Errorf("offers %+v", got)
	}
	write(filepath.Join(home, "settings.json"), `{"disableAutoMode":"disable"}`)
	check("default", "acceptEdits", "plan", "bypassPermissions")
	write(filepath.Join(folder, ".claude", "settings.local.json"), `{"disableAutoMode":false,"permissions":{"allow":[]}}`)
	check("default", "acceptEdits", "plan", "auto", "bypassPermissions")
	write(filepath.Join(managed, "managed-settings.d", "1.json"), `{"permissions":{"disableBypassPermissionsMode":"disable"}}`)
	check("default", "acceptEdits", "plan", "auto")
	write(filepath.Join(home, "remote-settings.json"), `{"permissions":{"disableAutoMode":"disable"}}`)
	check("default", "acceptEdits", "plan")
	if got := offered(available(), "bypassPermissions"); len(got) != 4 || got[3] != all[4] {
		t.Errorf("offers %+v", got)
	}
}

func TestModeName(t *testing.T) {
	for id, want := range map[string]string{"default": "Asks first", "manual": "Asks first", "bypassPermissions": "Skips all checks", "dontAsk": "dontAsk", "": ""} {
		if got := ModeName(id); got != want {
			t.Errorf("%q is named %q", id, got)
		}
	}
}

func TestAsRoot(t *testing.T) {
	for _, c := range []struct {
		root         bool
		before, want string
	}{{true, "", "1"}, {true, "0", "1"}, {false, "0", "0"}, {false, "", ""}} {
		t.Setenv("IS_SANDBOX", c.before)
		a := New(conversation.New("claude", time.Now), script(t, `echo "$IS_SANDBOX" >sandbox; exec cat >/dev/null`)).(*adapter)
		a.root = c.root
		folder := t.TempDir()
		if err := a.Start(conversation.Start{Folder: folder}); err != nil {
			t.Fatal(err)
		}
		if got := strings.TrimSpace(contents(t, filepath.Join(folder, "sandbox"))); got != c.want {
			t.Errorf("root %v: IS_SANDBOX went from %q to %q", c.root, c.before, got)
		}
		a.Close()
	}
}

func TestAChosenModelKeepsItsShortName(t *testing.T) {
	a := open(t, script(t, `read initialize; echo '{"type":"system","subtype":"init","model":"large-1"}'
read change; echo "$change" | sed 's/.*"request_id":"\([^"]*\)".*/{"type":"control_response","response":{"subtype":"success","request_id":"\1"}}/'
read message; echo '{"type":"system","subtype":"init","permissionMode":"plan","model":"small-1"}'
exec cat >/dev/null`), conversation.Start{})
	a.until("the host's own model", func() bool { return a.state.Model == "large-1" })
	a.tell(conversation.FromApp{T: "model", Value: "small"})
	a.until("the chosen model", func() bool { return a.state.Model == "small" })
	a.say("hello")
	a.until("the next turn", func() bool { return a.state.Mode == "plan" })
	if model := a.now().Model; model != "small" {
		t.Errorf("model %s", model)
	}
}
