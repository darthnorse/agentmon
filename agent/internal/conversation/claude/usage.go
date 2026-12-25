package claude

import (
	"encoding/json"
	"math"

	"agentmon/agent/internal/conversation"
)

// limited takes what Claude tells during some turns. Asked for the usage, its server
// refuses nearly always.
func (r *run) limited(report json.RawMessage) {
	var usage struct {
		Windows map[string]struct {
			Used   *float64 `json:"utilization"`
			Resets *int64   `json:"resetsAt"`
		} `json:"unifiedWindows"`
	}
	if json.Unmarshal(report, &usage) != nil || usage.Windows == nil {
		return
	}
	var limits []conversation.Limit
	for _, window := range []struct{ name, claudes string }{{conversation.FiveHours, "five_hour"}, {conversation.Week, "seven_day"}} {
		if w := usage.Windows[window.claudes]; w.Used != nil && w.Resets != nil {
			limits = append(limits, conversation.Limit{Window: window.name, Used: int(math.Round(*w.Used * 100)), Resets: *w.Resets})
		}
	}
	r.c.Update(func(state *conversation.State) { state.Limits = limits })
}
