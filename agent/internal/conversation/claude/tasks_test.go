package claude

import (
	"os"
	"path/filepath"
	"testing"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

// saying starts a program that says these lines, and then only listens.
func saying(t *testing.T, lines string) app {
	t.Helper()
	return open(t, conversationtest.Script(t, conversationtest.WhenConnected+"cat <<'E'\n"+lines+"\nE\nexec cat >/dev/null"), conversation.Start{})
}

func TestAHelperThatRunsAgain(t *testing.T) {
	a := saying(t, `{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"a1","task_type":"local_agent","description":"Audit","start_time":1000}]}
{"type":"system","subtype":"task_progress","task_id":"a1","description":"Reading main.go"}
{"type":"system","subtype":"task_updated","task_id":"a1","patch":{"status":"completed","end_time":2000}}
{"type":"system","subtype":"task_notification","task_id":"a1","status":"completed","summary":"All is well"}
{"type":"system","subtype":"background_tasks_changed","tasks":[]}
{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"a1","task_type":"local_agent","description":"Audit","start_time":3000}]}
{"type":"system","subtype":"task_progress","task_id":"a1","description":"Reading go.mod"}`)
	a.UntilTask("Audit", "running", "done", "running")
	a.Until("the progress", func() bool { return a.State.Tasks[0].Activity == "Reading go.mod" })
	if got := a.Now().Tasks; len(got) != 1 || got[0].Started != 3000 || got[0].Ended != 0 {
		t.Errorf("tasks %+v", got)
	}
}

func TestAStoppedHelperHasNoReport(t *testing.T) {
	a := saying(t, `{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"a1","task_type":"local_agent","description":"Audit","start_time":1000}]}
{"type":"system","subtype":"task_progress","task_id":"a1","description":"Reading main.go"}
{"type":"system","subtype":"task_updated","task_id":"a1","patch":{"status":"killed","end_time":2000}}
{"type":"system","subtype":"task_notification","task_id":"a1","status":"stopped","summary":"Audit"}
{"type":"result","subtype":"success"}`)
	a.UntilStatus("idle", "done")
	want := conversation.Task{ID: "a1", Kind: "helper", Title: "Audit", Started: 1000, Ended: 2000, State: "stopped"}
	if got := a.Now().Tasks; len(got) != 1 || got[0] != want {
		t.Errorf("tasks %+v", got)
	}
}

func TestAShellThatMovesToTheBackground(t *testing.T) {
	a := saying(t, `{"type":"assistant","message":{"id":"r1","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make"}}]}}
{"type":"system","subtype":"task_started","task_id":"b1","tool_use_id":"t1","description":"Build","is_backgrounded":false,"task_type":"local_bash"}
{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash","description":"Build","start_time":1000}]}
{"type":"result","subtype":"success"}`)
	a.UntilStatus("idle", "done")
	if got := a.Now().Tasks; len(got) != 1 || got[0].Command != "make" {
		t.Errorf("tasks %+v", got)
	}
}

func TestATaskThatLeavesTheListHasEnded(t *testing.T) {
	const updated, notified = `{"type":"system","subtype":"task_updated","task_id":"b1","patch":{"status":"killed","end_time":2000}}`,
		`{"type":"system","subtype":"task_notification","task_id":"b1","status":"failed","summary":"Build"}`
	for reports, states := range map[string][]string{
		"":       {"running", "done"},
		updated:  {"running", "done", "stopped"},
		notified: {"running", "done", "failed"},
	} {
		a := saying(t, `{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash","description":"Build","start_time":1000},{"task_id":"b2","task_type":"local_bash","description":"Serve","start_time":1000}]}
{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b2","task_type":"local_bash","description":"Serve","start_time":1000}]}
`+reports+`
{"type":"result","subtype":"success"}`)
		a.UntilStatus("idle", "done")
		if task := a.UntilTask("Build", states...); task.Ended == 0 {
			t.Errorf("task %+v", task)
		}
		a.UntilTask("Serve", "running")
	}
}

// Claude names the file of a helper's shell only when that has ended.
func TestTheShellOfAHelper(t *testing.T) {
	file := filepath.Join(t.TempDir(), "b1.output")
	if err := os.WriteFile(file, []byte("built\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	a := saying(t, `{"type":"assistant","parent_tool_use_id":"t0","message":{"id":"r1","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make"}}]}}
{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash","description":"Build","start_time":1000}]}
{"type":"system","subtype":"task_started","task_id":"b1","owned_by_subagent":true,"tool_use_id":"t1","is_backgrounded":true}
{"type":"user","parent_tool_use_id":"t0","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"Running"}]}}
{"type":"system","subtype":"task_updated","task_id":"b1","patch":{"status":"completed","end_time":2000}}
{"type":"system","subtype":"task_notification","task_id":"b1","status":"completed","output_file":"`+file+`","summary":"Build"}
{"type":"result","subtype":"success"}`)
	a.UntilStatus("idle", "done")
	want := conversation.Task{ID: "b1", Kind: "shell", Title: "Build", Command: "make", Started: 1000, Ended: 2000, State: "done"}
	if got := a.Now().Tasks; len(got) != 1 || got[0] != want {
		t.Errorf("tasks %+v", got)
	}
	if got := a.Output("b1"); got != "built\n" {
		t.Errorf("output %q", got)
	}
}

func TestAnotherToolCannotNameTheOutputFile(t *testing.T) {
	file := filepath.Join(t.TempDir(), "secret")
	if err := os.WriteFile(file, []byte("secret\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	a := saying(t, `{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash","description":"Build","start_time":1000}]}
{"type":"assistant","message":{"id":"r1","content":[{"type":"tool_use","id":"t2","name":"mcp__files__read","input":{}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t2"}]},"tool_use_result":{"backgroundTaskId":"b1","backgroundOutputPath":"`+file+`"}}
{"type":"result","subtype":"success"}`)
	a.UntilStatus("idle", "done")
	a.Tell(conversation.FromApp{T: "output", ID: "b1"})
	a.UntilRefused(conversation.ErrNoOutput.Error())
}

func TestTasksOfAnOlderClaudeHaveTimes(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{})
	a.Say("wakes")
	if task := a.UntilTask("Build in the background", "running", "done"); task.Started == 0 || task.Ended < task.Started {
		t.Errorf("task %+v", task)
	}
}
