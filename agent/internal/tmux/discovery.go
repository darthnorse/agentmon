package tmux

import (
	"context"
	"log"
	"strconv"
	"strings"

	"agentmon/shared"
)

// fieldSep is the ASCII Unit Separator (0x1f) we inject into -F format templates
// as the field delimiter. It cannot occur in a session/window name or a path, so
// it safely separates fields that may contain spaces. tmux may
// print it escaped; see delimToken.
const fieldSep = "\x1f"

// Runner executes `tmux <args...>` and returns stdout. Production uses
// ExecRunner; tests inject a fake. On a tmux command failure the returned error
// SHOULD carry tmux's stderr text (ExecRunner does) so Discover can recognise the
// benign "no server running" case.
//
// CONTRACT: a Runner returns tmux's list-* -F output VERBATIM — Discover does all
// de-escaping (splitFields on the delimiter, unescapeName on the C-escaped name
// fields; command/path are emitted raw). ExecRunner returns stdout unchanged; the
// unit-test fake emits the same faithful form (token delimiters, \\-escaped names).
type Runner func(ctx context.Context, args ...string) ([]byte, error)

// DiscoverOpts carries the primitive inputs of one discovery pass (no config
// coupling — the api layer maps a config.Target into this).
type DiscoverOpts struct {
	ServerID    string
	TargetLabel string
	SocketName  string // "" → tmux default socket
}

// Discovery is one tmux snapshot plus whether malformed records were skipped.
// Partial snapshots remain useful for display but must not drive destructive
// reconciliation because omitted panes may still be live.
type Discovery struct {
	Sessions      []shared.Session
	Partial       bool
	Conversations map[string]Mark   // by pane id
	Known         map[string]string // what Remember has put on panes, by pane id
}

// paneFmt lists, per pane, the owning window's id/index/name/active flag and the
// pane's id/command/cwd/active flag/size/marks — enough to rebuild the window→pane tree and
// pick the session's active pane from a single `list-panes -s` call.
const paneFmt = "#{window_id}" + fieldSep + "#{window_index}" + fieldSep +
	"#{window_name}" + fieldSep + "#{window_active}" + fieldSep +
	"#{pane_id}" + fieldSep + "#{pane_current_command}" + fieldSep +
	"#{pane_current_path}" + fieldSep + "#{pane_active}" + fieldSep +
	"#{pane_width}" + fieldSep + "#{pane_height}" + fieldSep +
	"#{" + agentOption + "}" + fieldSep + "#{" + socketOption + "}" + fieldSep + "#{" + knownOption + "}"

// Discover returns the live session tree for one target. A target whose tmux
// server is not running yields an empty (non-nil) slice, not an error.
func Discover(ctx context.Context, run Runner, opts DiscoverOpts) ([]shared.Session, error) {
	result, err := DiscoverDetailed(ctx, run, opts)
	return result.Sessions, err
}

// DiscoverDetailed is Discover with completeness metadata for callers that
// reconcile state against the returned pane set.
func DiscoverDetailed(ctx context.Context, run Runner, opts DiscoverOpts) (Discovery, error) {
	base := socketArgs(opts.SocketName)

	sessOut, err := run(ctx, with(base, "list-sessions", "-F",
		"#{session_id}"+fieldSep+"#{session_name}")...)
	if err != nil {
		if isNoServer(err) {
			return Discovery{Sessions: []shared.Session{}}, nil
		}
		return Discovery{}, err
	}

	sizedBy := ordinaryClients(ctx, run, base)
	sessions := []shared.Session{}
	partial := false
	conversations, known := map[string]Mark{}, map[string]string{}
	for _, line := range nonEmptyLines(sessOut) {
		f, err := splitFields(line, 2)
		if err != nil {
			// A single un-decodable record (a name carrying a raw 0x1f or literal
			// \037) is logged and skipped, not fatal: one oddly-named session must
			// not blind the operator to every other session on this target. Logged,
			// so it is never a *silent* drop (the M1 failure this replaces).
			log.Printf("discovery: skipping malformed session record (server=%s target=%s): %v", opts.ServerID, opts.TargetLabel, err)
			partial = true
			continue
		}
		sid, name := f[0], unescapeName(f[1])
		windows, cwd, command, panesPartial, err := discoverPanes(ctx, run, base, sid, conversations, known)
		if err != nil {
			return Discovery{}, err
		}
		partial = partial || panesPartial
		sessions = append(sessions, shared.Session{
			Name:    name,
			Server:  opts.ServerID,
			Target:  opts.TargetLabel,
			Cwd:     cwd,
			Command: command,
			Windows: windows,
			SizedBy: sizedBy[sid],
		})
	}
	return Discovery{Sessions: sessions, Partial: partial, Conversations: conversations, Known: known}, nil
}

// ordinaryClients counts non-control-mode clients (e.g. an SSH terminal) per
// session id. Control-mode clients are left out because tmux lists one that never
// sent a size as 80 columns wide; the api layer counts those it owns itself.
func ordinaryClients(ctx context.Context, run Runner, base []string) map[string]int {
	counts := map[string]int{}
	out, err := run(ctx, with(base, "list-clients", "-F",
		"#{session_id}"+fieldSep+"#{client_control_mode}")...)
	if err != nil {
		log.Printf("discovery: list-clients failed, sizedBy will be incomplete: %v", err)
		return counts
	}
	for _, line := range nonEmptyLines(out) {
		if f, err := splitFields(line, 2); err == nil && f[1] != "1" {
			counts[f[0]]++
		}
	}
	return counts
}

// discoverPanes runs one `list-panes -s` for the session and assembles its
// windows (first-seen order, which follows tmux's window-index order) along with
// the session-level cwd/command taken from the active window's active pane. It
// adds the panes that are conversations to conversations, and what is remembered of
// a pane to known.
func discoverPanes(ctx context.Context, run Runner, base []string, sessionID string, conversations map[string]Mark, known map[string]string) (windows []shared.Window, sessCwd, sessCommand string, partial bool, err error) {
	out, err := run(ctx, with(base, "list-panes", "-s", "-t", sessionID, "-F", paneFmt)...)
	if err != nil {
		return nil, "", "", false, err
	}
	pos := map[string]int{} // window_id → index in windows
	for _, line := range nonEmptyLines(out) {
		f, err := splitFields(line, strings.Count(paneFmt, fieldSep)+1)
		if err != nil {
			// Skip (but log) a single malformed pane record rather than dropping the
			// whole session — see the session-loop rationale above.
			log.Printf("discovery: skipping malformed pane record (session=%s): %v", sessionID, err)
			partial = true
			continue
		}
		wid, windex, wname, wactive := f[0], f[1], unescapeName(f[2]), f[3]
		pid, pcmd, pcwd, pactive := f[4], f[5], f[6], f[7]
		width, _ := strconv.Atoi(f[8])
		height, _ := strconv.Atoi(f[9])
		mark := Mark{Agent: f[10], Socket: f[11]}
		if mark.Agent != "" {
			conversations[pid] = mark
		}
		if f[12] != "" {
			known[pid] = f[12]
		}
		i, seen := pos[wid]
		if !seen {
			i = len(windows)
			pos[wid] = i
			windows = append(windows, shared.Window{ID: wid, Index: windex, Name: wname})
		}
		windows[i].Panes = append(windows[i].Panes, shared.Pane{ID: pid, Command: pcmd, Cwd: pcwd, Width: width, Height: height, Conversation: mark.Agent})
		if wactive == "1" && pactive == "1" {
			sessCwd, sessCommand = pcwd, pcmd
		}
	}
	if sessCwd == "" && sessCommand == "" && len(windows) > 0 && len(windows[0].Panes) > 0 {
		sessCwd = windows[0].Panes[0].Cwd
		sessCommand = windows[0].Panes[0].Command
	}
	return windows, sessCwd, sessCommand, partial, nil
}

// with returns base followed by extra, never aliasing base's backing array.
func with(base []string, extra ...string) []string {
	args := make([]string, 0, len(base)+len(extra))
	args = append(args, base...)
	return append(args, extra...)
}

func socketArgs(socket string) []string {
	if socket == "" {
		return nil
	}
	return []string{"-L", socket}
}

func isNoServer(err error) bool {
	if err == nil {
		return false
	}
	msg := err.Error()
	// tmux signals "no live server on this socket" more than one way, depending on
	// version and socket state: the classic "no server running on <path>", or a
	// client connect failure. Match the connect failure ONLY for the benign reasons
	// — a missing socket ("No such file or directory") or a stale one with no
	// listener ("Connection refused"). tmux prints "error connecting to <path>
	// (<reason>)" for other errnos too (Permission denied, Connection timed out);
	// those are real faults, NOT zero sessions, and must surface as an error (a 500)
	// rather than be masked as an empty session set that paints an idle host healthy.
	if strings.Contains(msg, "no server running") {
		return true
	}
	// Match the benign reason as tmux's parenthesized "(<reason>)" suffix, not a bare
	// substring — a socket name or echoed command carrying "No such file or directory"
	// must not mask a real "(Permission denied)" fault.
	return strings.Contains(msg, "error connecting to") &&
		(strings.Contains(msg, "(No such file or directory)") ||
			strings.Contains(msg, "(Connection refused)"))
}

func nonEmptyLines(b []byte) []string {
	var out []string
	for _, l := range strings.Split(string(b), "\n") {
		if l != "" {
			out = append(out, l)
		}
	}
	return out
}
