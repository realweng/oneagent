package orchestrator

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"oneagent/internal/id"
)

type ApprovalDecision string

const (
	DecisionPending  ApprovalDecision = "pending"
	DecisionApproved ApprovalDecision = "approved"
	DecisionDenied   ApprovalDecision = "denied"
	DecisionExpired  ApprovalDecision = "expired"
)

var (
	ErrApprovalNotFound  = errors.New("approval not found")
	ErrApprovalFinalized = errors.New("approval already finalized")
	ErrApprovalExpired   = errors.New("approval expired before resolution (fail-closed)")
	ErrPathEscape        = errors.New("path escapes workspace root")
	ErrSymlinkBlocked    = errors.New("symlink traversal blocked (O_NOFOLLOW)")
)

// ApprovalRecord tracks a permission gate awaiting human TTY or UI confirmation.
type ApprovalRecord struct {
	ID         string           `json:"id"`
	ThreadID   string           `json:"thread_id"`
	TurnID     string           `json:"turn_id"`
	ToolName   string           `json:"tool_name"`
	TargetPath string           `json:"target_path,omitempty"`
	Command    string           `json:"command,omitempty"`
	RiskLevel  string           `json:"risk_level"`
	Decision   ApprovalDecision `json:"decision"`
	Actor      string           `json:"actor,omitempty"`
	Reason     string           `json:"reason,omitempty"`
	CreatedAt  time.Time        `json:"created_at"`
	ExpiresAt  time.Time        `json:"expires_at"`
}

type pendingEntry struct {
	rec ApprovalRecord
	ch  chan ApprovalRecord
}

// ApprovalEngine enforces Fail-Closed human approval with bounded TTLs.
type ApprovalEngine struct {
	mu      sync.Mutex
	entries map[string]*pendingEntry
}

func NewApprovalEngine() *ApprovalEngine {
	return &ApprovalEngine{
		entries: make(map[string]*pendingEntry),
	}
}

// Register creates a pending approval without blocking (used by daemon RPC / async gates).
func (e *ApprovalEngine) Register(rec ApprovalRecord, ttl time.Duration) ApprovalRecord {
	if rec.ID == "" {
		rec.ID = id.New(id.PrefixApproval)
	}
	if ttl <= 0 {
		ttl = 5 * time.Minute
	}
	now := time.Now().UTC()
	rec.CreatedAt = now
	rec.ExpiresAt = now.Add(ttl)
	rec.Decision = DecisionPending
	if rec.RiskLevel == "" {
		rec.RiskLevel = "medium"
	}

	e.mu.Lock()
	e.entries[rec.ID] = &pendingEntry{
		rec: rec,
		ch:  make(chan ApprovalRecord, 1),
	}
	e.mu.Unlock()
	return rec
}

// Request blocks until the approval is resolved or ttl/ctx expires.
// Fail-Closed: timeout or cancellation always returns DecisionExpired/DecisionDenied.
func (e *ApprovalEngine) Request(ctx context.Context, rec ApprovalRecord, ttl time.Duration) ApprovalRecord {
	reg := e.Register(rec, ttl)

	e.mu.Lock()
	ent := e.entries[reg.ID]
	e.mu.Unlock()

	timer := time.NewTimer(time.Until(reg.ExpiresAt))
	defer timer.Stop()

	select {
	case resolved := <-ent.ch:
		return resolved
	case <-timer.C:
		return e.expire(reg.ID, "approval timed out (fail-closed)")
	case <-ctx.Done():
		return e.expire(reg.ID, "approval canceled (fail-closed)")
	}
}

func (e *ApprovalEngine) expire(approvalID, reason string) ApprovalRecord {
	e.mu.Lock()
	defer e.mu.Unlock()
	ent, ok := e.entries[approvalID]
	if !ok {
		return ApprovalRecord{ID: approvalID, Decision: DecisionExpired, Reason: reason}
	}
	if ent.rec.Decision == DecisionPending {
		ent.rec.Decision = DecisionExpired
		ent.rec.Reason = reason
	}
	return ent.rec
}

// Resolve records an explicit approve/deny decision and unblocks any waiting caller.
func (e *ApprovalEngine) Resolve(approvalID string, allow bool, actor, reason string) (ApprovalRecord, error) {
	e.mu.Lock()
	ent, ok := e.entries[approvalID]
	if !ok {
		e.mu.Unlock()
		return ApprovalRecord{}, fmt.Errorf("%w: %q", ErrApprovalNotFound, approvalID)
	}
	if ent.rec.Decision != DecisionPending {
		rec := ent.rec
		e.mu.Unlock()
		return rec, fmt.Errorf("%w: %q (%s)", ErrApprovalFinalized, approvalID, rec.Decision)
	}
	if time.Now().UTC().After(ent.rec.ExpiresAt) {
		ent.rec.Decision = DecisionExpired
		ent.rec.Reason = ErrApprovalExpired.Error()
		rec := ent.rec
		e.mu.Unlock()
		return rec, ErrApprovalExpired
	}
	if allow {
		ent.rec.Decision = DecisionApproved
	} else {
		ent.rec.Decision = DecisionDenied
	}
	ent.rec.Actor = actor
	ent.rec.Reason = reason
	rec := ent.rec
	select {
	case ent.ch <- rec:
	default:
	}
	e.mu.Unlock()
	return rec, nil
}

// ListPending returns all currently pending, non-expired approvals.
func (e *ApprovalEngine) ListPending() []ApprovalRecord {
	e.mu.Lock()
	defer e.mu.Unlock()
	now := time.Now().UTC()
	var out []ApprovalRecord
	for _, ent := range e.entries {
		if ent.rec.Decision == DecisionPending {
			if now.After(ent.rec.ExpiresAt) {
				ent.rec.Decision = DecisionExpired
				ent.rec.Reason = "approval timed out (fail-closed)"
				continue
			}
			out = append(out, ent.rec)
		}
	}
	return out
}

// ValidateSafePath verifies that targetPath stays strictly within rootDir and
// does not traverse through any symlink pointing outside rootDir (O_NOFOLLOW discipline).
func ValidateSafePath(rootDir, targetPath string) (string, error) {
	if rootDir == "" || targetPath == "" {
		return "", errors.New("rootDir and targetPath are required")
	}
	absRoot, err := filepath.Abs(rootDir)
	if err != nil {
		return "", err
	}
	canonRoot, err := filepath.EvalSymlinks(absRoot)
	if err != nil {
		return "", fmt.Errorf("resolve root: %w", err)
	}

	candidate := targetPath
	if !filepath.IsAbs(candidate) {
		candidate = filepath.Join(canonRoot, candidate)
	} else if relFromAbs, rerr := filepath.Rel(absRoot, filepath.Clean(candidate)); rerr == nil &&
		relFromAbs != ".." && !strings.HasPrefix(relFromAbs, ".."+string(filepath.Separator)) {
		// Normalize macOS /var -> /private/var root symlink before boundary comparison.
		candidate = filepath.Join(canonRoot, relFromAbs)
	}
	cleanTarget := filepath.Clean(candidate)

	rel, err := filepath.Rel(canonRoot, cleanTarget)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", fmt.Errorf("%w: %q outside %q", ErrPathEscape, targetPath, canonRoot)
	}

	// Walk every existing component from canonRoot to cleanTarget with Lstat to reject symlinks.
	cur := canonRoot
	if rel != "." {
		for _, part := range strings.Split(rel, string(filepath.Separator)) {
			cur = filepath.Join(cur, part)
			fi, err := os.Lstat(cur)
			if err != nil {
				if os.IsNotExist(err) {
					break // Remaining components don't exist yet (safe new file/dir under verified parent).
				}
				return "", fmt.Errorf("lstat %q: %w", cur, err)
			}
			if fi.Mode()&os.ModeSymlink != 0 {
				return "", fmt.Errorf("%w: %q", ErrSymlinkBlocked, cur)
			}
		}
	}
	return cleanTarget, nil
}
