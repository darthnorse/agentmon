package tmux

import (
	"context"
	"testing"
)

func restore(t *testing.T, fields ...string) (string, error) {
	t.Helper()
	run := func(_ context.Context, args ...string) ([]byte, error) {
		if !contains(args, "display-message") || argAfter(args, "-t") != "%3" || argAfter(args, "-L") != "sock" {
			t.Fatalf("unexpected tmux args: %v", args)
		}
		return []byte(p(fields...) + "\n"), nil
	}
	got, err := RestoreSequence(context.Background(), run, "sock", "%3")
	return string(got), err
}

func TestRestoreSequenceSetsModesAndCursor(t *testing.T) {
	got, err := restore(t, "10", "2", "1", "1", "1", "1", "0", "1", "0", "1")
	want := "\x1b[0m\x1b[?1h\x1b[?2004h\x1b[?1002h\x1b[?1006h\x1b[8A\x1b[3G"
	if err != nil || got != want {
		t.Fatalf("got %q, %v; want %q", got, err, want)
	}
}

func TestRestoreSequenceSkipsUnknownFlagsAndZeroMove(t *testing.T) {
	got, err := restore(t, "10", "0", "9", "0", "0", "", "0", "0", "0", "0")
	want := "\x1b[0m\x1b[?25l\x1b[1G"
	if err != nil || got != want {
		t.Fatalf("got %q, %v; want %q", got, err, want)
	}
}

func TestRestoreSequenceRejectsBadNumbers(t *testing.T) {
	for _, bad := range [][3]string{{"", "0", "0"}, {"10", "x", "0"}, {"10", "0", ""}} {
		if got, err := restore(t, bad[0], bad[1], bad[2], "1", "0", "0", "0", "0", "0", "0"); err == nil {
			t.Fatalf("%v: got %q, want an error", bad, got)
		}
	}
}
