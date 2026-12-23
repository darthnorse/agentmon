package tmux

import (
	"context"
	"fmt"
	"os/exec"
	"strings"
	"testing"
)

func TestResolvePaneSessionRealTmux(t *testing.T) {
	requireTmux(t)
	const sock = "agentmon-m2-pane"
	_ = exec.Command("tmux", "-L", sock, "kill-server").Run()
	t.Cleanup(func() { _ = exec.Command("tmux", "-L", sock, "kill-server").Run() })
	if out, err := exec.Command("tmux", "-L", sock, "new-session", "-d", "-s", "s", "-x", "80", "-y", "24").CombinedOutput(); err != nil {
		t.Fatalf("new-session: %v: %s", err, out)
	}
	paneOut, _ := exec.Command("tmux", "-L", sock, "list-panes", "-F", "#{pane_id}").Output()
	pane := strings.TrimSpace(string(paneOut))

	sid, ok, err := ResolvePaneSession(context.Background(), ExecRunner, sock, pane)
	if err != nil || !ok {
		t.Fatalf("resolve: ok=%v err=%v", ok, err)
	}
	if !strings.HasPrefix(sid, "$") {
		t.Fatalf("session id = %q, want $N", sid)
	}

	snap, err := CapturePane(context.Background(), sock, pane, 100, false)
	if err != nil {
		t.Fatalf("capture: %v", err)
	}
	if strings.Contains(strings.ReplaceAll(string(snap), "\r\n", ""), "\n") {
		t.Fatal("capture output has a bare LF; want CRLF")
	}
}

func TestCapturePaneCursorMatchesScreenOnBusyPane(t *testing.T) {
	requireTmux(t)
	const sock = "agentmon-busy-pane"
	_ = exec.Command("tmux", "-L", sock, "kill-server").Run()
	t.Cleanup(func() { _ = exec.Command("tmux", "-L", sock, "kill-server").Run() })
	redraw := `while :; do for s in x xxxx xxxxxxxx xxxxxxxxxxxx; do printf '\033c%s' $s; done; done`
	if out, err := exec.Command("tmux", "-L", sock, "new-session", "-d", "-x", "80", "-y", "5", redraw).CombinedOutput(); err != nil {
		t.Fatalf("new-session: %v: %s", err, out)
	}
	paneOut, _ := exec.Command("tmux", "-L", sock, "list-panes", "-F", "#{pane_id}").Output()
	pane := strings.TrimSpace(string(paneOut))

	for range 40 {
		snap, err := CapturePane(context.Background(), sock, pane, 100, true)
		if err != nil {
			t.Fatal(err)
		}
		rows := strings.Split(string(snap), "\r\n")
		text := rows[len(rows)-5]
		if want := fmt.Sprintf("\x1b[%dG", len(text)+1); !strings.HasSuffix(string(snap), want) {
			t.Fatalf("cursor does not follow the captured text %q: got %q, want suffix %q", text, rows[len(rows)-1], want)
		}
	}
}
