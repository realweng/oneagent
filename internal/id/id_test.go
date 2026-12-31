package id

import (
	"testing"
)

func TestNewAndValidate(t *testing.T) {
	prefixes := []string{
		PrefixProject, PrefixThread, PrefixTurn, PrefixApproval,
		PrefixLease, PrefixMcp, PrefixToken, PrefixRun, PrefixComment,
	}
	for _, p := range prefixes {
		got := New(p)
		if err := Validate(p, got); err != nil {
			t.Fatalf("Validate(%q, %q) failed: %v", p, got, err)
		}
	}
	if err := Validate(PrefixThread, "prj_0193a8f0-0000-7000-8000-000000000000"); err == nil {
		t.Fatal("expected prefix mismatch error")
	}
	if err := Validate(PrefixThread, "thr_not-a-uuid"); err == nil {
		t.Fatal("expected invalid uuid error")
	}
}
