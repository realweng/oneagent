package id

import (
	"fmt"
	"strings"

	"github.com/google/uuid"
)

const (
	PrefixProject    = "prj_"
	PrefixThread     = "thr_"
	PrefixTurn       = "trn_"
	PrefixApproval   = "apr_"
	PrefixLease      = "lse_"
	PrefixMcp        = "mcp_"
	PrefixToken      = "tok_"
	PrefixRun        = "run_"
	PrefixComment    = "cmt_"
	PrefixSegment    = "seg_"
	PrefixCheckpoint = "chk_"
)

// New generates a time-ordered RFC 9562 UUIDv7 with the given entity prefix.
func New(prefix string) string {
	u, err := uuid.NewV7()
	if err != nil {
		// Fallback to random v4 only if OS entropy/clock fails unexpectedly.
		u = uuid.New()
	}
	return prefix + u.String()
}

// Validate checks that value starts with prefix and has a valid UUID suffix.
func Validate(prefix, value string) error {
	if !strings.HasPrefix(value, prefix) {
		return fmt.Errorf("id %q missing expected prefix %q", value, prefix)
	}
	if _, err := uuid.Parse(strings.TrimPrefix(value, prefix)); err != nil {
		return fmt.Errorf("id %q has invalid uuid suffix: %w", value, err)
	}
	return nil
}
