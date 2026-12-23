package tmux

import (
	"context"
	"fmt"
	"strconv"
	"strings"
)

// restoreFmt starts with the numeric fields RestoreSequence requires; the rest are
// flags, which an older tmux renders empty when it does not know them.
var restoreFmt = strings.Join([]string{
	"#{pane_height}", "#{cursor_x}", "#{cursor_y}", "#{cursor_flag}",
	"#{keypad_cursor_flag}", "#{bracket_paste_flag}",
	"#{mouse_standard_flag}", "#{mouse_button_flag}", "#{mouse_all_flag}", "#{mouse_sgr_flag}",
}, fieldSep)

// RestoreSequence returns the escape sequences that put a terminal which has just
// printed the pane's snapshot (without its final line break) into the pane's cursor
// position and input modes. Cursor movement is relative to the snapshot's last row
// because the viewer's screen may have a different number of rows than the pane.
func RestoreSequence(ctx context.Context, run Runner, socket, pane string) ([]byte, error) {
	out, err := run(ctx, with(socketArgs(socket), "display-message", "-p", "-t", pane, restoreFmt)...)
	if err != nil {
		return nil, err
	}
	f, err := splitFields(strings.TrimRight(string(out), "\n"), 10)
	if err != nil {
		return nil, err
	}
	var height, x, y int
	for i, dst := range []*int{&height, &x, &y} {
		if *dst, err = strconv.Atoi(f[i]); err != nil {
			return nil, fmt.Errorf("pane %s cursor state: %w", pane, err)
		}
	}

	var sb strings.Builder
	sb.WriteString("\x1b[0m")
	if f[3] == "0" {
		sb.WriteString("\x1b[?25l")
	}
	for i, mode := range []int{1, 2004, 1000, 1002, 1003, 1006} {
		if f[4+i] == "1" {
			fmt.Fprintf(&sb, "\x1b[?%dh", mode)
		}
	}
	if up := height - 1 - y; up > 0 {
		fmt.Fprintf(&sb, "\x1b[%dA", up)
	}
	fmt.Fprintf(&sb, "\x1b[%dG", x+1)
	return []byte(sb.String()), nil
}
