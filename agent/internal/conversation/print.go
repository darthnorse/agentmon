package conversation

import (
	"encoding/json"
	"fmt"
	"io"
	"regexp"
	"strings"
	"unicode"
)

const heading = "Open this conversation in the AgentMon app to read and answer it. Typing here does nothing."

// Print writes a conversation as plain text, as it grows. It does not return.
func Print(w io.Writer, c *Conversation) {
	fmt.Fprint(w, heading)
	p := printer{w: w, printed: map[string]int{}}
	l := c.listen()
	for range l.wake {
		for _, data := range l.take() {
			var m struct {
				T            string
				ID           string
				Text         string
				Item         Item
				Items        []Item
				Status       string
				EndedBecause string
			}
			json.Unmarshal(data, &m)
			switch m.T {
			case "state":
				for _, item := range m.Items {
					p.item(item)
				}
				p.ended(m.Status, m.EndedBecause)
			case "item":
				p.item(m.Item)
			case "text":
				p.write(m.ID, m.Text)
			}
		}
	}
}

type printer struct {
	w       io.Writer
	printed map[string]int // bytes of each item
	last    string         // id of the item that was written to last
	said    string         // what was written last
	reason  string         // why the program has ended, if it has
}

// item writes what is new. Only a text grows; the others are written as they
// first were.
func (p *printer) item(item Item) {
	printed, known := p.printed[item.ID]
	switch {
	case !known:
		p.write(item.ID, words(item))
	case item.Kind == "text" && printed < len(item.Text):
		p.write(item.ID, item.Text[printed:])
	}
}

func (p *printer) write(id, text string) {
	if id != p.last {
		fmt.Fprintln(p.w)
	}
	p.last = id
	p.printed[id] += len(text)
	p.said = text
	io.WriteString(p.w, plain(text))
}

// ended writes the reason, unless the notice of a crash has just given it.
func (p *printer) ended(status, reason string) {
	if status != StatusEnded {
		reason = ""
	}
	if reason != p.reason && !strings.HasSuffix(p.said, reason) {
		fmt.Fprint(p.w, "\n"+plain(reason))
		p.last = ""
	}
	p.reason = reason
}

func words(item Item) string {
	switch {
	case item.Kind == "user":
		return "> " + item.Text
	case item.Step != nil:
		return "- " + item.Step.Title
	case item.Request != nil:
		r := item.Request
		text := r.Title
		for _, more := range []string{r.Command, r.Text} {
			if more != "" {
				text += "\n" + more
			}
		}
		for _, q := range r.Questions {
			text += "\n" + q.Text
		}
		return text
	}
	return item.Text
}

var escapeCodes = regexp.MustCompile(`\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b[ -/]*[0-~]?`)

func plain(text string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) && r != '\n' && r != '\t' {
			return -1
		}
		return r
	}, escapeCodes.ReplaceAllString(text, ""))
}
