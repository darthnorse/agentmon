package codex

import (
	"slices"
	"strings"
	"testing"

	"agentmon/agent/internal/conversation"
	"agentmon/agent/internal/conversation/conversationtest"
)

func updates(limits string) string {
	return `{"method":"account/rateLimits/updated","params":{"rateLimits":{` + limits + `}}}`
}

func TestTheUsageOfThePlan(t *testing.T) {
	const first = `"limitId":"codex","planType":"pro","primary":{"usedPercent":61,"windowDurationMins":10080,"resetsAt":2000},"secondary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1000}`
	five := func(used int, resets int64) conversation.Limit {
		return conversation.Limit{Window: "five_hour", Used: used, Resets: resets}
	}
	week := func(used int) conversation.Limit { return conversation.Limit{Window: "week", Used: used, Resets: 2000} }
	for name, c := range map[string]struct {
		answer string
		lines  []string
		want   []conversation.Limit
	}{
		"told apart by their length": {answer: first, want: []conversation.Limit{five(12, 1000), week(61)}},
		"only the week":              {answer: `"primary":{"usedPercent":61,"windowDurationMins":10080,"resetsAt":2000},"secondary":null`, want: []conversation.Limit{week(61)}},
		"another length":             {answer: `"primary":{"usedPercent":61,"windowDurationMins":1440,"resetsAt":2000}`},
		"an update with nulls": {answer: first, lines: []string{updates(`"limitId":null,"primary":null,"secondary":{"usedPercent":30,"windowDurationMins":null,"resetsAt":null}`)},
			want: []conversation.Limit{five(30, 1000), week(61)}},
		"an update in another order": {answer: first, lines: []string{updates(`"primary":{"usedPercent":1,"windowDurationMins":300,"resetsAt":3000},"secondary":{"usedPercent":62,"windowDurationMins":10080,"resetsAt":2000}`)},
			want: []conversation.Limit{five(1, 3000), week(62)}},
		"an update of another model": {answer: first, lines: []string{updates(`"limitId":"other","primary":{"usedPercent":99,"windowDurationMins":10080,"resetsAt":2000}`)},
			want: []conversation.Limit{five(12, 1000), week(61)}},
	} {
		t.Run(name, func(t *testing.T) {
			lines := append([]string{`{"id":5,"result":{"rateLimits":{` + c.answer + `},"accountId":"private"}}`}, c.lines...)
			a := open(t, conversationtest.Script(t, begins+says(append(lines, turnBegins)...)+"exec cat >log"), conversation.Start{})
			a.UntilStatus("idle", "working")
			if got := a.Now().Limits; !slices.Equal(got, c.want) {
				t.Errorf("limits %+v, want %+v", got, c.want)
			}
			a.Lock()
			defer a.Unlock()
			if strings.Contains(a.Received.String(), "private") || strings.Contains(a.Received.String(), "pro\"") {
				t.Errorf("the account was passed on: %s", a.Received.String())
			}
		})
	}
}

func TestWithoutAPlanNothingIsSaidOfIt(t *testing.T) {
	a := asking(t, `{"id":5,"error":{"code":-32600,"message":"chatgpt authentication required to read rate limits"}}`)
	a.UntilStatus("idle", "working")
	if now := a.Now(); now.Limits != nil || len(a.Items) != 0 || len(a.Refused) != 0 {
		t.Errorf("state %+v, shows %q, refused %q", now, a.Shown(), a.Refused)
	}
}
