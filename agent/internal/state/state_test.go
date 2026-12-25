package state

import (
	"slices"
	"testing"
	"time"

	"agentmon/shared"
)

func fixedNow() func() time.Time {
	t := time.Date(2026, 6, 29, 12, 0, 0, 0, time.UTC)
	return func() time.Time { return t }
}

func TestApplyMapping(t *testing.T) {
	cases := []struct {
		name, event, kind string
		want              shared.State
	}{
		{"session start", "SessionStart", "", shared.StateIdle},
		{"prompt", "UserPromptSubmit", "", shared.StateWorking},
		{"pretool", "PreToolUse", "", shared.StateWorking},
		{"posttool", "PostToolUse", "", shared.StateWorking},
		{"permission request", "PermissionRequest", "", shared.StateBlocked},
		{"notif permission", "Notification", "permission_prompt", shared.StateBlocked},
		{"notif idle", "Notification", "idle", shared.StateDone},
		{"stop", "Stop", "", shared.StateDone},
		{"session end", "SessionEnd", "", shared.StateUnknown},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			m := New(fixedNow())
			got, changed := m.Apply(Event{Target: "default", Pane: "%0", Name: c.event, NotificationKind: c.kind})
			if got != c.want {
				t.Fatalf("Apply(%s/%s) = %q, want %q", c.event, c.kind, got, c.want)
			}
			if c.want != shared.StateUnknown && !changed {
				t.Fatalf("first %s should report changed", c.event)
			}
		})
	}
}

func TestApplyPreservesOnSubagentStopAndUnknownEvent(t *testing.T) {
	for _, name := range []string{"SubagentStop", "TotallyNewEventV9"} {
		m := New(fixedNow())
		m.Apply(Event{Target: "default", Pane: "%0", Name: "PreToolUse"}) // working
		got, changed := m.Apply(Event{Target: "default", Pane: "%0", Name: name})
		if got != shared.StateWorking || changed {
			t.Fatalf("%s: got %q changed=%v, want working/false", name, got, changed)
		}
	}
}

func TestApplyChangedFlag(t *testing.T) {
	m := New(fixedNow())
	if _, changed := m.Apply(Event{Target: "default", Pane: "%0", Name: "Stop"}); !changed {
		t.Fatal("first Stop should be changed")
	}
	if _, changed := m.Apply(Event{Target: "default", Pane: "%0", Name: "Stop"}); changed {
		t.Fatal("repeat Stop should not be changed")
	}
}

func TestSessionEndDeletesEntry(t *testing.T) {
	m := New(fixedNow())
	// SessionEnd on a working pane: returns (StateUnknown, true) and deletes the entry.
	m.Apply(Event{Target: "default", Pane: "%5", Name: "PreToolUse"}) // working
	got, changed := m.Apply(Event{Target: "default", Pane: "%5", Name: "SessionEnd"})
	if got != shared.StateUnknown {
		t.Fatalf("SessionEnd on working pane: got %q, want StateUnknown", got)
	}
	if !changed {
		t.Fatal("SessionEnd on working pane should report changed=true")
	}
	if _, ok := m.Pane("default", "%5"); ok {
		t.Fatal("SessionEnd should delete pane entry (Pane ok should be false)")
	}
	if s := m.Rollup("default", []string{"%5"}); s != shared.StateUnknown {
		t.Fatalf("Rollup after SessionEnd = %q, want StateUnknown", s)
	}
}

func TestSessionEndNeverSeenPane(t *testing.T) {
	m := New(fixedNow())
	// SessionEnd on a never-seen pane: returns (StateUnknown, false) and creates no entry.
	got, changed := m.Apply(Event{Target: "default", Pane: "%99", Name: "SessionEnd"})
	if got != shared.StateUnknown {
		t.Fatalf("SessionEnd on unseen pane: got %q, want StateUnknown", got)
	}
	if changed {
		t.Fatal("SessionEnd on never-seen pane should report changed=false")
	}
	if _, ok := m.Pane("default", "%99"); ok {
		t.Fatal("SessionEnd on never-seen pane must not create an entry")
	}
}

func TestPaneAndRollup(t *testing.T) {
	m := New(fixedNow())
	if s, ok := m.Pane("default", "%9"); ok || s != shared.StateUnknown {
		t.Fatalf("unknown pane → %q ok=%v", s, ok)
	}
	m.Apply(Event{Target: "default", Pane: "%0", Name: "Stop"})              // done
	m.Apply(Event{Target: "default", Pane: "%1", Name: "PermissionRequest"}) // blocked
	if got := m.Rollup("default", []string{"%0", "%1"}); got != shared.StateBlocked {
		t.Fatalf("rollup = %q, want blocked", got)
	}
	if got := m.Rollup("default", []string{"%0"}); got != shared.StateDone {
		t.Fatalf("rollup = %q, want done", got)
	}
	if got := m.Rollup("default", []string{"%none"}); got != shared.StateUnknown {
		t.Fatalf("rollup unknown panes = %q, want unknown", got)
	}
	if got := m.Rollup("other", []string{"%0"}); got != shared.StateUnknown {
		t.Fatalf("rollup wrong target = %q, want unknown", got)
	}
}

func TestReconcileRemovesOnlyAbsentOlderPanesForTarget(t *testing.T) {
	base := time.Date(2026, 7, 9, 12, 0, 0, 0, time.UTC)
	m := New(nil)
	m.Apply(Event{Target: "dev", Pane: "%live", Name: "Stop", At: base})
	m.Apply(Event{Target: "dev", Pane: "%gone", Name: "PermissionRequest", At: base})
	m.Apply(Event{Target: "dev", Pane: "%raced", Name: "SessionStart", At: base.Add(2 * time.Second)})
	m.Apply(Event{Target: "other", Pane: "%other", Name: "Stop", At: base})

	m.Reconcile("dev", map[string]bool{"%live": true}, base.Add(time.Second))

	if _, ok := m.Pane("dev", "%live"); !ok {
		t.Fatal("live pane was pruned")
	}
	if _, ok := m.Pane("dev", "%gone"); ok {
		t.Fatal("absent pane older than discovery was not pruned")
	}
	if _, ok := m.Pane("dev", "%raced"); !ok {
		t.Fatal("hook arriving during discovery was pruned")
	}
	if _, ok := m.Pane("other", "%other"); !ok {
		t.Fatal("pane from another target was pruned")
	}
}

func TestReconcileEmptyDiscoveryClearsTarget(t *testing.T) {
	m := New(fixedNow())
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop"})
	m.Apply(Event{Target: "dev", Pane: "%1", Name: "PermissionRequest"})
	m.Reconcile("dev", nil, fixedNow()().Add(time.Second))
	if got := m.Snapshot("dev"); len(got) != 0 {
		t.Fatalf("snapshot after empty discovery = %+v", got)
	}
}

func TestApplyCountersTransitionAndDone(t *testing.T) {
	m := New(func() time.Time { return time.Unix(0, 0) })
	// SessionStart: unknown→idle = first change
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "SessionStart"})
	// UserPromptSubmit: idle→working = change
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "UserPromptSubmit"})
	// Stop: working→done = change AND a finished turn
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop"})
	// Stop again: done→done = NOT a change, but a NEW finished turn
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop"})

	snap := m.Snapshot("dev")
	if len(snap) != 1 {
		t.Fatalf("want 1 pane, got %d", len(snap))
	}
	got := snap[0]
	if got.State != shared.StateDone {
		t.Errorf("state = %q, want done", got.State)
	}
	if got.TransitionSeq != 3 { // unknown→idle→working→done (the 2nd Stop is not a change)
		t.Errorf("TransitionSeq = %d, want 3", got.TransitionSeq)
	}
	if got.DoneSeq != 2 { // both Stops are finished turns
		t.Errorf("DoneSeq = %d, want 2", got.DoneSeq)
	}
}

func TestApplyPreserveDoesNotBumpCounters(t *testing.T) {
	m := New(func() time.Time { return time.Unix(0, 0) })
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop"})         // →done: Transition=1, Done=1
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "SubagentStop"}) // preserve
	got := m.Snapshot("dev")[0]
	if got.TransitionSeq != 1 || got.DoneSeq != 1 {
		t.Errorf("counters = (%d,%d), want (1,1)", got.TransitionSeq, got.DoneSeq)
	}
}

func TestApplyCapturesEpoch(t *testing.T) {
	m := New(func() time.Time { return time.Unix(0, 0) })
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "SessionStart", Epoch: "8421"})
	if got := m.Snapshot("dev")[0].Epoch; got != "8421" {
		t.Errorf("Epoch = %q, want 8421", got)
	}
}

func TestSnapshotFiltersByTargetAndSorts(t *testing.T) {
	m := New(func() time.Time { return time.Unix(0, 0) })
	m.Apply(Event{Target: "dev", Pane: "%1", Name: "Stop"})
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop"})
	m.Apply(Event{Target: "prod", Pane: "%0", Name: "Stop"})
	dev := m.Snapshot("dev")
	if len(dev) != 2 || dev[0].Pane != "%0" || dev[1].Pane != "%1" {
		t.Fatalf("dev snapshot wrong: %+v", dev)
	}
	if len(m.Snapshot("")) != 3 {
		t.Errorf("empty target should return all panes")
	}
}

func TestReportReplacesWhatHooksSaid(t *testing.T) {
	m := New(fixedNow())
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop", Epoch: "8421", ClaudeSessionID: "old"})
	since := fixedNow()().Add(-time.Hour)
	m.Report("dev", "%0", Reported{State: shared.StateBlocked, Turns: 3, Changes: 7, ID: "new", Since: since})
	want := shared.PaneState{
		Target: "dev", Pane: "%0", State: shared.StateBlocked, TransitionSeq: 7, DoneSeq: 3, ClaudeSessionID: "new", LastChangeAt: since,
	}
	if got := m.Snapshot("dev"); len(got) != 1 || got[0] != want {
		t.Fatalf("snapshot = %+v, want %+v", got, want)
	}
}

func TestHooksDoNotChangeWhatIsReported(t *testing.T) {
	m := New(fixedNow())
	m.Report("dev", "%0", Reported{State: shared.StateWorking, Turns: 1, Changes: 2, ID: "one", Since: fixedNow()()})
	before := m.Snapshot("dev")[0]
	for _, name := range []string{"SessionStart", "UserPromptSubmit", "PermissionRequest", "Notification", "Stop", "SubagentStop", "SessionEnd"} {
		if got, changed := m.Apply(Event{Target: "dev", Pane: "%0", Name: name, Epoch: "8421", ClaudeSessionID: "other"}); got != shared.StateWorking || changed {
			t.Errorf("%s gives %s, changed %v", name, got, changed)
		}
		if got := m.Snapshot("dev"); len(got) != 1 || got[0] != before {
			t.Fatalf("after %s: %+v", name, got)
		}
	}

	m.Forget("dev", "%0")
	if _, known := m.Pane("dev", "%0"); known {
		t.Error("still known after Forget")
	}
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop"})
	if got := m.Snapshot("dev"); len(got) != 1 || got[0].State != shared.StateDone || got[0].DoneSeq != 1 {
		t.Errorf("after Forget a hook gives %+v", got)
	}
}

func TestForgetLeavesWhatHooksSaid(t *testing.T) {
	m := New(fixedNow())
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop"})
	m.Report("dev", "%1", Reported{State: shared.StateDone})
	m.Forget("dev", "%0")
	m.Forget("dev", "%1")
	if got := m.Snapshot("dev"); len(got) != 1 || got[0].Pane != "%0" {
		t.Errorf("left: %+v", got)
	}
}

func TestKnownIsWhatHooksSaidLast(t *testing.T) {
	m := New(fixedNow())
	for _, step := range []struct {
		event           Event
		id, mode, model string
	}{
		{Event{Name: "SessionStart", ClaudeSessionID: "one"}, "one", "", ""},
		{Event{Name: "UserPromptSubmit", ClaudeSessionID: "one", Mode: "plan", Model: "opus"}, "one", "plan", "opus"},
		{Event{Name: "SubagentStop", ClaudeSessionID: "one"}, "one", "plan", "opus"},
		{Event{Name: "Stop", ClaudeSessionID: "one", Mode: "acceptEdits"}, "one", "acceptEdits", "opus"},
		{Event{Name: "SessionStart", ClaudeSessionID: "two", Model: "haiku"}, "two", "", "haiku"},
		{Event{Name: "SessionStart", ClaudeSessionID: "three"}, "three", "", ""},
		{Event{Name: "SessionEnd", ClaudeSessionID: "three", Mode: "plan"}, "", "", ""},
	} {
		step.event.Target, step.event.Pane = "dev", "%0"
		m.Apply(step.event)
		if got := m.Known("dev", "%0"); got != (Known{ID: step.id, Mode: step.mode, Model: step.model, Heard: step.id != ""}) {
			t.Errorf("after %+v: %+v", step.event, got)
		}
	}
}

func TestAConversationIsNotKnownFromHooks(t *testing.T) {
	m := New(fixedNow())
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop", ClaudeSessionID: "one", Mode: "plan", Model: "opus"})
	m.Report("dev", "%0", Reported{State: shared.StateIdle, ID: "one"})
	m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop", ClaudeSessionID: "one", Mode: "plan", Model: "opus"})
	if got := m.Known("dev", "%0"); got != (Known{}) {
		t.Errorf("known: %+v", got)
	}
}

func TestKeptIsKnownUntilHooksSayOtherwise(t *testing.T) {
	for name, c := range map[string]struct {
		keep            string
		event           Event
		id, mode, model string
	}{
		"no event":           {"one", Event{}, "one", "plan", "opus"},
		"the same id":        {"one", Event{Name: "SessionStart", ClaudeSessionID: "one"}, "one", "plan", "opus"},
		"another mode":       {"one", Event{Name: "Stop", ClaudeSessionID: "one", Mode: "default"}, "one", "default", "opus"},
		"another id":         {"one", Event{Name: "SessionStart", ClaudeSessionID: "two"}, "two", "", ""},
		"the end":            {"one", Event{Name: "SessionEnd", ClaudeSessionID: "one"}, "", "", ""},
		"nothing kept":       {"", Event{}, "", "", ""},
		"nothing, and an id": {"", Event{Name: "SessionStart", ClaudeSessionID: "two"}, "two", "", ""},
	} {
		t.Run(name, func(t *testing.T) {
			m := New(fixedNow())
			m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop", ClaudeSessionID: "old", Mode: "acceptEdits", Model: "haiku"})
			m.Report("dev", "%0", Reported{State: shared.StateDone, Turns: 3, Changes: 7, ID: "one"})
			m.Keep("dev", "%0", Known{ID: c.keep, Mode: "plan", Model: "opus"})
			if got := m.Snapshot("dev"); len(got) != 0 {
				t.Errorf("snapshot = %+v", got)
			}
			if got, known := m.Pane("dev", "%0"); known || got != shared.StateUnknown {
				t.Errorf("the pane is %s, %v", got, known)
			}
			if got := m.Rollup("dev", []string{"%0"}); got != shared.StateUnknown {
				t.Errorf("rolled up to %s", got)
			}
			if c.event.Name != "" {
				c.event.Target, c.event.Pane = "dev", "%0"
				m.Apply(c.event)
			}
			if got := m.Known("dev", "%0"); got != (Known{ID: c.id, Mode: c.mode, Model: c.model, Heard: c.id != "" && c.event.Name != ""}) {
				t.Errorf("known: %+v", got)
			}
			if c.event.Name == "SessionStart" {
				if got := m.Snapshot("dev"); len(got) != 1 || got[0].State != shared.StateIdle || got[0].TransitionSeq != 1 || got[0].DoneSeq != 0 {
					t.Errorf("snapshot after the event = %+v", got)
				}
			}
		})
	}
}

func TestNothingIsKnownOnceTheProgramHasLeft(t *testing.T) {
	start := fixedNow()()
	at := func(second int) time.Time { return start.Add(time.Duration(second) * time.Second) }
	shell, runs := map[string]bool{"%0": false}, map[string]bool{"%0": true}
	hook := func(second int, id, mode string) func(*Machine) {
		return func(m *Machine) {
			m.Apply(Event{Target: "dev", Pane: "%0", Name: "Stop", ClaudeSessionID: id, Mode: mode, At: at(second)})
		}
	}
	keep := func(m *Machine) { m.Keep("dev", "%0", Known{ID: "one", Mode: "plan", Model: "opus"}) } // at 0
	listing := func(second int, live map[string]bool) func(*Machine) {
		return func(m *Machine) {
			before := m.Snapshot("")
			m.Reconcile("dev", live, at(second))
			after := m.Snapshot("")
			for i := range min(len(before), len(after)) {
				before[i].ClaudeSessionID = after[i].ClaudeSessionID
			}
			if !slices.Equal(after, before) {
				t.Errorf("the state was %+v, is %+v", before, after)
			}
		}
	}
	for name, c := range map[string]struct {
		steps    []func(*Machine)
		id, mode string
	}{
		"it still runs":                   {[]func(*Machine){hook(1, "one", "plan"), listing(2, runs)}, "one", "plan"},
		"it has left":                     {[]func(*Machine){hook(1, "one", "plan"), listing(2, shell)}, "", ""},
		"another one follows":             {[]func(*Machine){hook(1, "one", "plan"), listing(2, shell), listing(3, runs)}, "", ""},
		"another one speaks":              {[]func(*Machine){hook(1, "one", "plan"), listing(2, shell), hook(3, "two", "")}, "two", ""},
		"it speaks again":                 {[]func(*Machine){hook(1, "one", "plan"), listing(2, shell), hook(3, "one", ""), listing(4, runs)}, "one", ""},
		"a listing from before the event": {[]func(*Machine){hook(2, "one", "plan"), listing(1, shell)}, "one", "plan"},
		"another target": {[]func(*Machine){hook(1, "one", "plan"), func(m *Machine) {
			m.Reconcile("prod", shell, at(2))
		}}, "one", "plan"},
		"kept, the login shell":       {[]func(*Machine){keep, listing(1, shell), listing(2, runs)}, "one", "plan"},
		"kept, seen, then left":       {[]func(*Machine){keep, listing(1, runs), listing(2, shell), listing(3, runs)}, "", ""},
		"kept during a listing":       {[]func(*Machine){keep, listing(-1, runs), listing(1, shell)}, "one", "plan"},
		"kept after another had left": {[]func(*Machine){hook(-2, "two", ""), listing(-1, shell), keep}, "one", "plan"},
	} {
		t.Run(name, func(t *testing.T) {
			m := New(fixedNow())
			for _, step := range c.steps {
				step(m)
			}
			if got := m.Known("dev", "%0"); got.ID != c.id || got.Mode != c.mode {
				t.Errorf("known: %+v, want %q, %q", got, c.id, c.mode)
			}
		})
	}
}

func TestReconcileGoesByWhenAReportArrived(t *testing.T) {
	now := fixedNow()()
	m := New(func() time.Time { return now })
	m.Report("dev", "%0", Reported{State: shared.StateIdle, Since: now.Add(-time.Hour)})
	m.Reconcile("dev", nil, now.Add(-time.Second))
	if _, known := m.Pane("dev", "%0"); !known {
		t.Error("a report that arrived during discovery was pruned")
	}
	m.Reconcile("dev", nil, now.Add(time.Second))
	if _, known := m.Pane("dev", "%0"); known {
		t.Error("an older report was not pruned")
	}
}
