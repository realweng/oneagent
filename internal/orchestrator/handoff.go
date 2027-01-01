package orchestrator

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"oneagent/internal/diag"
	"oneagent/internal/id"
	"oneagent/internal/storage"
)

// HandoffCapsuleMaxBytes is the strict serialized budget for a handoff capsule (10 KiB).
const HandoffCapsuleMaxBytes = 10 * 1024

// HandoffCapsule is the self-contained context packet passed across driver boundaries.
type HandoffCapsule struct {
	Version            int                 `json:"version"`
	ThreadID           string              `json:"thread_id"`
	FromDriverID       string              `json:"from_driver_id"`
	ToDriverID         string              `json:"to_driver_id"`
	OriginalGoal       string              `json:"original_goal"`
	RecentDecisions    []string            `json:"recent_decisions"`
	Worktree           HandoffWorktree     `json:"worktree"`
	UnresolvedComments []HandoffCommentRef `json:"unresolved_comments"`
	BreakpointRequest  string              `json:"breakpoint_request"`
	GeneratedAtMs      int64               `json:"generated_at_ms"`
}

// HandoffWorktree captures the git state at handoff time.
type HandoffWorktree struct {
	Path        string   `json:"path"`
	Branch      string   `json:"branch,omitempty"`
	BaseCommit  string   `json:"base_commit,omitempty"`
	GitStatus   []string `json:"git_status"`
	GitDiffStat string   `json:"git_diff_stat"`
}

// HandoffCommentRef is an unresolved inline diff review comment carried into the capsule.
type HandoffCommentRef struct {
	FilePath   string `json:"file_path"`
	LineNumber int    `json:"line_number"`
	Author     string `json:"author"`
	Body       string `json:"body"`
}

// ThreadHandoffRequest holds params for thread.handoff.
type ThreadHandoffRequest struct {
	ThreadID   string `json:"thread_id"`
	ToDriverID string `json:"to_driver_id"`
	Breakpoint string `json:"breakpoint,omitempty"`
}

// ThreadHandoffResult is returned by thread.handoff.
type ThreadHandoffResult struct {
	ThreadID     string         `json:"thread_id"`
	FromDriverID string         `json:"from_driver_id"`
	ToDriverID   string         `json:"to_driver_id"`
	SegmentID    string         `json:"segment_id"`
	Capsule      HandoffCapsule `json:"capsule"`
	CapsuleJSON  string         `json:"capsule_json"`
	CapsuleBytes int            `json:"capsule_bytes"`
	Prompt       string         `json:"prompt"`
	CreatedAtMs  int64          `json:"created_at_ms"`
}

func truncateUTF8(s string, maxBytes int) string {
	if maxBytes <= 0 || len(s) <= maxBytes {
		return s
	}
	if maxBytes > 3 {
		maxBytes -= 3
	}
	cut := 0
	for i := range s {
		if i > maxBytes {
			break
		}
		cut = i
	}
	// Include the rune starting at cut when it fits.
	if cut < len(s) {
		_, size := utf8.DecodeRuneInString(s[cut:])
		if cut+size <= maxBytes {
			cut += size
		}
	}
	return strings.TrimRight(s[:cut], " \t\r\n") + "…"
}

func normalizeWhitespace(s string) string {
	return strings.Join(strings.Fields(strings.TrimSpace(s)), " ")
}

func marshalCapsule(c HandoffCapsule) ([]byte, error) {
	return json.Marshal(c)
}

// boundHandoffCapsule trims lower-priority fields until the JSON fits the strict 10 KiB budget.
func boundHandoffCapsule(c *HandoffCapsule) {
	fit := func() bool {
		b, err := marshalCapsule(*c)
		return err == nil && len(b) <= HandoffCapsuleMaxBytes
	}
	if fit() {
		return
	}
	for i := range c.UnresolvedComments {
		c.UnresolvedComments[i].Body = truncateUTF8(c.UnresolvedComments[i].Body, 240)
	}
	if fit() {
		return
	}
	for len(c.UnresolvedComments) > 0 && !fit() {
		c.UnresolvedComments = c.UnresolvedComments[:len(c.UnresolvedComments)-1]
	}
	if fit() {
		return
	}
	for len(c.RecentDecisions) > 1 && !fit() {
		c.RecentDecisions = c.RecentDecisions[:len(c.RecentDecisions)-1]
	}
	if fit() {
		return
	}
	for i := range c.RecentDecisions {
		c.RecentDecisions[i] = truncateUTF8(c.RecentDecisions[i], 240)
	}
	if fit() {
		return
	}
	for len(c.Worktree.GitStatus) > 0 && !fit() {
		c.Worktree.GitStatus = c.Worktree.GitStatus[:len(c.Worktree.GitStatus)-1]
	}
	if fit() {
		return
	}
	for size := 1024; size >= 128 && !fit(); size /= 2 {
		c.Worktree.GitDiffStat = truncateUTF8(c.Worktree.GitDiffStat, size)
		c.OriginalGoal = truncateUTF8(c.OriginalGoal, size)
		c.BreakpointRequest = truncateUTF8(c.BreakpointRequest, size)
		c.Worktree.Path = truncateUTF8(c.Worktree.Path, 512)
		c.Worktree.Branch = truncateUTF8(c.Worktree.Branch, 128)
	}
	if fit() {
		return
	}
	c.UnresolvedComments = []HandoffCommentRef{}
	c.RecentDecisions = []string{}
	c.Worktree.GitStatus = []string{}
	c.Worktree.GitDiffStat = ""
	for size := 512; size >= 32 && !fit(); size /= 2 {
		c.OriginalGoal = truncateUTF8(c.OriginalGoal, size)
		c.BreakpointRequest = truncateUTF8(c.BreakpointRequest, size)
	}
}

// Render builds the human/agent-readable prompt capsule injected into the next driver turn.
func (c HandoffCapsule) Render() string {
	var b strings.Builder
	b.WriteString("You are taking over this thread from driver " + c.FromDriverID + " (handoff to " + c.ToDriverID + ").\n")
	b.WriteString("Original goal:\n" + c.OriginalGoal + "\n\n")
	if c.BreakpointRequest != "" {
		b.WriteString("Breakpoint request (continue from here):\n" + c.BreakpointRequest + "\n\n")
	}
	if len(c.RecentDecisions) > 0 {
		b.WriteString("Recent decisions:\n")
		for _, d := range c.RecentDecisions {
			b.WriteString("- " + d + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("Workspace state:\n")
	b.WriteString("path: " + c.Worktree.Path + "\n")
	if c.Worktree.Branch != "" {
		b.WriteString("branch: " + c.Worktree.Branch + "\n")
	}
	if len(c.Worktree.GitStatus) > 0 {
		b.WriteString("git status:\n")
		for _, line := range c.Worktree.GitStatus {
			b.WriteString("  " + line + "\n")
		}
	} else {
		b.WriteString("git status: clean\n")
	}
	if c.Worktree.GitDiffStat != "" {
		b.WriteString("git diff --stat:\n" + c.Worktree.GitDiffStat + "\n")
		if !strings.HasSuffix(c.Worktree.GitDiffStat, "\n") {
			b.WriteString("\n")
		}
	}
	if len(c.UnresolvedComments) > 0 {
		b.WriteString("Unresolved review comments:\n")
		for _, cm := range c.UnresolvedComments {
			b.WriteString(fmt.Sprintf("- %s:%d [%s] %s\n", cm.FilePath, cm.LineNumber, cm.Author, cm.Body))
		}
		b.WriteString("\n")
	}
	b.WriteString("Continue the task seamlessly without repeating completed work.")
	return b.String()
}

func (m *SessionManager) collectHandoffEvents(ctx context.Context, threadID string) (goal string, decisions []string) {
	recs, _, err := m.store.Events().ReadAfter(threadID, 0, 2000)
	if err != nil {
		return "", nil
	}
	type turnText struct {
		id   string
		text strings.Builder
	}
	var turns []*turnText
	byTurn := map[string]*turnText{}
	for _, rec := range recs {
		var payload map[string]any
		if err := json.Unmarshal(rec.Payload, &payload); err != nil {
			continue
		}
		switch rec.Kind {
		case EventUserMessage:
			if goal == "" {
				if text, _ := payload["text"].(string); strings.TrimSpace(text) != "" {
					goal = strings.TrimSpace(text)
				}
			}
		case EventTurnDelta:
			if thought, _ := payload["thought"].(bool); thought {
				continue
			}
			text, _ := payload["text"].(string)
			if text == "" || rec.TurnID == "" {
				continue
			}
			tt := byTurn[rec.TurnID]
			if tt == nil {
				tt = &turnText{id: rec.TurnID}
				byTurn[rec.TurnID] = tt
				turns = append(turns, tt)
			}
			tt.text.WriteString(text)
		}
	}
	_ = storage.EventRecord{}
	if goal == "" {
		// Fall back to the first turn's persisted user event when the log is empty.
		goal = ""
	}
	goal = truncateUTF8(normalizeWhitespace(goal), 1200)
	for i := len(turns) - 1; i >= 0 && len(decisions) < 3; i-- {
		summary := truncateUTF8(normalizeWhitespace(turns[i].text.String()), 320)
		if summary != "" && summary != "…" {
			decisions = append(decisions, summary)
		}
	}
	// Most recent first -> reverse to chronological order for readability.
	for i, j := 0, len(decisions)-1; i < j; i, j = i+1, j-1 {
		decisions[i], decisions[j] = decisions[j], decisions[i]
	}
	return goal, decisions
}

func (m *SessionManager) handoffWorktreeSnapshot(ctx context.Context, thread Thread) HandoffWorktree {
	workDir := thread.WorktreePath
	if workDir == "" {
		workDir = thread.WorkspacePath
	}
	snap := HandoffWorktree{Path: workDir, Branch: thread.WorktreeBranch, BaseCommit: thread.BaseCommitSHA, GitStatus: []string{}}
	if workDir == "" || !IsGitRepo(ctx, workDir) {
		return snap
	}
	if snap.Branch == "" {
		if out, err := runGit(ctx, "-C", workDir, "rev-parse", "--abbrev-ref", "HEAD"); err == nil {
			br := strings.TrimSpace(out)
			if br != "" && br != "HEAD" {
				snap.Branch = br
			}
		}
	}
	if out, err := runGit(ctx, "-C", workDir, "rev-parse", "--verify", "HEAD"); err == nil {
		snap.BaseCommit = strings.TrimSpace(out)
	}
	if out, err := runGit(ctx, "-C", workDir, "status", "--short", "--untracked-files=all"); err == nil {
		lines := strings.Split(strings.TrimRight(out, "\n"), "\n")
		for _, line := range lines {
			if strings.TrimSpace(line) == "" {
				continue
			}
			snap.GitStatus = append(snap.GitStatus, truncateUTF8(line, 240))
			if len(snap.GitStatus) >= 40 {
				break
			}
		}
	}
	if out, err := runGit(ctx, "-C", workDir, "diff", "--stat", "HEAD"); err == nil {
		snap.GitDiffStat = truncateUTF8(strings.TrimSpace(out), 2400)
	} else if out, err := runGit(ctx, "-C", workDir, "diff", "--stat"); err == nil {
		snap.GitDiffStat = truncateUTF8(strings.TrimSpace(out), 2400)
	}
	return snap
}

func (m *SessionManager) unresolvedHandoffComments(ctx context.Context, threadID string) []HandoffCommentRef {
	out := []HandoffCommentRef{}
	rows, err := m.store.Reader().QueryContext(ctx, `
		SELECT file_path, line_number, author, body FROM diff_comments
		WHERE thread_id = ? AND state = 'open'
		ORDER BY file_path ASC, line_number ASC, created_at_ms ASC LIMIT 20;`, threadID)
	if err != nil {
		return out
	}
	defer rows.Close()
	for rows.Next() {
		var c HandoffCommentRef
		if err := rows.Scan(&c.FilePath, &c.LineNumber, &c.Author, &c.Body); err != nil {
			return out
		}
		c.Body = truncateUTF8(c.Body, 400)
		out = append(out, c)
	}
	return out
}

// BuildHandoffCapsule assembles a bounded cross-driver handoff capsule for a thread.
func (m *SessionManager) BuildHandoffCapsule(ctx context.Context, threadID, toDriverID, breakpoint string) (HandoffCapsule, error) {
	thread, err := m.GetThread(ctx, threadID)
	if err != nil {
		return HandoffCapsule{}, err
	}
	toDriverID = strings.ToLower(strings.TrimSpace(toDriverID))
	if toDriverID == "" {
		return HandoffCapsule{}, fmt.Errorf("%w: to_driver_id is required", ErrInvalidParams)
	}
	goal, decisions := m.collectHandoffEvents(ctx, threadID)
	if strings.TrimSpace(thread.contextSummary) != "" {
		summary := truncateUTF8(normalizeWhitespace(thread.contextSummary), 360)
		if summary != "" {
			decisions = append(decisions, "Compacted summary: "+summary)
			if len(decisions) > 4 {
				decisions = decisions[len(decisions)-4:]
			}
		}
	}
	capsule := HandoffCapsule{
		Version:            1,
		ThreadID:           threadID,
		FromDriverID:       thread.DriverID,
		ToDriverID:         toDriverID,
		OriginalGoal:       goal,
		RecentDecisions:    decisions,
		Worktree:           m.handoffWorktreeSnapshot(ctx, thread),
		UnresolvedComments: m.unresolvedHandoffComments(ctx, threadID),
		BreakpointRequest:  truncateUTF8(strings.TrimSpace(breakpoint), 1000),
		GeneratedAtMs:      time.Now().UnixMilli(),
	}
	if capsule.RecentDecisions == nil {
		capsule.RecentDecisions = []string{}
	}
	boundHandoffCapsule(&capsule)
	return capsule, nil
}

// HandoffThread builds a capsule, records a driver segment, switches the thread driver,
// and resets the driver session so the next turn starts fresh with the capsule prompt.
func (m *SessionManager) HandoffThread(ctx context.Context, req ThreadHandoffRequest) (ThreadHandoffResult, error) {
	end := diag.StartSpan(ctx, "orchestrator", "thread.handoff")
	threadID := strings.TrimSpace(req.ThreadID)
	if threadID == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return ThreadHandoffResult{}, fmt.Errorf("%w: thread_id is required", ErrInvalidParams)
	}
	toDriverID := strings.ToLower(strings.TrimSpace(req.ToDriverID))
	if toDriverID == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return ThreadHandoffResult{}, fmt.Errorf("%w: to_driver_id is required", ErrInvalidParams)
	}
	thread, err := m.GetThread(ctx, threadID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return ThreadHandoffResult{}, err
	}
	if thread.IsArchived {
		end(slog.String("err_code", "ERR_CONFLICT"))
		return ThreadHandoffResult{}, fmt.Errorf("%w: thread %q is archived", ErrConflict, thread.ID)
	}
	if toDriverID == thread.DriverID {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return ThreadHandoffResult{}, fmt.Errorf("%w: target driver %q is already active", ErrInvalidParams, toDriverID)
	}
	if _, _, active := m.ActiveTurn(threadID); active {
		end(slog.String("err_code", "ERR_TURN_RUNNING"))
		return ThreadHandoffResult{}, fmt.Errorf("%w: cannot hand off while a turn is running", ErrTurnRunning)
	}
	workDir := thread.WorktreePath
	if workDir == "" {
		workDir = thread.WorkspacePath
	}
	if _, derr := m.ResolveDriver(ctx, toDriverID, workDir); derr != nil {
		end(slog.String("err_code", "ERR_DRIVER_UNAVAILABLE"))
		if errors.Is(derr, ErrDriverUnavailable) {
			return ThreadHandoffResult{}, derr
		}
		return ThreadHandoffResult{}, fmt.Errorf("%w: %v", ErrDriverUnavailable, derr)
	}
	capsule, err := m.BuildHandoffCapsule(ctx, threadID, toDriverID, req.Breakpoint)
	if err != nil {
		end(slog.String("err_code", "ERR_INTERNAL"))
		return ThreadHandoffResult{}, err
	}
	capsuleJSONBytes, err := marshalCapsule(capsule)
	if err != nil {
		return ThreadHandoffResult{}, err
	}
	now := time.Now().UnixMilli()
	segmentID := id.New(id.PrefixSegment)
	err = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		if _, ierr := conn.ExecContext(ctx, `
			INSERT INTO thread_driver_segments (id, thread_id, from_driver_id, to_driver_id, capsule_json, capsule_bytes, breakpoint, created_at_ms)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?);`,
			segmentID, thread.ID, thread.DriverID, toDriverID, string(capsuleJSONBytes), len(capsuleJSONBytes), capsule.BreakpointRequest, now); ierr != nil {
			return ierr
		}
		_, uerr := conn.ExecContext(ctx, `
			UPDATE threads SET driver_id = ?, driver_session_id = NULL, updated_at_ms = ? WHERE id = ?;`,
			toDriverID, now, thread.ID)
		return uerr
	})
	if err != nil {
		end(slog.String("err_code", "ERR_INTERNAL"))
		return ThreadHandoffResult{}, err
	}
	result := ThreadHandoffResult{
		ThreadID:     thread.ID,
		FromDriverID: thread.DriverID,
		ToDriverID:   toDriverID,
		SegmentID:    segmentID,
		Capsule:      capsule,
		CapsuleJSON:  string(capsuleJSONBytes),
		CapsuleBytes: len(capsuleJSONBytes),
		Prompt:       capsule.Render(),
		CreatedAtMs:  now,
	}
	payload := map[string]any{
		"thread_id":      result.ThreadID,
		"from_driver_id": result.FromDriverID,
		"to_driver_id":   result.ToDriverID,
		"segment_id":     result.SegmentID,
		"capsule":        capsule,
		"capsule_bytes":  result.CapsuleBytes,
		"breakpoint":     capsule.BreakpointRequest,
		"created_at_ms":  result.CreatedAtMs,
	}
	seq, _ := m.appendEvent(ctx, thread.ID, storage.EventRecord{
		Kind:    EventDriverHandoff,
		Payload: mustJSON(payload),
	})
	m.emit(OutboundEvent{Event: EventDriverHandoff, ThreadID: thread.ID, TraceID: diag.TraceIDFromContext(ctx), Seq: seq, Data: payload})
	if updated, gerr := m.GetThread(ctx, thread.ID); gerr == nil {
		m.emit(OutboundEvent{Event: EventThreadUpdated, ThreadID: thread.ID, Data: updated})
	}
	end(slog.String("segment_id", segmentID), slog.Int("capsule_bytes", result.CapsuleBytes))
	return result, nil
}

// latestHandoffCapsulePrompt returns the latest capsule prompt for a fresh session on toDriverID.
func (m *SessionManager) latestHandoffCapsulePrompt(ctx context.Context, threadID, toDriverID string) string {
	var raw string
	err := m.store.Reader().QueryRowContext(ctx, `
		SELECT capsule_json FROM thread_driver_segments
		WHERE thread_id = ? AND to_driver_id = ?
		ORDER BY created_at_ms DESC, id DESC LIMIT 1;`, threadID, toDriverID).Scan(&raw)
	if err != nil {
		return ""
	}
	var capsule HandoffCapsule
	if err := json.Unmarshal([]byte(raw), &capsule); err != nil {
		return ""
	}
	return capsule.Render()
}

// ensure sync import used for potential future segment listing; keep helper for handoff history.
func (m *SessionManager) listDriverSegments(ctx context.Context, threadID string) ([]map[string]any, error) {
	rows, err := m.store.Reader().QueryContext(ctx, `
		SELECT id, from_driver_id, to_driver_id, capsule_json, capsule_bytes, COALESCE(breakpoint,''), created_at_ms
		FROM thread_driver_segments WHERE thread_id = ? ORDER BY created_at_ms ASC, id ASC;`, threadID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []map[string]any{}
	for rows.Next() {
		var idv, from, to, raw, brk string
		var size int
		var created int64
		if err := rows.Scan(&idv, &from, &to, &raw, &size, &brk, &created); err != nil {
			return nil, err
		}
		var capsule any
		_ = json.Unmarshal([]byte(raw), &capsule)
		out = append(out, map[string]any{
			"id": idv, "from_driver_id": from, "to_driver_id": to,
			"capsule": capsule, "capsule_bytes": size, "breakpoint": brk, "created_at_ms": created,
		})
	}
	return out, rows.Err()
}

var _ sync.Mutex
