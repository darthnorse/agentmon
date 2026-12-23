package tmux

import (
	"bytes"
	"fmt"
	"log"
	"strconv"
	"strings"
)

// An older tmux renders a flag it does not know as empty, which leaves the mode off.
var restoreModes = []struct {
	flag    string
	decMode int
}{
	{"#{keypad_cursor_flag}", 1},
	{"#{bracket_paste_flag}", 2004},
	{"#{mouse_standard_flag}", 1000},
	{"#{mouse_button_flag}", 1002},
	{"#{mouse_all_flag}", 1003},
	{"#{mouse_sgr_flag}", 1006},
}

var restoreFmt = func() string {
	fields := []string{"#{pane_height}", "#{cursor_x}", "#{cursor_y}", "#{cursor_flag}"}
	for _, m := range restoreModes {
		fields = append(fields, m.flag)
	}
	return strings.Join(fields, fieldSep)
}()

// restoreSnapshot turns captured lines followed by one restoreFmt line into a
// snapshot that leaves the viewer in the pane's cursor position and input modes. If
// that last line is unusable the snapshot is returned plain.
func restoreSnapshot(pane string, out []byte) []byte {
	out = bytes.TrimSuffix(out, []byte("\n"))
	i := bytes.LastIndexByte(out, '\n') + 1
	screen, state := out[:i], string(out[i:])
	seq, err := restoreSequence(state)
	if err != nil {
		log.Printf("tmux: restore pane %s: %v", pane, err)
		return captureToCRLF(screen)
	}
	return append(captureToCRLF(bytes.TrimSuffix(screen, []byte("\n"))), seq...)
}

// restoreSequence moves the cursor relative to the snapshot's last row because the
// viewer's screen may have a different number of rows than the pane.
func restoreSequence(state string) (string, error) {
	f, err := splitFields(state, 4+len(restoreModes))
	if err != nil {
		return "", err
	}
	var height, x, y int
	for i, dst := range []*int{&height, &x, &y} {
		if *dst, err = strconv.Atoi(f[i]); err != nil {
			return "", fmt.Errorf("cursor state: %w", err)
		}
	}

	var sb strings.Builder
	sb.WriteString("\x1b[0m")
	if f[3] == "0" {
		sb.WriteString("\x1b[?25l")
	}
	for i, m := range restoreModes {
		if f[4+i] == "1" {
			fmt.Fprintf(&sb, "\x1b[?%dh", m.decMode)
		}
	}
	if up := height - 1 - y; up > 0 {
		fmt.Fprintf(&sb, "\x1b[%dA", up)
	}
	fmt.Fprintf(&sb, "\x1b[%dG", x+1)
	return sb.String(), nil
}
