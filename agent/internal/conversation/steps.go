package conversation

import (
	"fmt"
	"strings"
)

const (
	StepRunning = "running"
	StepDone    = "done"
	StepFailed  = "failed"
)

// Steps turns what a program does into items, live and from its history.
// Helpers that it starts one after the other are one item.
type Steps struct {
	put     func(Item)
	running map[string]Step
	helpers map[string]*helper
	group   *group // where the next helper belongs, if any
}

type helper struct {
	group *group
	state string
}

type group struct {
	id      string
	helpers []*helper
}

// Collect returns what takes the place of Put for a history, and fills a list.
func Collect(items *[]Item) (put func(Item)) {
	at := map[string]int{}
	return func(item Item) {
		if i, known := at[item.ID]; known {
			(*items)[i] = item
			return
		}
		at[item.ID] = len(*items)
		*items = append(*items, item)
	}
}

func NewSteps(put func(Item)) *Steps {
	return &Steps{put: put, running: map[string]Step{}, helpers: map[string]*helper{}}
}

func (s *Steps) Begin(id string, step Step) {
	s.CloseGroup()
	step.State = StepRunning
	s.running[id] = step
	s.show(id, step)
}

func (s *Steps) Running(id string) (step Step, running bool) {
	step, running = s.running[id]
	return step, running
}

func (s *Steps) Finish(id string, step Step) {
	delete(s.running, id)
	s.show(id, step)
}

// Helper starts one. The first of a group gives the item its id.
func (s *Steps) Helper(item, id string) {
	if s.group == nil {
		s.group = &group{id: item}
	}
	h := &helper{group: s.group, state: StepRunning}
	s.helpers[id] = h
	s.group.helpers = append(s.group.helpers, h)
	s.showGroup(s.group)
}

func (s *Steps) HelperEnded(id string, badly bool) {
	h := s.helpers[id]
	if h == nil || h.state != StepRunning {
		return
	}
	h.state = StepDone
	if badly {
		h.state = StepFailed
	}
	s.showGroup(h.group)
}

// CloseGroup says that another item follows, so the next helper is a new step.
func (s *Steps) CloseGroup() { s.group = nil }

// End is for steps and helpers that get no result because the turn is over or
// the program has gone. What goesOn is true for keeps running.
func (s *Steps) End(goesOn func(id string) bool) {
	for id, step := range s.running {
		if !goesOn(id) {
			step.State = StepFailed
			s.Finish(id, step)
		}
	}
	for id := range s.helpers {
		if !goesOn(id) {
			s.HelperEnded(id, true)
		}
	}
	s.CloseGroup()
}

// EndAll is for when the program has gone.
func (s *Steps) EndAll() { s.End(func(string) bool { return false }) }

func (s *Steps) show(id string, step Step) { s.put(Item{ID: id, Kind: "step", Step: &step}) }

func (s *Steps) showGroup(g *group) {
	step := Step{Verb: "helper", Title: "1 helper", State: StepDone}
	if n := len(g.helpers); n > 1 {
		step.Title = fmt.Sprintf("%d helpers", n)
	}
	for _, h := range g.helpers {
		if h.state == StepRunning {
			step.State = StepRunning
			break
		}
		if h.state == StepFailed {
			step.State = StepFailed
		}
	}
	s.show(g.id, step)
}

// WholeFile is the diff of a file that is new, with the mark "+", or deleted,
// with "-".
func WholeFile(mark, text string) string {
	if text == "" {
		return ""
	}
	header := "@@ -0,0 +1,%d @@\n"
	if mark == "-" {
		header = "@@ -1,%d +0,0 @@\n"
	}
	lines := strings.Split(strings.TrimSuffix(text, "\n"), "\n")
	return fmt.Sprintf(header, len(lines)) + mark + strings.Join(lines, "\n"+mark) + "\n"
}
