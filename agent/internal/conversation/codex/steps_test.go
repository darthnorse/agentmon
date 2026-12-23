package codex

import (
	"encoding/json"
	"testing"

	"agentmon/agent/internal/conversation"
)

func TestItemsBecomeSteps(t *testing.T) {
	for _, c := range []struct{ item, verb, title, state, output string }{
		{`{"type":"commandExecution","command":"/bin/bash -lc 'a && b'","commandActions":[{"type":"read","command":"a","name":"x"},{"type":"unknown","command":"b"}],"status":"completed","aggregatedOutput":"done\n"}`, "run", "a && b", "done", "done\n"},
		{`{"type":"commandExecution","command":"ls","commandActions":[],"status":"declined"}`, "run", "ls", "failed", ""},
		{`{"type":"commandExecution","command":"ls docs","commandActions":[{"type":"listFiles","command":"ls docs","path":"docs"}],"status":"completed"}`, "run", "ls docs", "done", ""},
		{`{"type":"fileChange","changes":[{"path":"/work/a.go"},{"path":"/work/b.go"}],"status":"failed"}`, "edit", "a.go, b.go", "failed", ""},
		{`{"type":"mcpToolCall","server":"files","tool":"export","status":"completed","result":{"content":[{"type":"text","text":"one"},{"type":"image"},{"type":"text","text":"two"}]}}`, "other", "files: export", "done", "one\ntwo"},
		{`{"type":"mcpToolCall","server":"files","tool":"export","status":"failed","error":{"message":"No such file"}}`, "other", "files: export", "failed", "No such file"},
		{`{"type":"dynamicToolCall","tool":"look","status":"completed"}`, "other", "look", "done", ""},
		{`{"type":"webSearch","query":"left pad","action":{"type":"search"}}`, "web", "left pad", "done", ""},
		{`{"type":"webSearch","query":"","action":{"type":"openPage","url":"https://example.com"}}`, "web", "https://example.com", "done", ""},
		{`{"type":"webSearch","query":"","action":null}`, "web", "web search", "done", ""},
		{`{"type":"imageView","path":"/work/a.png"}`, "read", "a.png", "done", ""},
		{`{"type":"imageGeneration","status":"completed"}`, "other", "image", "done", ""},
	} {
		var i item
		json.Unmarshal([]byte(c.item), &i)
		i.ID = "i1"
		var got []conversation.Item
		s := newItems(func(item conversation.Item) { got = append(got, item) })
		s.completed("u1", i)
		if len(got) != 2 || got[0].Step.State != "running" || got[1].ID != "i1" {
			t.Errorf("%s: %+v", c.item, got)
			continue
		}
		if step := got[1].Step; step.Verb != c.verb || step.Title != c.title || step.State != c.state || step.Output != c.output {
			t.Errorf("%s: %+v", c.item, step)
		}
	}
}

func TestTheShellAroundACommand(t *testing.T) {
	for command, want := range map[string]string{
		`/bin/zsh -lc 'touch a.txt'`:                      `touch a.txt`,
		`/usr/bin/bash -c pwd`:                            `pwd`,
		`/bin/bash -lc "printf '%s' 'a' > \"b\" \$c \\d"`: `printf '%s' 'a' > "b" $c \d`,
		`/bin/sh -c "echo '"'$HOME'"'"`:                   `echo '$HOME'`,
		"/bin/zsh -lc 'a\nb'":                             "a\nb",
		// Not sure, so whole.
		`/tmp/zsh -lc ls`:           `/tmp/zsh -lc ls`,
		`zsh -lc ls`:                `zsh -lc ls`,
		`/bin/zsh -lc ls -a`:        `/bin/zsh -lc ls -a`,
		`/bin/zsh -lc 'ls' ; rm a`:  `/bin/zsh -lc 'ls' ; rm a`,
		`/bin/zsh -lc "ls $(rm a)"`: `/bin/zsh -lc "ls $(rm a)"`,
		`/bin/zsh -lc ls;rm`:        `/bin/zsh -lc ls;rm`,
		`/bin/zsh -lc 'ls`:          `/bin/zsh -lc 'ls`,
		`/bin/zsh -lc ''`:           `/bin/zsh -lc ''`,
		`A=1 /bin/zsh -lc ls`:       `A=1 /bin/zsh -lc ls`,
		`/bin/zsh -ic ls`:           `/bin/zsh -ic ls`,
		`ls`:                        `ls`,
	} {
		if got := unwrapped(command); got != want {
			t.Errorf("%s is shown as %s, want %s", command, got, want)
		}
	}
}

func TestItemsThatAreNotShown(t *testing.T) {
	for _, kind := range []string{"reasoning", "sleep", "hookPrompt", "contextCompaction", "enteredReviewMode", "functionCallOutput", "hologram", ""} {
		s := newItems(func(item conversation.Item) { t.Errorf("%s: %+v", kind, item) })
		s.started("u1", item{Type: kind, ID: "i1"})
		s.completed("u1", item{Type: kind, ID: "i1"})
	}
}

func TestHelpersOfAnOlderCodex(t *testing.T) {
	var got []string
	s := newItems(func(item conversation.Item) { got = append(got, item.ID+" "+item.Step.State+" "+item.Step.Title) })
	for _, text := range []string{
		`{"type":"collabAgentToolCall","id":"i1","tool":"spawnAgent","status":"completed","receiverThreadIds":["h1"],"agentsStates":{"h1":{"status":"pendingInit"}}}`,
		`{"type":"collabAgentToolCall","id":"i2","tool":"spawnAgent","status":"completed","receiverThreadIds":["h2"],"agentsStates":{"h2":{"status":"running"}}}`,
		`{"type":"collabAgentToolCall","id":"i3","tool":"wait","status":"completed","receiverThreadIds":["h1"],"agentsStates":{"h1":{"status":"completed"}}}`,
		`{"type":"collabAgentToolCall","id":"i4","tool":"wait","status":"completed","receiverThreadIds":["h2"],"agentsStates":{"h2":{"status":"errored"}}}`,
	} {
		var i item
		json.Unmarshal([]byte(text), &i)
		s.started("u1", i)
		s.completed("u1", i)
	}
	want := []string{"i1 running 1 helper", "i1 running 2 helpers", "i1 running 2 helpers", "i1 failed 2 helpers"}
	if len(got) != len(want) {
		t.Fatalf("got %q", got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("got %q, want %q", got, want)
		}
	}
}
