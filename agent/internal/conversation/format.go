// Package conversation keeps one conversation with a coding agent and serves
// it to any number of connections. The programs themselves are spoken to by
// adapters in other packages, which import this one.
package conversation

const version = 1

const (
	StatusWorking = "working"
	StatusWaiting = "waiting"
	StatusDone    = "done"
	StatusIdle    = "idle"
	StatusEnded   = "ended"
)

type Item struct {
	ID      string   `json:"id"`
	Kind    string   `json:"kind"` // user, text, step, request, notice
	Text    string   `json:"text,omitempty"`
	Unread  bool     `json:"unread,omitempty"` // user: not read by the agent yet
	Offer   string   `json:"offer,omitempty"`  // notice: "terminal" or "restart"
	Step    *Step    `json:"step,omitempty"`
	Request *Request `json:"request,omitempty"`
}

type Step struct {
	Verb    string   `json:"verb"`  // read, edit, run, search, web, helper, other
	Title   string   `json:"title"` // the command, file name or pattern
	State   string   `json:"state"` // running, done, failed
	Output  string   `json:"output,omitempty"`
	Changes []Change `json:"changes,omitempty"`
	Cut     bool     `json:"cut,omitempty"` // output or a diff; ask with "open" for all of it
}

type Change struct {
	Path string `json:"path"`
	Diff string `json:"diff"` // unified hunks
}

type Request struct {
	Ask       string     `json:"ask"` // command, edit, tool, question, plan
	Title     string     `json:"title"`
	Command   string     `json:"command,omitempty"`
	Changes   []Change   `json:"changes,omitempty"`
	Text      string     `json:"text,omitempty"`    // the reason, or the plan
	Warning   string     `json:"warning,omitempty"` // the program's own warning that this is dangerous
	Choices   []Choice   `json:"choices,omitempty"`
	Questions []Question `json:"questions,omitempty"`
	Outcome   string     `json:"outcome,omitempty"` // empty while waiting; else a choice id, "answered", "refused" or "cancelled"
	Answers   [][]string `json:"answers,omitempty"` // with "answered": what was picked or typed, one list for each question
}

type Choice struct {
	ID     string `json:"id"`
	Label  string `json:"label"`
	Detail string `json:"detail"`
}

type Question struct {
	Title   string   `json:"title"`
	Text    string   `json:"text"`
	Options []Option `json:"options"`
	Several bool     `json:"several"`
}

type Option struct {
	Label  string `json:"label"`
	Detail string `json:"detail"`
}

type Model struct {
	ID      string   `json:"id"`
	Name    string   `json:"name"`
	Detail  string   `json:"detail"`
	Efforts []string `json:"efforts,omitempty"` // to choose from, from low to high
}

type Mode struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Unsafe bool   `json:"unsafe"`
}

type Command struct {
	Name   string `json:"name"`
	Detail string `json:"detail"`
	Hint   string `json:"hint"`
}

// Task is a command or a helper that runs in the background.
type Task struct {
	ID       string `json:"id"`
	Kind     string `json:"kind"`               // shell, helper
	Title    string `json:"title"`              // what it is for, in the program's words; else the command
	Command  string `json:"command,omitempty"`  // shell
	Activity string `json:"activity,omitempty"` // helper: what it does now; its report when it has ended
	Started  int64  `json:"started"`            // unix ms
	Ended    int64  `json:"ended,omitempty"`
	State    string `json:"state"` // running, done, failed, stopped
}

const (
	FiveHours = "five_hour"
	Week      = "week"
)

// Limit is how much of the plan is used in one window of time.
type Limit struct {
	Window string `json:"window"`
	Used   int    `json:"used"`   // percent
	Resets int64  `json:"resets"` // unix seconds
}

// Start is what a program is started with, and again after it has ended.
type Start struct {
	ID     string `json:"id"`
	Folder string `json:"folder"`
	Model  string `json:"model"`
	Mode   string `json:"mode"`
	Effort string `json:"effort,omitempty"` // how hard the model thinks, empty if unknown
}

// State is everything about a conversation except its items.
type State struct {
	Version int    `json:"version"`
	Agent   string `json:"agent"`
	Start
	Status       string    `json:"status"`
	Since        int64     `json:"since"` // unix seconds
	Turns        uint64    `json:"turns"`
	Changes      uint64    `json:"changes"`
	EndedBecause string    `json:"endedBecause"`
	EndedWorking bool      `json:"endedWorking,omitempty"` // the program ended while the agent worked
	Models       []Model   `json:"models"`
	Modes        []Mode    `json:"modes"`
	Commands     []Command `json:"commands"`
	// The turn that runs goes on with the model, mode and effort it began with,
	// and those here apply from the next one.
	AppliesLater bool    `json:"appliesLater,omitempty"`
	Tasks        []Task  `json:"tasks"`
	Limits       []Limit `json:"limits,omitempty"` // empty if unknown
}

// StateMessage has Items and Earlier when it is the first message on a
// connection, and after an item was removed or the history was read again: they
// replace what the app has. Absent means unchanged.
type StateMessage struct {
	T string `json:"t"`
	State
	Items   []Item `json:"items,omitzero"`
	Earlier *bool  `json:"earlier,omitempty"`
}

type ItemMessage struct {
	T    string `json:"t"` // item or full
	Item Item   `json:"item"`
}

// TextMessage has the id of an item and more text for it, or that of a task and
// the end of its output.
type TextMessage struct {
	T    string `json:"t"` // text or output
	ID   string `json:"id"`
	Text string `json:"text"`
}

type OlderMessage struct {
	T       string `json:"t"`
	Items   []Item `json:"items"`
	Earlier bool   `json:"earlier"`
}

// RefusedMessage has an empty ID when what was refused had none.
type RefusedMessage struct {
	T      string `json:"t"`
	ID     string `json:"id"`
	Reason string `json:"reason"`
}

type QuitMessage struct {
	T string `json:"t"`
	Start
}

// FromApp is any message from the app; T says which fields count.
type FromApp struct {
	T       string     `json:"t"` // send, answer, stop, restart, stopTask, output, model, mode, effort, older, open, quit
	ID      string     `json:"id,omitempty"`
	Text    string     `json:"text,omitempty"`
	Choice  string     `json:"choice,omitempty"`
	Answers [][]string `json:"answers,omitempty"`
	Value   string     `json:"value,omitempty"`
	Before  string     `json:"before,omitempty"`
	Stop    bool       `json:"stop,omitempty"`
}
