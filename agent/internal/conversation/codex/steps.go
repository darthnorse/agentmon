package codex

import (
	"cmp"
	"fmt"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"agentmon/agent/internal/conversation"
)

type turn struct {
	ID     string `json:"id"`
	Status string `json:"status"`
	// None for a turn that Codex did not live to end, which is interrupted too.
	Completed int64 `json:"completedAt"`
	Error     struct {
		Message string `json:"message"`
	} `json:"error"`
}

// item is any item of a thread; Type says which fields count.
type item struct {
	Type      string     `json:"type"`
	ID        string     `json:"id"`
	Status    string     `json:"status"`
	ClientID  string     `json:"clientId"`
	Content   []content  `json:"content"`
	Text      string     `json:"text"`
	Delivery  string     `json:"delivery"`
	Questions []question `json:"questions"`

	Command string   `json:"command"`
	Process string   `json:"processId"`
	Actions []action `json:"commandActions"`
	Output  string   `json:"aggregatedOutput"`

	Changes []change `json:"changes"`

	Server string `json:"server"`
	Tool   string `json:"tool"`
	Result struct {
		Content []content `json:"content"`
	} `json:"result"`
	Error struct {
		Message string `json:"message"`
	} `json:"error"`

	Query  string `json:"query"`
	Action struct {
		URL string `json:"url"`
	} `json:"action"`
	Path string `json:"path"`

	Kind      string   `json:"kind"`
	Helper    string   `json:"agentThreadId"`
	Receivers []string `json:"receiverThreadIds"`
	Helpers   map[string]struct {
		Status string `json:"status"`
	} `json:"agentsStates"`
}

type content struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

// question is one of an agentMessage, which has no more than this.
type question struct {
	Title   string   `json:"title"`
	Options []string `json:"options"`
}

type action struct {
	Type  string `json:"type"`
	Name  string `json:"name"`
	Query string `json:"query"`
}

type change struct {
	Path string `json:"path"`
	Kind struct {
		Type string `json:"type"`
		Move string `json:"move_path"`
	} `json:"kind"`
	Diff string `json:"diff"`
}

// asks is true for a message with which Codex asks something while it goes on.
func (i item) asks() bool {
	return i.Type == "agentMessage" && i.Delivery == "async" && i.Questions != nil
}

// items turns what Codex reports into items, live and from its history.
type items struct {
	put      func(conversation.Item)
	steps    *conversation.Steps
	commands map[string]command // that run, by item
	writing  string             // id of the text that is being written
}

type command struct {
	turn, process string
	text          string
	started       time.Time
}

func newItems(put func(conversation.Item)) items {
	return items{put: put, steps: conversation.NewSteps(put), commands: map[string]command{}}
}

func (s *items) notice(id, text, offer string) {
	s.put(conversation.Item{ID: id, Kind: "notice", Text: text, Offer: offer})
}

func (s *items) started(turn string, i item) {
	verb, title := describe(i)
	switch {
	case i.Type == "userMessage":
		s.steps.CloseGroup()
		s.user(cmp.Or(i.ClientID, i.ID), textOf(i.Content))
	case i.Type == "commandExecution":
		s.commands[i.ID] = command{turn: turn, process: i.Process, text: unwrapped(i.Command), started: time.Now()}
		s.steps.Begin(i.ID, conversation.Step{Verb: verb, Title: title})
	case verb != "":
		s.steps.Begin(i.ID, conversation.Step{Verb: verb, Title: title})
	}
}

// completed is also given what was not started, as the history has only this.
func (s *items) completed(turn string, i item) {
	verb, title := describe(i)
	if _, running := s.steps.Running(i.ID); !running && verb != "" {
		s.started(turn, i)
	}
	switch {
	case i.Type == "userMessage":
		s.started(turn, i)
	case i.Type == "agentMessage" && i.Text != "":
		if s.writing != i.ID {
			s.steps.CloseGroup()
		}
		s.writing = ""
		s.put(conversation.Item{ID: i.ID, Kind: "text", Text: i.Text})
	case i.Type == "subAgentActivity" && i.Kind == "started":
		s.steps.Helper(i.ID, i.Helper)
	case i.Type == "subAgentActivity" && (i.Kind == "completed" || i.Kind == "interrupted"):
		s.steps.HelperEnded(i.Helper, i.Kind == "interrupted")
	case i.Type == "collabAgentToolCall":
		if i.Tool == "spawnAgent" {
			for _, helper := range i.Receivers {
				s.steps.Helper(i.ID, helper)
			}
		}
		for helper, now := range i.Helpers {
			switch now.Status {
			case "completed", "shutdown":
				s.steps.HelperEnded(helper, false)
			case "interrupted", "errored", "notFound":
				s.steps.HelperEnded(helper, true)
			}
		}
	case verb != "" && i.Status != "inProgress":
		delete(s.commands, i.ID)
		step := conversation.Step{Verb: verb, Title: title, State: conversation.StepDone}
		if i.Status == "failed" || i.Status == "declined" {
			step.State = conversation.StepFailed
		}
		for _, c := range i.Changes {
			step.Changes = append(step.Changes, c.shown())
		}
		step.Output = conversation.Paragraphs(i.Output, textOf(i.Result.Content), i.Error.Message)
		s.steps.Finish(i.ID, step)
	}
}

// endTurn leaves commands, as those can go on after the turn, and helpers. Codex
// reports the end of both, but not of a command that never ran because the user
// stopped the turn.
func (s *items) endTurn(t turn, stopped bool) {
	s.steps.End(func(id string) bool {
		_, isStep := s.steps.Running(id)
		c, isCommand := s.commands[id]
		return !isStep || isCommand && (c.process != "" || !stopped)
	})
	s.writing = ""
	if t.Status == "failed" {
		s.notice(noticeID(t), failure(t), "terminal")
	}
}

func noticeID(t turn) string { return "turn/" + t.ID }

func failure(t turn) string { return cmp.Or(t.Error.Message, "Codex failed and gave no reason.") }

// user shows a message, but not an answer that is shown in its card.
func (s *items) user(id, text string) {
	if !isCard(id) {
		s.put(conversation.Item{ID: id, Kind: "user", Text: text})
	}
}

func isCard(id string) bool { return strings.HasPrefix(id, conversation.CardID("")) }

// describe gives no verb for what is not shown.
func describe(i item) (verb, title string) {
	switch i.Type {
	case "commandExecution":
		return describeCommand(i)
	case "fileChange":
		var names []string
		for _, c := range i.Changes {
			names = append(names, filepath.Base(c.Path))
		}
		return "edit", strings.Join(names, ", ")
	case "mcpToolCall":
		return "other", i.Server + ": " + i.Tool
	case "dynamicToolCall":
		return "other", i.Tool
	case "webSearch":
		return "web", cmp.Or(i.Query, i.Action.URL, "web search")
	case "imageView":
		return "read", filepath.Base(i.Path)
	case "imageGeneration":
		return "other", "image"
	}
	return "", ""
}

func describeCommand(i item) (verb, title string) {
	if len(i.Actions) == 1 {
		switch a := i.Actions[0]; {
		case a.Type == "read" && a.Name != "":
			return "read", a.Name
		case a.Type == "search" && a.Query != "":
			return "search", a.Query
		}
	}
	return "run", unwrapped(i.Command)
}

// Codex runs a command with a shell, as one argument that it has put in quotes.
// A shell in another folder could be any program.
var (
	quoted  = "'[^']*'|\"(?:[^\"\\\\$`]|\\\\[\"\\\\$`])*\"|[\\w@%+=:,./-]+"
	inShell = regexp.MustCompile(`^(?:/usr)?/bin/(?:ba|z)?sh -l?c ((?:` + quoted + `)+)$`)
	part    = regexp.MustCompile(quoted)
	escaped = regexp.MustCompile("\\\\([\"\\\\$`])")
)

// unwrapped is a command without the shell around it, or as it is unless that
// is certainly the same.
func unwrapped(command string) string {
	match := inShell.FindStringSubmatch(command)
	if match == nil {
		return command
	}
	inner := part.ReplaceAllStringFunc(match[1], func(p string) string {
		switch p[0] {
		case '\'':
			return p[1 : len(p)-1]
		case '"':
			return escaped.ReplaceAllString(p[1:len(p)-1], "$1")
		}
		return p
	})
	return cmp.Or(inner, command)
}

func textOf(parts []content) string {
	var texts []string
	for _, part := range parts {
		if part.Type == "text" {
			texts = append(texts, part.Text)
		}
	}
	return strings.Join(texts, "\n")
}

// shown makes a diff of what Codex gives for a new or a deleted file, which is
// the file's text.
func (c change) shown() conversation.Change {
	mark, header := "", ""
	lines := strings.Split(strings.TrimSuffix(c.Diff, "\n"), "\n")
	switch c.Kind.Type {
	case "add":
		mark, header = "+", fmt.Sprintf("@@ -0,0 +1,%d @@\n", len(lines))
	case "delete":
		mark, header = "-", fmt.Sprintf("@@ -1,%d +0,0 @@\n", len(lines))
	}
	if mark == "" || c.Diff == "" {
		return conversation.Change{Path: c.Path, Diff: c.Diff}
	}
	return conversation.Change{Path: c.Path, Diff: header + mark + strings.Join(lines, "\n"+mark) + "\n"}
}

// note says in words what a diff cannot show.
func (c change) note() string {
	switch {
	case c.Kind.Type == "add":
		return "Creates " + c.Path
	case c.Kind.Type == "delete":
		return "Deletes " + c.Path
	case c.Kind.Move != "":
		return "Moves " + c.Path + " to " + c.Kind.Move
	}
	return ""
}
