package claude

import (
	"slices"
	"testing"
	"time"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

func TestATurnTellsTheUsage(t *testing.T) {
	a := open(t, conversationtest.Claude, conversation.Start{})
	a.Say("hello")
	a.Until("the reply", func() bool { return a.State.Turns == 1 })
	got := a.Now().Limits
	if len(got) != 2 || got[0].Window != conversation.FiveHours || got[0].Used != 12 || got[1].Window != conversation.Week || got[1].Used != 61 || got[1].Resets <= time.Now().Unix() {
		t.Errorf("limits %+v", got)
	}
}

func TestWhatClaudeTellsOfTheUsage(t *testing.T) {
	week := conversation.Limit{Window: conversation.Week, Used: 50, Resets: 2000}
	for event, want := range map[string][]conversation.Limit{
		`{"status":"allowed","resetsAt":9,"rateLimitType":"seven_day","unifiedWindows":{"seven_day":{"utilization":0.576,"resetsAt":3000,"status":"allowed"}}}`: {{Window: conversation.Week, Used: 58, Resets: 3000}},
		`{"unifiedWindows":{"seven_day":{"utilization":1,"resetsAt":3000},"five_hour":{"utilization":0,"resetsAt":1000}}}`:                                      {{Window: conversation.FiveHours, Resets: 1000}, {Window: conversation.Week, Used: 100, Resets: 3000}},
		`{"unifiedWindows":{"five_hour":{"utilization":0.2},"seven_day":{"resetsAt":3000},"other":{"utilization":0.2,"resetsAt":1000}}}`:                        nil,
		`{"unifiedWindows":{"five_hour":null,"seven_day":{"utilization":0.2,"resetsAt":3000}}}`:                                                                 {{Window: conversation.Week, Used: 20, Resets: 3000}},
		`{"status":"allowed","utilization":0.9,"resetsAt":3000,"rateLimitType":"seven_day"}`:                                                                    {week},
		`{"unifiedWindows":null}`:  {week},
		`{"unifiedWindows":"new"}`: {week},
		`"new"`:                    {week},
	} {
		a := open(t, conversationtest.Script(t, `read initialize; read hello
echo '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.5,"resetsAt":2000}}}}'
echo '{"type":"rate_limit_event","rate_limit_info":`+event+`}'
echo '{"type":"result","subtype":"success"}'
exec cat >/dev/null`), conversation.Start{})
		a.Say("hello")
		a.Until("the end of the turn", func() bool { return a.State.Turns == 1 })
		if got := a.Now().Limits; !slices.Equal(got, want) {
			t.Errorf("%s: limits %+v, want %+v", event, got, want)
		}
	}
}
