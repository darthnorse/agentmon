package claude

import (
	"encoding/json"
	"testing"

	"agentmon/agent/internal/conversation"
)

func TestToolsBecomeSteps(t *testing.T) {
	for _, c := range []struct{ tool, input, verb, title string }{
		{"Write", `{"file_path":"/work/a/new.go","content":"x"}`, "edit", "new.go"},
		{"NotebookEdit", `{"notebook_path":"/work/data.ipynb"}`, "edit", "data.ipynb"},
		{"Glob", `{"pattern":"**/*.go"}`, "search", "**/*.go"},
		{"WebFetch", `{"url":"https://example.com","prompt":"Read"}`, "web", "https://example.com"},
		{"WebSearch", `{"query":"left pad"}`, "web", "left pad"},
		{"Task", `{"description":"Look"}`, "helper", "1 helper"},
		{"mcp__files__export", `{"command":["an","array"]}`, "other", "mcp__files__export"},
	} {
		var got conversation.Item
		s := newSteps(func(item conversation.Item) { got = item })
		b := block{ID: "t1", Name: c.tool}
		json.Unmarshal([]byte(c.input), &b.Input)
		s.use(b)
		if got.ID != "t1" || got.Kind != "step" || got.Step.Verb != c.verb || got.Step.Title != c.title || got.Step.State != conversation.StepRunning {
			t.Errorf("%s: %+v %+v", c.tool, got, got.Step)
		}
	}
}

func TestResultsOfTools(t *testing.T) {
	for _, c := range []struct {
		name, content, detail string
		isError               bool
		output, diff          string
	}{
		{name: "a new file", content: `"File created"`, detail: `{"type":"create","filePath":"/work/a.txt","content":"one\ntwo\n","structuredPatch":[]}`,
			diff: "@@ -0,0 +1,2 @@\n+one\n+two\n"},
		{name: "a refused call", content: `"<tool_use_error>File has not been read yet.</tool_use_error>"`, detail: `"Error"`, isError: true,
			output: "File has not been read yet."},
		{name: "blocks", content: `[{"type":"text","text":"one"},{"type":"image"},{"type":"text","text":"two"}]`, output: "one\ntwo"},
	} {
		var got conversation.Item
		s := newSteps(func(item conversation.Item) { got = item })
		s.use(block{ID: "t1", Name: "Write"})
		s.result(block{ToolUseID: "t1", Content: json.RawMessage(c.content), IsError: c.isError}, json.RawMessage(c.detail))
		diff := ""
		for _, change := range got.Step.Changes {
			diff += change.Diff
		}
		if (got.Step.State == conversation.StepFailed) != c.isError || got.Step.Output != c.output || diff != c.diff {
			t.Errorf("%s: %+v", c.name, got.Step)
		}
	}
}

func TestHelpersWithSomethingBetweenAreTwoSteps(t *testing.T) {
	titles := map[string]string{}
	s := newSteps(func(item conversation.Item) { titles[item.ID] = item.Step.Title })
	s.use(block{ID: "t1", Name: "Agent"})
	s.use(block{ID: "t2", Name: "Read"})
	s.use(block{ID: "t3", Name: "Agent"})
	s.use(block{ID: "t4", Name: "Agent"})
	if len(titles) != 3 || titles["t1"] != "1 helper" || titles["t3"] != "2 helpers" {
		t.Errorf("got %v", titles)
	}
}
