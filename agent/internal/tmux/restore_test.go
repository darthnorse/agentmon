package tmux

import "testing"

func restored(fields ...string) string {
	return string(restoreSnapshot("%3", []byte("a\nb\n"+p(fields...)+"\n")))
}

func TestRestoreSnapshotSetsModesAndCursor(t *testing.T) {
	got := restored("10", "2", "1", "1", "1", "1", "0", "1", "0", "1")
	want := "a\r\nb\x1b[0m\x1b[?1h\x1b[?2004h\x1b[?1002h\x1b[?1006h\x1b[8A\x1b[3G"
	if got != want {
		t.Fatalf("got %q; want %q", got, want)
	}
}

func TestRestoreSnapshotSkipsUnknownFlagsAndZeroMove(t *testing.T) {
	got := restored("10", "0", "9", "0", "0", "", "0", "0", "0", "0")
	want := "a\r\nb\x1b[0m\x1b[?25l\x1b[1G"
	if got != want {
		t.Fatalf("got %q; want %q", got, want)
	}
}

func TestRestoreSnapshotStaysPlainOnBadState(t *testing.T) {
	for _, bad := range [][]string{
		{"", "0", "0", "1", "0", "0", "0", "0", "0", "0"},
		{"10", "x", "0", "1", "0", "0", "0", "0", "0", "0"},
		{"10", "0", "", "1", "0", "0", "0", "0", "0", "0"},
		{"10", "0", "0"},
	} {
		if got := restored(bad...); got != "a\r\nb\r\n" {
			t.Errorf("%v: got %q, want the plain snapshot", bad, got)
		}
	}
}
