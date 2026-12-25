package claude

import (
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/fsatomic"
)

// usageAge is how old the usage may get before Claude is asked again. Its server
// soon refuses to answer more often.
const usageAge = 10 * time.Minute

// usageFile is shared by the conversations of one account on this host, as each is
// a program of its own. It was changed when one of them last asked.
func usageFile() (string, error) {
	home, err := os.UserHomeDir()
	return filepath.Join(home, ".agentmon", "claude-usage"+strings.ReplaceAll(Home(), "/", "-")+".json"), err
}

// readUsage shows what the last conversation to ask was told, and asks if that was
// too long ago. The answer is experimental, and nothing depends on it.
func (r *run) readUsage(patience time.Duration) {
	path, err := usageFile()
	if err != nil {
		return
	}
	var limits []conversation.Limit
	data, _ := os.ReadFile(path)
	json.Unmarshal(data, &limits)
	r.mu.Lock()
	r.limited(limits)
	r.mu.Unlock()
	if file, err := os.Stat(path); err == nil && time.Since(file.ModTime()) < usageAge {
		return
	}
	// Before the answer, or the others would ask too, and all again after a refusal.
	if writeUsage(path, limits) != nil {
		return
	}
	r.post(patience, map[string]any{"subtype": "get_usage", "skip_behaviors": true}, func(answer response) {
		if answer.Subtype == "success" {
			limits := limitsOf(answer.Response)
			writeUsage(path, limits)
			r.limited(limits)
		}
	})
}

func writeUsage(path string, limits []conversation.Limit) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	data, _ := json.Marshal(limits)
	return fsatomic.WriteFile(path, data, 0o600)
}

func (r *run) limited(limits []conversation.Limit) {
	if !slices.Equal(limits, r.c.State().Limits) {
		r.c.Update(func(state *conversation.State) { state.Limits = limits })
	}
}

func limitsOf(answer json.RawMessage) (limits []conversation.Limit) {
	type window struct {
		Used   *float64  `json:"utilization"`
		Resets time.Time `json:"resets_at"`
	}
	var usage struct {
		Limits struct {
			FiveHour window `json:"five_hour"`
			Week     window `json:"seven_day"`
		} `json:"rate_limits"`
	}
	if json.Unmarshal(answer, &usage) != nil {
		return nil
	}
	add := func(name string, w window) {
		if w.Used != nil && !w.Resets.IsZero() {
			limits = append(limits, conversation.Limit{Window: name, Used: int(math.Round(*w.Used)), Resets: w.Resets.Unix()})
		}
	}
	add(conversation.FiveHours, usage.Limits.FiveHour)
	add(conversation.Week, usage.Limits.Week)
	return limits
}
