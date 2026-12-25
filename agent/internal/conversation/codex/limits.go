package codex

import (
	"encoding/json"
	"math"

	"agentmon/agent/internal/conversation"
)

type rateLimits struct {
	ID        string    `json:"limitId"`
	Primary   rateLimit `json:"primary"`
	Secondary rateLimit `json:"secondary"`
}

type rateLimit struct {
	Used    float64 `json:"usedPercent"`
	Minutes int64   `json:"windowDurationMins"`
	Resets  int64   `json:"resetsAt"`
}

// limited adds a report to those before it. Its nulls say nothing, and leave what
// was known.
func (r *run) limited(report json.RawMessage) {
	var of rateLimits
	json.Unmarshal(report, &of)
	if of.ID != "" && r.limits.ID != "" && of.ID != r.limits.ID {
		return // that of another model
	}
	json.Unmarshal(report, &r.limits)
	var limits []conversation.Limit
	add := func(name string, minutes int64) {
		for _, l := range []rateLimit{r.limits.Primary, r.limits.Secondary} {
			if l.Minutes == minutes && l.Resets != 0 {
				limits = append(limits, conversation.Limit{Window: name, Used: int(math.Round(l.Used)), Resets: l.Resets})
			}
		}
	}
	add(conversation.FiveHours, 5*60)
	add(conversation.Week, 7*24*60)
	r.c.Update(func(state *conversation.State) { state.Limits = limits })
}
