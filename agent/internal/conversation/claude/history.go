package claude

import (
	"bufio"
	"cmp"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"agentmon/agent/internal/conversation"
)

// Home is the folder in which Claude keeps its settings and histories.
func Home() string {
	return cmp.Or(os.Getenv("CLAUDE_CONFIG_DIR"), filepath.Join(os.Getenv("HOME"), ".claude"))
}

// history reads a conversation as Claude stored it, and the folder it was
// started in, from which alone Claude resumes it. The error is fs.ErrNotExist
// if Claude has none with this id.
func history(home, id string) (items []conversation.Item, folder string, err error) {
	file, err := find(home, id)
	if err != nil {
		return nil, "", err
	}
	defer file.Close()
	links, folder, err := index(file)
	if err != nil {
		return nil, "", err
	}

	p := past{newReplies(conversation.Collect(&items))}
	for _, l := range current(links) {
		line := make([]byte, l.length)
		if _, err := file.ReadAt(line, l.offset); err != nil {
			return nil, "", err
		}
		var r record
		json.Unmarshal(line, &r)
		p.add(r)
	}
	p.steps.EndAll()
	return items, folder, nil
}

// Stored says whether Claude has a history of this conversation that can be read.
func Stored(home, id string) bool {
	file, err := find(home, id)
	if err != nil {
		return false
	}
	file.Close()
	return true
}

func find(home, id string) (*os.File, error) {
	projects := filepath.Join(home, "projects")
	folders, err := os.ReadDir(projects)
	if err != nil {
		return nil, err
	}
	for _, folder := range folders {
		file, err := os.Open(filepath.Join(projects, folder.Name(), id+".jsonl"))
		if errors.Is(err, fs.ErrNotExist) || errors.Is(err, syscall.ENOTDIR) {
			continue
		}
		return file, err
	}
	return nil, fs.ErrNotExist
}

// link is what says where a record belongs, without its contents: a history
// can be far larger than what is shown of it.
type link struct {
	Type          string `json:"type"`
	Subtype       string `json:"subtype"`
	UUID          string `json:"uuid"`
	Parent        string `json:"parentUuid"`
	LogicalParent string `json:"logicalParentUuid"`       // where a compaction cut the chain
	Caller        string `json:"sourceToolAssistantUUID"` // of a tool's result: the record with the call
	Helper        bool   `json:"isSidechain"`
	Folder        string `json:"cwd"`
	Message       struct {
		ID string `json:"id"`
	} `json:"message"`
	Attachment struct {
		Type string `json:"type"`
	} `json:"attachment"`

	offset int64
	length int
}

// index reads the links in the order of the file. Of records with the same id
// the first counts: a compaction repeats some, linked to its summary instead of
// to what was said before.
func index(file io.Reader) (links []link, folder string, err error) {
	known := map[string]bool{}
	lines := bufio.NewReaderSize(file, 1<<20)
	offset := int64(0)
	for {
		line, err := lines.ReadBytes('\n')
		// As in Listen, an error only leaves fields empty. The last line may be
		// half of one.
		l := link{offset: offset, length: len(line)}
		json.Unmarshal(line, &l)
		offset += int64(len(line))
		if folder == "" {
			folder = l.Folder
		}
		if l.UUID != "" && !known[l.UUID] {
			known[l.UUID] = true
			links = append(links, l)
		}
		if err == io.EOF {
			return links, folder, nil
		}
		if err != nil {
			return nil, "", err
		}
	}
}

// current leaves out what was abandoned by rewinding. A record is only written
// after its parent, so the order of the file is that of the conversation.
func current(links []link) []link {
	byID := map[string]link{}
	last := ""
	for _, l := range links {
		byID[l.UUID] = l
		said := l.Type == "user" || l.Type == "assistant" || l.Subtype == "local_command" || l.Attachment.Type == "queued_command"
		if said && !l.Helper {
			last = l.UUID
		}
	}
	shown, messages := map[string]bool{}, map[string]bool{}
	for id := last; id != "" && !shown[id]; {
		l := byID[id]
		shown[id] = true
		if l.Message.ID != "" {
			messages[l.Message.ID] = true
		}
		if id = l.Parent; id == "" {
			id = l.LogicalParent
		}
	}
	var out []link
	for _, l := range links {
		// Tools that ran at the same time are branches too: calls of one message,
		// each with its result, of which only one leads on.
		call := l.Type == "assistant" && messages[l.Message.ID]
		result := l.Caller != "" && shown[l.Caller]
		if shown[l.UUID] || call || result {
			shown[l.UUID] = true
			out = append(out, l)
		}
	}
	return out
}

// Claude Code stores this in the place of a reply where a resumed conversation
// needs one. The model can also really answer with these words.
const noReply = "No response requested."

type record struct {
	Type    string          `json:"type"`
	Subtype string          `json:"subtype"`
	UUID    string          `json:"uuid"`
	Meta    bool            `json:"isMeta"` // not something the user wrote
	Summary bool            `json:"isCompactSummary"`
	Origin  origin          `json:"origin"`
	Error   string          `json:"error"`
	Detail  json.RawMessage `json:"toolUseResult"`
	Content json.RawMessage `json:"content"`
	Message struct {
		ID      string          `json:"id"`
		Model   string          `json:"model"`
		Content json.RawMessage `json:"content"`
	} `json:"message"`
	Attachment struct {
		Type   string          `json:"type"`
		ID     string          `json:"source_uuid"`
		Prompt json.RawMessage `json:"prompt"`
		Meta   bool            `json:"isMeta"`
		Origin origin          `json:"origin"`
	} `json:"attachment"`
}

// origin says who wrote a message, if it is known.
type origin struct {
	Kind string `json:"kind"`
}

// past puts the records of a conversation into items, in the way that run does
// with the messages of a running one.
type past struct{ replies }

func (p *past) add(r record) {
	switch {
	case r.Meta || r.Summary:
	case r.Type == "assistant" && r.Message.Model == synthetic && textOf(r.Message.Content) == noReply:
	case r.Type == "assistant":
		p.replied(message{UUID: r.UUID, Error: r.Error, Message: reply{
			ID: r.Message.ID, Model: r.Message.Model, Content: blocks(r.Message.Content),
		}})
		for _, b := range blocks(r.Message.Content) {
			switch {
			case b.Name == planTool && b.Input.Plan != "":
				p.put(conversation.Item{ID: conversation.CardID(b.ID), Kind: "text", Text: b.Input.Plan})
			case b.Name == questionTool && len(b.Input.Questions) > 0:
				p.put(conversation.Item{ID: conversation.CardID(b.ID), Kind: "text", Text: questionsAndAnswers(b.Input.Questions, nil)})
			}
		}
	case r.Type == "user":
		results := false
		for _, b := range blocks(r.Message.Content) {
			if b.Type == "tool_result" {
				results = true
				p.steps.result(b, r.Detail)
				var d struct {
					Questions []question        `json:"questions"`
					Answers   map[string]string `json:"answers"`
				}
				if json.Unmarshal(r.Detail, &d) == nil && len(d.Questions) > 0 && len(d.Answers) > 0 {
					p.put(conversation.Item{ID: conversation.CardID(b.ToolUseID), Kind: "text", Text: questionsAndAnswers(d.Questions, d.Answers)})
				}
			}
		}
		if !results {
			p.steps.CloseGroup()
			p.said(r.UUID, textOf(r.Message.Content), r.Origin)
		}
	case r.Subtype == "local_command":
		text := textOf(r.Content)
		if strings.HasPrefix(text, "<local-command-stdout>") {
			output := block{Type: "text", Text: tag(text, "local-command-stdout")}
			p.replied(message{UUID: r.UUID, Message: reply{Model: synthetic, Content: []block{output}}})
			return
		}
		p.said(r.UUID, text, r.Origin)
	case r.Attachment.Type == "queued_command" && !r.Attachment.Meta:
		// Claude read this while it worked. The record has an id of its own.
		p.said(r.Attachment.ID, textOf(r.Attachment.Prompt), r.Attachment.Origin)
	}
}

func questionsAndAnswers(questions []question, answers map[string]string) string {
	var texts []string
	for _, q := range questions {
		texts = append(texts, q.Text, answers[q.Text])
	}
	return conversation.Paragraphs(texts...)
}

func (p *past) said(id, text string, by origin) {
	if strings.HasPrefix(text, "<task-notification>") {
		p.steps.HelperEnded(tag(text, "tool-use-id"), tag(text, "status") != "completed")
		return
	}
	if text = typed(text); text != "" && (by.Kind == "" || by.Kind == "human") {
		p.put(conversation.Item{ID: id, Kind: "user", Text: text})
	}
}

// typed undoes the forms in which Claude stores what the user typed. It is
// empty for what Claude stores as the user's without them having typed it.
func typed(text string) string {
	for _, own := range []string{"<local-command-", "<bash-stdout>", "<bash-stderr>", "[Request interrupted by user"} {
		if strings.HasPrefix(text, own) {
			return ""
		}
	}
	if strings.HasPrefix(text, "<bash-input>") {
		return "! " + tag(text, "bash-input")
	}
	if strings.HasPrefix(text, "<command-") {
		return strings.TrimSpace(tag(text, "command-name") + " " + tag(text, "command-args"))
	}
	return text
}

func tag(text, name string) string {
	_, after, _ := strings.Cut(text, "<"+name+">")
	value, _, _ := strings.Cut(after, "</"+name+">")
	return value
}

func blocks(content json.RawMessage) []block {
	var out []block
	json.Unmarshal(content, &out)
	return out
}
