package api

import "sync"

type sizerKey struct{ target, pane string }

// Sizers counts, per pane, the terminal connections that have imposed a size.
type Sizers struct {
	mu     sync.Mutex
	counts map[sizerKey]int
}

func NewSizers() *Sizers { return &Sizers{counts: map[sizerKey]int{}} }

func (s *Sizers) Add(target, pane string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.counts[sizerKey{target, pane}]++
}

func (s *Sizers) Remove(target, pane string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	k := sizerKey{target, pane}
	if s.counts[k]--; s.counts[k] <= 0 {
		delete(s.counts, k)
	}
}

// Count sums the panes' sizers. A nil Sizers counts nothing.
func (s *Sizers) Count(target string, panes []string) int {
	if s == nil {
		return 0
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	n := 0
	for _, p := range panes {
		n += s.counts[sizerKey{target, p}]
	}
	return n
}
