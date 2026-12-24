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
	"agentmon/agent/internal/conversation/conversationtest"
)

func store(t *testing.T, home, id, lines string) {
	t.Helper()
	folder := filepath.Join(home, "projects", "-work")
	if err := os.MkdirAll(folder, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(folder, id+".jsonl"), []byte(lines), 0o600); err != nil {
		t.Fatal(err)
	}
}

func fixture(t *testing.T, name string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join("..", "testdata", "claude", "history", name+".jsonl"))
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func TestHistory(t *testing.T) {
	for _, c := range []struct {
		name, folder string
		want         []string
	}{
		{"steps", "/work", []string{
			"u1 user Make it three columns",
			"m1 text I will look first.",
			"t1 step read, done: brief.md [1\ttwo]",
			"t2 step run, failed: ls missing.txt [Exit code 1]",
			"u2 user And make them wide",
			"m2 text Now the change.",
			"t3 step edit, done: brief.md [@@ -1,1 +1,1 @@\n-two\n+three\n]",
			"m3 text Three columns.",
			"m3/2 text And they are wide.",
			"u3 user Try\nagain",
			"a9 notice You've hit your session limit (offers terminal)",
			"u4 user One more",
		}},
		{"helpers", "/work", []string{
			"u1 user Ask two helpers, then two more",
			"t1 step helper, done: 2 helpers []",
			"m2 text They are at work.",
			"m3 text Both are back.",
			"t3 step helper, failed: 1 helper []",
			"t4 step helper, failed: 1 helper []",
		}},
		{"rewound", "/work", []string{
			"u1 user Name a colour",
			"m1 text Red.",
			"u3 user A darker one",
			"m3 text Burgundy.",
		}},
		{"compacted", "/work", []string{
			"u1 user Name a colour",
			"m1 text Red.",
			"u2 user Another one",
			"m2 text Green.",
		}},
		{"compacted-kept", "/work", []string{
			"u1 user Name a colour",
			"m1 text Red.",
			"u2 user Another one",
			"m2 text Green.",
			"u3 user A last one",
			"m3 text Blue.",
		}},
		{"asked", "/work", []string{
			"u1 user Make a button",
			"request/t1 text Which colour?\n\nBlue\n\nWhere?\n\nHome, Menu",
			"request/t2 text Which size?",
			"u2 user Small, and make a plan",
			"request/t3 text # A small button",
			"m4 text I will.",
		}},
		{"skipped", "/work/first", []string{
			"u1 user Hello",
			"m1 text Hello.",
			"u2 user /review the last change",
			"u3 user /model",
			"a2 text Set the model",
			"u4 user ! ls",
			"m2 text No response requested.",
			"u5 user <b> is a tag",
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			home := t.TempDir()
			store(t, home, "s1", fixture(t, c.name))
			os.WriteFile(filepath.Join(home, "projects", "!a file"), nil, 0o600)
			items, folder, err := history(home, "s1")
			if err != nil || folder != c.folder {
				t.Errorf("folder %q, error %v", folder, err)
			}
			var got []string
			for _, item := range items {
				line := item.ID + " " + conversationtest.Words(item)
				if s := item.Step; s != nil {
					shown := s.Output
					for _, change := range s.Changes {
						shown += change.Diff
					}
					line += " [" + shown + "]"
				}
				got = append(got, line)
			}
			if !slices.Equal(got, c.want) {
				t.Errorf("got\n  %s\nwant\n  %s", strings.Join(got, "\n  "), strings.Join(c.want, "\n  "))
			}
		})
	}
}

func TestHistoryWithAVeryLongLine(t *testing.T) {
	home := t.TempDir()
	text, _ := json.Marshal(strings.Repeat("long ", 1<<20))
	store(t, home, "s1", fmt.Sprintf(`{"type":"user","uuid":"u1","message":{"content":%s}}
{"type":"user","uuid":"u2","parentUuid":"u1","message":{"content":"short"}}
`, text))
	items, _, err := history(home, "s1")
	if err != nil || len(items) != 2 || len(items[0].Text) < 5<<20-1 || items[1].Text != "short" {
		t.Errorf("%d items, error %v", len(items), err)
	}
}

func TestResumedConversationsLookAsTheyDidLive(t *testing.T) {
	for _, message := range []string{"hello", "steps", "helpers", "wakes", "limit", "signin", "context", "long"} {
		t.Run(message, func(t *testing.T) {
			live := open(t, conversationtest.Claude, conversation.Start{})
			turns := uint64(1)
			if message == "helpers" || message == "wakes" {
				turns = 2
			}
			id := live.Say(message)
			live.Until("the end", func() bool { return live.State.Turns == turns })
			live.adapter.Close()

			resumed := open(t, conversationtest.Claude, conversation.Start{ID: live.Now().ID, Folder: t.TempDir()})
			want, _ := filepath.EvalSymlinks(live.Folder)
			if got := resumed.Now().Folder; got != want {
				t.Errorf("it runs in %s, not in %s", got, want)
			}
			if !reflect.DeepEqual(resumed.Items, live.Items) {
				t.Errorf("shows\n  %q\nwant\n  %q", resumed.Shown(), live.Shown())
			}

			resumed.Tell(conversation.FromApp{T: "send", ID: id, Text: message})
			resumed.Say("hello")
			resumed.Until("the answer", func() bool { return resumed.State.Turns == 1 })
			if got := resumed.Shown(); len(got) != len(live.Items)+2 || got[len(got)-1] != "text You wrote: hello" {
				t.Errorf("shows %q", got)
			}
		})
	}
}

func TestStartingAgainKeepsTheOrderOfTheHistory(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	folder := t.TempDir()
	store(t, os.Getenv("CLAUDE_CONFIG_DIR"), "s1", strings.ReplaceAll(fixture(t, "steps"), `"/work"`, fmt.Sprintf("%q", folder)))

	c := conversation.New("claude", time.Now)
	for _, item := range []conversation.Item{
		{ID: "u1", Kind: "user", Text: "Make it three columns"},
		{ID: "u2", Kind: "user", Text: "And make them wide", Unread: true},
		{ID: "t1", Kind: "step", Step: &conversation.Step{State: conversation.StepFailed}},
		{ID: "n1", Kind: "notice", Text: "Claude ended"},
	} {
		c.Put(item)
	}
	a := New(c, conversationtest.Script(t, "exec cat >/dev/null"))
	defer a.Close()
	if err := a.Start(t.Context(), conversation.Start{ID: "s1"}); err != nil {
		t.Fatal(err)
	}
	seen := conversationtest.Serve(t, c, a)
	seen.Check(
		"user Make it three columns",
		"text I will look first.",
		"step read, done: brief.md",
		"step run, failed: ls missing.txt",
		"user And make them wide",
		"text Now the change.",
		"step edit, done: brief.md",
		"text Three columns.",
		"text And they are wide.",
		"user Try\nagain",
		"notice You've hit your session limit (offers terminal)",
		"user One more",
		"notice Claude ended",
	)
}

func TestStartingAgainDoesNotDoubleTheOutputOfASlashCommand(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{})
	a.Say("context")
	a.UntilStatus("idle", "working", "done")
	a.Tell(conversation.FromApp{T: "restart"})
	a.UntilStatus("idle", "working", "done", "idle")
	a.Check("user context", "text 12k of 200k tokens are used.")
}

func TestOnlyWhatClaudeNeverGotIsSentAgain(t *testing.T) {
	a := open(t, conversationtest.Script(t, `if [ -e again ]; then read initialize; read line; echo "$line" >passed; exec cat >/dev/null; fi
touch again
for session; do :; done
read initialize; read one; read two
id=$(echo "$one" | sed 's/.*"uuid":"\([^"]*\)".*/\1/')
mkdir -p "$HOME/.claude/projects/-work"
echo '{"type":"user","uuid":"'$id'","message":{"content":"first"},"cwd":"'$PWD'"}' >"$HOME/.claude/projects/-work/$session.jsonl"
echo Broken >&2
exit 1`), conversation.Start{})
	a.Say("first")
	a.Say("second")
	a.UntilStatus("idle", "ended")
	a.Tell(conversation.FromApp{T: "restart"})
	a.UntilStatus("idle", "ended", "idle")
	if passed := conversationtest.Contents(t, filepath.Join(a.Folder, "passed")); !strings.Contains(passed, `"second"`) {
		t.Errorf("Claude got %s", passed)
	}
	a.Check("user first", "user (unread) second", "notice Claude ended: Broken (offers restart)")
}

func TestAnIDWithoutAHistoryStartsFresh(t *testing.T) {
	conversationtest.NewHome(t)
	id := conversation.NewID()
	a := open(t, conversationtest.Claude, conversation.Start{ID: id})
	a.Say("hello")
	a.Until("the reply", func() bool { return a.State.Turns == 1 })
	a.Check("user hello", "text You wrote: hello")
	if now := a.Now().ID; now != id {
		t.Errorf("the id is %s, want %s", now, id)
	}
}

func TestAHistoryThatCannotBeReadEndsTheStart(t *testing.T) {
	conversationtest.NewHome(t)
	projects := filepath.Join(claudeHome(), "projects")
	if err := os.MkdirAll(filepath.Dir(projects), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(projects, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	err := New(conversation.New("claude", time.Now), conversationtest.Claude).Start(t.Context(), conversation.Start{ID: "abc", Folder: t.TempDir()})
	if err == nil || !strings.Contains(err.Error(), projects) {
		t.Errorf("error %v", err)
	}
}
