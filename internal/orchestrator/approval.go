package orchestrator

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"oneagent/internal/diag"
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
	TraceID    string           `json:"trace_id,omitempty"`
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
	rec       ApprovalRecord
	ch        chan ApprovalRecord
	ephemeral bool
}

// ApprovalEngine enforces Fail-Closed human approval with bounded TTLs.
type ApprovalEngine struct {
	mu       sync.Mutex
	entries  map[string]*pendingEntry
	resolved map[string]ApprovalRecord // bounded tombstones so repeat resolves report ERR_APPROVAL_FINALIZED
}

const maxResolvedTombstones = 1024

func NewApprovalEngine() *ApprovalEngine {
	return &ApprovalEngine{
		entries:  make(map[string]*pendingEntry),
		resolved: make(map[string]ApprovalRecord),
	}
}

func (e *ApprovalEngine) rememberResolvedLocked(rec ApprovalRecord) {
	if e.resolved == nil {
		e.resolved = make(map[string]ApprovalRecord)
	}
	if len(e.resolved) >= maxResolvedTombstones {
		for id := range e.resolved {
			delete(e.resolved, id)
			if len(e.resolved) < maxResolvedTombstones/2 {
				break
			}
		}
	}
	e.resolved[rec.ID] = rec
}

// Register creates a pending approval without blocking (used by daemon RPC / async gates).
func (e *ApprovalEngine) Register(rec ApprovalRecord, ttl time.Duration) ApprovalRecord {
	return e.RegisterContext(context.Background(), rec, ttl)
}

// RegisterContext creates a pending approval and records diagnostic timing under ctx's trace_id.
func (e *ApprovalEngine) RegisterContext(ctx context.Context, rec ApprovalRecord, ttl time.Duration) ApprovalRecord {
	return e.registerInternal(ctx, rec, ttl, false)
}

// RegisterEphemeralContext registers an approval that has no Wait consumer (daemon RPC gates).
// Its entry is dropped from the in-memory table as soon as it is resolved or expires.
func (e *ApprovalEngine) RegisterEphemeralContext(ctx context.Context, rec ApprovalRecord, ttl time.Duration) ApprovalRecord {
	return e.registerInternal(ctx, rec, ttl, true)
}

func (e *ApprovalEngine) registerInternal(ctx context.Context, rec ApprovalRecord, ttl time.Duration, ephemeral bool) ApprovalRecord {
	end := diag.StartSpan(ctx, "orchestrator", "approval.register")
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
	if rec.TraceID == "" {
		rec.TraceID = diag.TraceIDFromContext(ctx)
	}

	e.mu.Lock()
	e.entries[rec.ID] = &pendingEntry{
		rec:       rec,
		ch:        make(chan ApprovalRecord, 1),
		ephemeral: ephemeral,
	}
	e.mu.Unlock()
	end(
		slog.String("approval_id", rec.ID),
		slog.String("risk_level", rec.RiskLevel),
	)
	return rec
}

// Request blocks until the approval is resolved or ttl/ctx expires.
// Fail-Closed: timeout or cancellation always returns DecisionExpired/DecisionDenied.
func (e *ApprovalEngine) Request(ctx context.Context, rec ApprovalRecord, ttl time.Duration) ApprovalRecord {
	reg := e.RegisterContext(ctx, rec, ttl)
	return e.Wait(ctx, reg.ID)
}

// Wait blocks until a previously-registered approval is resolved, expires, or ctx is canceled.
// Fail-Closed: timeout or cancellation always converges to DecisionExpired.
func (e *ApprovalEngine) Wait(ctx context.Context, approvalID string) ApprovalRecord {
	end := diag.StartSpan(ctx, "orchestrator", "approval.wait")

	e.mu.Lock()
	ent, ok := e.entries[approvalID]
	var reg ApprovalRecord
	if ok {
		reg = ent.rec
	}
	e.mu.Unlock()
	if !ok {
		end(slog.String("approval_id", approvalID), slog.String("err_code", "ERR_APPROVAL_NOT_FOUND"))
		return ApprovalRecord{ID: approvalID, Decision: DecisionExpired, Reason: "approval not found (fail-closed)"}
	}
	if reg.Decision != DecisionPending {
		e.mu.Lock()
		e.rememberResolvedLocked(reg)
		delete(e.entries, approvalID)
		e.mu.Unlock()
		end(
			slog.String("approval_id", reg.ID),
			slog.String("decision", string(reg.Decision)),
			slog.String("risk_level", reg.RiskLevel),
		)
		return reg
	}

	timer := time.NewTimer(time.Until(reg.ExpiresAt))
	defer timer.Stop()

	var final ApprovalRecord
	select {
	case resolved := <-ent.ch:
		final = resolved
	case <-timer.C:
		final = e.expire(reg.ID, "approval timed out (fail-closed)")
	case <-ctx.Done():
		final = e.expire(reg.ID, "approval canceled (fail-closed)")
	}
	e.mu.Lock()
	e.rememberResolvedLocked(final)
	delete(e.entries, approvalID)
	e.mu.Unlock()
	if diag.Enabled() {
		attrs := []slog.Attr{
			slog.String("approval_id", final.ID),
			slog.String("decision", string(final.Decision)),
			slog.String("risk_level", final.RiskLevel),
		}
		if final.Decision == DecisionExpired {
			attrs = append(attrs, slog.String("err_code", "ERR_APPROVAL_EXPIRED"))
		}
		end(attrs...)
	}
	return final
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
	return e.ResolveContext(context.Background(), approvalID, allow, actor, reason)
}

// ResolveContext records an explicit approve/deny decision and emits diagnostic resolution latency.
func (e *ApprovalEngine) ResolveContext(ctx context.Context, approvalID string, allow bool, actor, reason string) (ApprovalRecord, error) {
	end := diag.StartSpan(ctx, "orchestrator", "approval.resolve")
	e.mu.Lock()
	ent, ok := e.entries[approvalID]
	if !ok {
		tomb, known := e.resolved[approvalID]
		e.mu.Unlock()
		if known {
			end(slog.String("approval_id", approvalID), slog.String("err_code", "ERR_APPROVAL_FINALIZED"))
			return tomb, fmt.Errorf("%w: %q (%s)", ErrApprovalFinalized, approvalID, tomb.Decision)
		}
		end(slog.String("approval_id", approvalID), slog.String("err_code", "ERR_APPROVAL_NOT_FOUND"))
		return ApprovalRecord{}, fmt.Errorf("%w: %q", ErrApprovalNotFound, approvalID)
	}
	if ent.rec.Decision != DecisionPending {
		rec := ent.rec
		e.mu.Unlock()
		end(slog.String("approval_id", approvalID), slog.String("err_code", "ERR_APPROVAL_FINALIZED"))
		return rec, fmt.Errorf("%w: %q (%s)", ErrApprovalFinalized, approvalID, rec.Decision)
	}
	now := time.Now().UTC()
	if now.After(ent.rec.ExpiresAt) {
		ent.rec.Decision = DecisionExpired
		ent.rec.Reason = ErrApprovalExpired.Error()
		rec := ent.rec
		if ent.ephemeral {
			e.rememberResolvedLocked(rec)
			delete(e.entries, approvalID)
		}
		e.mu.Unlock()
		end(slog.String("approval_id", approvalID), slog.String("err_code", "ERR_APPROVAL_EXPIRED"))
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
	if ent.ephemeral {
		// RPC gate registrations have no Wait consumer: drop once resolved to bound memory,
		// retaining a tombstone so repeat resolves still report ERR_APPROVAL_FINALIZED.
		e.rememberResolvedLocked(rec)
		delete(e.entries, approvalID)
	}
	e.mu.Unlock()
	if diag.Enabled() {
		waitMs := diag.RoundMS(now.Sub(rec.CreatedAt))
		end(
			slog.String("approval_id", approvalID),
			slog.String("decision", string(rec.Decision)),
			slog.Float64("wait_ms", waitMs),
		)
	}
	return rec, nil
}

// ListPending returns all currently pending, non-expired approvals.
func (e *ApprovalEngine) ListPending() []ApprovalRecord {
	e.mu.Lock()
	defer e.mu.Unlock()
	now := time.Now().UTC()
	var out []ApprovalRecord
	for id, ent := range e.entries {
		if ent.rec.Decision == DecisionPending {
			if now.After(ent.rec.ExpiresAt) {
				ent.rec.Decision = DecisionExpired
				ent.rec.Reason = "approval timed out (fail-closed)"
				if ent.ephemeral {
					e.rememberResolvedLocked(ent.rec)
					delete(e.entries, id)
				}
				continue
			}
			out = append(out, ent.rec)
		} else if ent.ephemeral {
			e.rememberResolvedLocked(ent.rec)
			delete(e.entries, id)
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
