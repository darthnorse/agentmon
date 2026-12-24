// Which settings turn a mode off, and where they are kept, is ported from
// t3code (https://github.com/pingdotgg/t3code), commit df92992,
// apps/server/src/orchestration-v2/Adapters/ClaudeModeAvailability.ts.
// Copyright (c) 2026 T3 Tools Inc., MIT licence, in THIRD_PARTY_NOTICES.md.

package claude

import (
	"cmp"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"slices"

	"agentmon/agent/internal/conversation"
)

const (
	asksFirst   = "default"
	editsFreely = "acceptEdits"
	plansOnly   = "plan"
	automatic   = "auto"
	SkipsChecks = "bypassPermissions"
)

var modeNames = map[string]string{
	asksFirst:   "Asks first",
	editsFreely: "Edits freely",
	plansOnly:   "Plans only",
	automatic:   "Automatic",
	SkipsChecks: "Skips all checks",
}

// ModeName is what the user reads for one of Claude's permission modes, which
// is the id itself for an unknown one.
func ModeName(id string) string { return cmp.Or(modeNames[usual(id)], id) }

// usual gives the one id that Claude itself reports for the mode with two.
func usual(id string) string {
	if id == "manual" {
		return asksFirst
	}
	return id
}

// offered lists the modes to choose from. The current one is always among them.
func offered(available []string, current string) []conversation.Mode {
	if current != "" && !slices.Contains(available, current) {
		available = append(slices.Clone(available), current)
	}
	modes := make([]conversation.Mode, len(available))
	for i, id := range available {
		modes[i] = conversation.Mode{ID: id, Name: ModeName(id), Unsafe: id == SkipsChecks}
	}
	return modes
}

// availableModes leaves out what the settings turn off. Claude can still refuse
// one of the others, for example because the model does not support it.
func availableModes(settings []string) []string {
	const off = "disable"
	var s struct {
		Auto        any `json:"disableAutoMode"`
		Permissions struct {
			Auto   any `json:"disableAutoMode"`
			Bypass any `json:"disableBypassPermissionsMode"`
		} `json:"permissions"`
	}
	for _, path := range settings {
		data, _ := os.ReadFile(path)
		json.Unmarshal(data, &s) // over what the files before it said
	}
	modes := []string{asksFirst, editsFreely, plansOnly}
	if s.Auto != off && s.Permissions.Auto != off {
		modes = append(modes, automatic)
	}
	if s.Permissions.Bypass != off {
		modes = append(modes, SkipsChecks)
	}
	return modes
}

// settingsFiles are in Claude's order: a later one overrules those before it.
func settingsFiles(home, folder, managed string) []string {
	files := []string{
		filepath.Join(home, "settings.json"),
		filepath.Join(folder, ".claude", "settings.json"),
		filepath.Join(folder, ".claude", "settings.local.json"),
		filepath.Join(managed, "managed-settings.json"),
	}
	parts, _ := filepath.Glob(filepath.Join(managed, "managed-settings.d", "*.json"))
	return append(append(files, parts...), filepath.Join(home, "remote-settings.json"))
}

func managedSettings() string {
	if runtime.GOOS == "darwin" {
		return "/Library/Application Support/ClaudeCode"
	}
	return "/etc/claude-code"
}
