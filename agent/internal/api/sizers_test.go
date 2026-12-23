package api

import "testing"

func TestSizersCountsByTargetAndPane(t *testing.T) {
	s := NewSizers()
	s.Add("a", "%1")
	s.Add("a", "%1")
	s.Add("b", "%1")
	if got := s.Count("a", []string{"%1", "%2"}); got != 2 {
		t.Fatalf("count = %d, want 2", got)
	}
	s.Remove("a", "%1")
	if got := s.Count("a", []string{"%1", "%2"}); got != 1 {
		t.Fatalf("count after remove = %d, want 1", got)
	}
	var none *Sizers
	if got := none.Count("a", []string{"%1"}); got != 0 {
		t.Fatalf("nil count = %d, want 0", got)
	}
}
