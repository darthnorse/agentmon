package claude

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"strings"

	"agentmon/agent/internal/conversation"
)

const (
	running = "running"
	done    = "done"
	failed  = "failed"
)

// steps turns Claude's tool calls and their results into items. Helpers that
// Claude starts one after the other are one item.
type steps struct {
	put     func(conversation.Item)
	running map[string]conversation.Step // by tool call
	helpers map[string]*helper           // by tool call
	group   *group                       // where the next helper belongs, if any
}

type helper struct {
	group      *group
	state      string
	background bool
}

type group struct {
	id      string
	helpers []*helper
}

func newSteps(put func(conversation.Item)) *steps {
	return &steps{put: put, running: map[string]conversation.Step{}, helpers: map[string]*helper{}}
}

func (s *steps) use(b block) {
	verb, title := describe(b.Name, b.Input)
	if verb == "helper" {
		if s.group == nil {
			s.group = &group{id: b.ID}
		}
		h := &helper{group: s.group, state: running}
		s.helpers[b.ID] = h
		s.group.helpers = append(s.group.helpers, h)
		s.showGroup(s.group)
		return
	}
	s.closeGroup()
	s.running[b.ID] = conversation.Step{Verb: verb, Title: title, State: running}
	s.show(b.ID, s.running[b.ID])
}

// closeGroup says that another item follows, so the next helper is a new step.
func (s *steps) closeGroup() { s.group = nil }

func (s *steps) result(b block, detail json.RawMessage) {
	var d struct {
		IsAsync bool `json:"isAsync"`
	}
	if h := s.helpers[b.ToolUseID]; h != nil {
		json.Unmarshal(detail, &d)
		if h.background = d.IsAsync; !h.background {
			s.helperEnded(b.ToolUseID, b.IsError)
		}
		return
	}
	step, known := s.running[b.ToolUseID]
	if !known {
		return
	}
	delete(s.running, b.ToolUseID)
	step.State = done
	if b.IsError {
		step.State = failed
	} else if step.Verb == "edit" {
		step.Changes = changes(detail)
	}
	if step.Changes == nil {
		step.Output = output(b.Content)
	}
	s.show(b.ToolUseID, step)
}

func (s *steps) helperEnded(id string, badly bool) {
	h := s.helpers[id]
	if h == nil || h.state != running {
		return
	}
	h.state = done
	if badly {
		h.state = failed
	}
	s.showGroup(h.group)
}

// end is for steps that get no result because Claude stopped or, with all, is
// gone. Otherwise helpers in the background go on.
func (s *steps) end(all bool) {
	for id, step := range s.running {
		step.State = failed
		s.show(id, step)
	}
	clear(s.running)
	for id, h := range s.helpers {
		if all || !h.background {
			s.helperEnded(id, true)
		}
	}
	s.closeGroup()
}

func (s *steps) show(id string, step conversation.Step) {
	s.put(conversation.Item{ID: id, Kind: "step", Step: &step})
}

func (s *steps) showGroup(g *group) {
	step := conversation.Step{Verb: "helper", Title: "1 helper", State: done}
	if n := len(g.helpers); n > 1 {
		step.Title = fmt.Sprintf("%d helpers", n)
	}
	for _, h := range g.helpers {
		if h.state == running {
			step.State = running
			break
		}
		if h.state == failed {
			step.State = failed
		}
	}
	s.show(g.id, step)
}

// input has the fields that name what a tool works on.
type input struct {
	FilePath     string     `json:"file_path"`
	NotebookPath string     `json:"notebook_path"`
	Command      string     `json:"command"`
	Pattern      string     `json:"pattern"`
	URL          string     `json:"url"`
	Query        string     `json:"query"`
	Plan         string     `json:"plan"`
	Questions    []question `json:"questions"`
}

func describe(tool string, in input) (verb, title string) {
	switch tool {
	case "Read":
		return "read", filepath.Base(in.FilePath)
	case "Edit", "MultiEdit", "Write":
		return "edit", filepath.Base(in.FilePath)
	case "NotebookEdit":
		return "edit", filepath.Base(in.NotebookPath)
	case "Bash":
		return "run", in.Command
	case "Grep", "Glob":
		return "search", in.Pattern
	case "WebFetch":
		return "web", in.URL
	case "WebSearch":
		return "web", in.Query
	case "Agent", "Task":
		return "helper", ""
	}
	return "other", tool
}

// output is the text of a tool's result.
func output(content json.RawMessage) string {
	text := strings.TrimPrefix(textOf(content), "<tool_use_error>")
	return strings.TrimSuffix(text, "</tool_use_error>")
}

// textOf reads content that is a string or a list of blocks.
func textOf(content json.RawMessage) string {
	var text string
	if json.Unmarshal(content, &text) != nil {
		var texts []string
		for _, part := range blocks(content) {
			if part.Type == "text" {
				texts = append(texts, part.Text)
			}
		}
		text = strings.Join(texts, "\n")
	}
	return text
}

// changes reads what Claude reports about an edited or a new file.
func changes(detail json.RawMessage) []conversation.Change {
	var d struct {
		Type     string `json:"type"`
		FilePath string `json:"filePath"`
		Content  string `json:"content"`
		Patch    []struct {
			OldStart int      `json:"oldStart"`
			OldLines int      `json:"oldLines"`
			NewStart int      `json:"newStart"`
			NewLines int      `json:"newLines"`
			Lines    []string `json:"lines"`
		} `json:"structuredPatch"`
	}
	json.Unmarshal(detail, &d)
	if d.FilePath == "" {
		return nil
	}
	var diff strings.Builder
	for _, hunk := range d.Patch {
		fmt.Fprintf(&diff, "@@ -%d,%d +%d,%d @@\n", hunk.OldStart, hunk.OldLines, hunk.NewStart, hunk.NewLines)
		for _, line := range hunk.Lines {
			diff.WriteString(line + "\n")
		}
	}
	if d.Type == "create" && d.Content != "" {
		lines := strings.Split(strings.TrimSuffix(d.Content, "\n"), "\n")
		fmt.Fprintf(&diff, "@@ -0,0 +1,%d @@\n", len(lines))
		for _, line := range lines {
			diff.WriteString("+" + line + "\n")
		}
	}
	return []conversation.Change{{Path: d.FilePath, Diff: diff.String()}}
}
