package claude

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"strings"

	"agentmon/agent/internal/conversation"
)

// steps turns Claude's tool calls and their results into items.
type steps struct {
	*conversation.Steps
	background map[string]bool // helpers that go on after the turn
}

func newSteps(put func(conversation.Item)) *steps {
	return &steps{Steps: conversation.NewSteps(put), background: map[string]bool{}}
}

func (s *steps) use(b block) {
	verb, title := describe(b.Name, b.Input)
	if verb == "helper" {
		s.Helper(b.ID, b.ID)
		return
	}
	s.Begin(b.ID, conversation.Step{Verb: verb, Title: title})
}

func (s *steps) result(b block, detail json.RawMessage) {
	var d struct {
		IsAsync bool `json:"isAsync"`
	}
	step, running := s.Running(b.ToolUseID)
	if !running {
		json.Unmarshal(detail, &d)
		if s.background[b.ToolUseID] = d.IsAsync; !d.IsAsync {
			s.HelperEnded(b.ToolUseID, b.IsError)
		}
		return
	}
	step.State = conversation.StepDone
	if b.IsError {
		step.State = conversation.StepFailed
	} else if step.Verb == "edit" {
		step.Changes = changes(detail)
	}
	if step.Changes == nil {
		step.Output = output(b.Content)
	}
	s.Finish(b.ToolUseID, step)
}

func (s *steps) turnEnded() { s.End(func(id string) bool { return s.background[id] }) }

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
