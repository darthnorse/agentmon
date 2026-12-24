package shared

import "time"

const (
	// ViewTimeout is how long an agent takes at most to switch a session's view. A
	// conversation may need 15 s of it to close its program.
	ViewTimeout = 20 * time.Second
	// MaxAgentMessage bounds one message from an agent. The first one of a
	// conversation has the latest items with their outputs and diffs, and that of a
	// terminal the whole scrollback.
	MaxAgentMessage = 32 << 20
	// MaxAppMessage bounds one message from an app, at every hop on its way.
	MaxAppMessage = 1 << 20
)
