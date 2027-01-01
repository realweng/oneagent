package orchestrator

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"time"

	"oneagent/internal/diag"
	"oneagent/internal/storage"
)

const (
	SubagentRolePrimary  = "primary"
	SubagentRoleSubagent = "subagent"
	IsolationReadOnly    = "readonly"
	IsolationWorktree    = "worktree"
)

// SpawnSubagentRequest holds params for subagent.spawn.
type SpawnSubagentRequest struct {
	ParentThreadID string `json:"parent_thread_id"`
	Prompt         string `json:"prompt"`
	DriverID       string `json:"driver_id,omitempty"`
	IsolationMode  string `json:"isolation_mode,omitempty"`
	Title          string `json:"title,omitempty"`
}

// SubagentInfo is the public projection of a child subagent thread.
type SubagentInfo struct {
	ThreadID          string `json:"thread_id"`
	ParentThreadID    string `json:"parent_thread_id"`
	Title             string `json:"title"`
	DriverID          string `json:"driver_id"`
	IsolationMode     string `json:"isolation_mode"`
	Status            string `json:"status"`
	LastTurnState     string `json:"last_turn_state,omitempty"`
	ActiveTurnID      string `json:"active_turn_id,omitempty"`
	WorktreePath      string `json:"worktree_path,omitempty"`
	WorktreeBranch    string `json:"worktree_branch,omitempty"`
	LastAssistantText string `json:"last_assistant_text,omitempty"`
	CreatedAtMs       int64  `json:"created_at_ms"`
	UpdatedAtMs       int64  `json:"updated_at_ms"`
}

// SpawnSubagentResult is returned by subagent.spawn.
type SpawnSubagentResult struct {
	Subagent SubagentInfo `json:"subagent"`
	ThreadID string       `json:"thread_id"`
	TurnID   string       `json:"turn_id"`
	TraceID  string       `json:"trace_id"`
}

// ListSubagentsRequest holds params for subagent.list.
type ListSubagentsRequest struct {
	ParentThreadID string `json:"parent_thread_id"`
}

// ListSubagentsResult is returned by subagent.list.
type ListSubagentsResult struct {
	ParentThreadID string         `json:"parent_thread_id"`
	Subagents      []SubagentInfo `json:"subagents"`
}

// SubagentRequest identifies a subagent thread (optionally scoped to its parent).
type SubagentRequest struct {
	ParentThreadID    string `json:"parent_thread_id,omitempty"`
	SubagentThreadID  string `json:"subagent_thread_id"`
	ThreadID          string `json:"thread_id,omitempty"` // alias accepted from MCP tools
	TimeoutWaitMillis int    `json:"timeout_wait_ms,omitempty"`
}

// CancelSubagentResult is returned by subagent.cancel.
type CancelSubagentResult struct {
	Subagent  SubagentInfo `json:"subagent"`
	Cancelled bool         `json:"cancelled"`
	TurnID    string       `json:"turn_id,omitempty"`
}

// CollectSubagentResult is returned by subagent.collect.
type CollectSubagentResult struct {
	Subagent SubagentInfo `json:"subagent"`
	ThreadID string       `json:"thread_id"`
	Output   string       `json:"output"`
	TurnID   string       `json:"turn_id,omitempty"`
}

func (m *SessionManager) latestTurnState(ctx context.Context, threadID string) (turnID, state string) {
	_ = m.store.Reader().QueryRowContext(ctx, `
		SELECT id, state FROM turns WHERE thread_id = ? ORDER BY started_at_ms DESC LIMIT 1;`, threadID).Scan(&turnID, &state)
	return
}

func subagentStatusFromTurn(state string, active bool) string {
	if active {
		if state == "approval_pending" {
			return "approval_pending"
		}
		return "running"
	}
	switch {
	case state == "completed":
		return "completed"
	case state == "running" || state == "approval_pending":
		return "interrupted"
	case strings.HasPrefix(state, "failed") || state == "cancelled_by_user" || state == "interrupted_daemon_restart":
		return "failed"
	default:
		return "idle"
	}
}

func (m *SessionManager) subagentInfo(ctx context.Context, t Thread, includeOutput bool) SubagentInfo {
	activeTurnID, _, active := m.ActiveTurn(t.ID)
	lid, lstate := m.latestTurnState(ctx, t.ID)
	status := subagentStatusFromTurn(lstate, active)
	if t.Status == "running" || t.Status == "approval_pending" {
		status = subagentStatusFromTurn(t.Status, true)
	}
	info := SubagentInfo{
		ThreadID:       t.ID,
		ParentThreadID: t.ParentThreadID,
		Title:          t.Title,
		DriverID:       t.DriverID,
		IsolationMode:  t.IsolationMode,
		Status:         status,
		LastTurnState:  lstate,
		ActiveTurnID:   activeTurnID,
		WorktreePath:   t.WorktreePath,
		WorktreeBranch: t.WorktreeBranch,
		CreatedAtMs:    t.CreatedAtMs,
		UpdatedAtMs:    t.UpdatedAtMs,
	}
	if includeOutput || true {
		if lid == "" && lstate == "" {
			lid = ""
		}
		if lid != "" {
			info.LastAssistantText = m.subagentLastAssistantText(ctx, t.ID, lid)
		}
	}
	return info
}

func (m *SessionManager) subagentLastAssistantText(ctx context.Context, threadID, turnID string) string {
	recs, _, err := m.store.Events().ReadAfter(threadID, 0, 4000)
	if err != nil {
		return ""
	}
	var b strings.Builder
	currentTurn := ""
	for _, rec := range recs {
		if turnID != "" && rec.TurnID != "" && rec.TurnID != turnID {
			continue
		}
		if rec.Kind == EventTurnStarted && rec.TurnID != "" {
			if currentTurn != "" && currentTurn != rec.TurnID && b.Len() > 0 && (turnID == "" || currentTurn == turnID) {
				break
			}
			currentTurn = rec.TurnID
			continue
		}
		if rec.Kind != EventTurnDelta {
			continue
		}
		var payload map[string]any
		if json.Unmarshal(rec.Payload, &payload) != nil {
			continue
		}
		if thought, _ := payload["thought"].(bool); thought {
			continue
		}
		text, _ := payload["text"].(string)
		if text == "" {
			continue
		}
		if currentTurn == "" {
			currentTurn = rec.TurnID
		}
		b.WriteString(text)
	}
	return truncateUTF8(strings.TrimSpace(b.String()), 32000)
}

func (m *SessionManager) subagentThread(ctx context.Context, req SubagentRequest) (Thread, error) {
	childID := strings.TrimSpace(req.SubagentThreadID)
	if childID == "" {
		childID = strings.TrimSpace(req.ThreadID)
	}
	parentID := strings.TrimSpace(req.ParentThreadID)
	if childID == "" {
		return Thread{}, fmt.Errorf("%w: subagent_thread_id is required", ErrInvalidParams)
	}
	if parentID != "" && parentID == childID {
		return Thread{}, fmt.Errorf("%w: thread %q is not a subagent", ErrSubagentNotFound, childID)
	}
	t, err := m.GetThread(ctx, childID)
	if err != nil {
		if errors.Is(err, ErrThreadNotFound) {
			return Thread{}, fmt.Errorf("%w: %q", ErrSubagentNotFound, childID)
		}
		return Thread{}, err
	}
	if t.Role != SubagentRoleSubagent || t.ParentThreadID == "" {
		return Thread{}, fmt.Errorf("%w: %q", ErrSubagentNotFound, childID)
	}
	if parentID != "" && t.ParentThreadID != parentID {
		return Thread{}, fmt.Errorf("%w: thread %q belongs to parent %q", ErrSubagentNotAllowed, childID, t.ParentThreadID)
	}
	return t, nil
}

// SpawnSubagent creates a child thread (readonly shared workspace or isolated git worktree),
// starts its first turn, and notifies the parent with subagent.spawned.
func (m *SessionManager) SpawnSubagent(ctx context.Context, req SpawnSubagentRequest) (SpawnSubagentResult, error) {
	end := diag.StartSpan(ctx, "orchestrator", "subagent.spawn")
	parentID := strings.TrimSpace(req.ParentThreadID)
	if parentID == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return SpawnSubagentResult{}, fmt.Errorf("%w: parent_thread_id is required", ErrInvalidParams)
	}
	prompt := strings.TrimSpace(req.Prompt)
	if prompt == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return SpawnSubagentResult{}, fmt.Errorf("%w: prompt is required", ErrInvalidParams)
	}
	parent, err := m.GetThread(ctx, parentID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return SpawnSubagentResult{}, err
	}
	if parent.IsArchived {
		end(slog.String("err_code", "ERR_CONFLICT"))
		return SpawnSubagentResult{}, fmt.Errorf("%w: parent thread %q is archived", ErrConflict, parent.ID)
	}
	mode := strings.ToLower(strings.TrimSpace(req.IsolationMode))
	if mode == "" {
		mode = IsolationReadOnly
	}
	if mode != IsolationReadOnly && mode != IsolationWorktree {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return SpawnSubagentResult{}, fmt.Errorf("%w: isolation_mode must be readonly or worktree", ErrInvalidParams)
	}
	driverID := strings.TrimSpace(req.DriverID)
	if driverID == "" {
		driverID = parent.DriverID
	}
	title := strings.TrimSpace(req.Title)
	if title == "" {
		title = "Subagent: " + truncateUTF8(normalizeWhitespace(prompt), 60)
	}
	child, err := m.CreateThread(ctx, CreateThreadRequest{
		ProjectID:       parent.ProjectID,
		Title:           title,
		DriverID:        driverID,
		WorkspacePath:   parent.WorkspacePath,
		WorktreeEnabled: mode == IsolationWorktree,
		Model:           parent.Model,
		ReasoningEffort: parent.ReasoningEffort,
		PermissionMode:  parent.PermissionMode,
	})
	if err != nil {
		end(slog.String("err_code", "ERR_CREATE_THREAD"))
		return SpawnSubagentResult{}, err
	}
	now := time.Now().UnixMilli()
	_ = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		_, uerr := conn.ExecContext(ctx, `
			UPDATE threads SET parent_thread_id = ?, role = ?, isolation_mode = ?, updated_at_ms = ? WHERE id = ?;`,
			parent.ID, SubagentRoleSubagent, mode, now, child.ID)
		return uerr
	})
	child, err = m.GetThread(ctx, child.ID)
	if err != nil {
		return SpawnSubagentResult{}, err
	}
	effectivePrompt := prompt
	switch mode {
	case IsolationReadOnly:
		effectivePrompt = "You are a read-only subagent. Do not modify, create, delete, or stage any files; investigate and report findings concisely to the parent.\n\nTask:\n" + prompt
	case IsolationWorktree:
		effectivePrompt = "You are a subagent running in an isolated git worktree. Your file changes stay isolated from the parent worktree; commit or summarize them for collection.\n\nTask:\n" + prompt
	}
	turnRes, err := m.StartTurn(ctx, StartTurnRequest{
		ThreadID: child.ID,
		Prompt:   effectivePrompt,
		DriverID: driverID,
	})
	if err != nil {
		end(slog.String("err_code", "ERR_START_TURN"))
		return SpawnSubagentResult{}, err
	}
	child, _ = m.GetThread(ctx, child.ID)
	info := m.subagentInfo(ctx, child, true)
	result := SpawnSubagentResult{Subagent: info, ThreadID: child.ID, TurnID: turnRes.TurnID, TraceID: turnRes.TraceID}
	payload := map[string]any{
		"parent_thread_id": parent.ID,
		"subagent":         info,
		"thread_id":        child.ID,
		"turn_id":          turnRes.TurnID,
		"trace_id":         turnRes.TraceID,
		"prompt":           prompt,
	}
	seq, _ := m.appendEvent(ctx, parent.ID, storage.EventRecord{
		TurnID:  turnRes.TurnID,
		Kind:    EventSubagentSpawned,
		Payload: mustJSON(payload),
	})
	m.emit(OutboundEvent{Event: EventSubagentSpawned, ThreadID: parent.ID, TraceID: turnRes.TraceID, Seq: seq, Data: payload})
	m.emit(OutboundEvent{Event: EventThreadUpdated, ThreadID: child.ID, Data: child})
	end(slog.String("thread_id", child.ID), slog.String("isolation_mode", mode), slog.String("turn_id", turnRes.TurnID))
	return result, nil
}

// ListSubagents returns child threads for a parent thread in creation order.
func (m *SessionManager) ListSubagents(ctx context.Context, req ListSubagentsRequest) (ListSubagentsResult, error) {
	parentID := strings.TrimSpace(req.ParentThreadID)
	if parentID == "" {
		return ListSubagentsResult{}, fmt.Errorf("%w: parent_thread_id is required", ErrInvalidParams)
	}
	rows, err := m.store.Reader().QueryContext(ctx, `SELECT `+threadSelectColumns+`
		FROM threads t WHERE t.parent_thread_id = ? ORDER BY t.created_at_ms ASC, t.id ASC;`, parentID)
	if err != nil {
		return ListSubagentsResult{}, err
	}
	defer rows.Close()
	out := ListSubagentsResult{ParentThreadID: parentID, Subagents: []SubagentInfo{}}
	for rows.Next() {
		t, serr := scanThread(rows)
		if serr != nil {
			return ListSubagentsResult{}, serr
		}
		out.Subagents = append(out.Subagents, m.subagentInfo(ctx, t, true))
	}
	return out, rows.Err()
}

// CancelSubagent cancels the active turn of a subagent thread.
func (m *SessionManager) CancelSubagent(ctx context.Context, req SubagentRequest) (CancelSubagentResult, error) {
	end := diag.StartSpan(ctx, "orchestrator", "subagent.cancel")
	child, err := m.subagentThread(ctx, req)
	if err != nil {
		end(slog.String("err_code", "ERR_SUBAGENT_NOT_FOUND"))
		return CancelSubagentResult{}, err
	}
	result := CancelSubagentResult{}
	if activeTurnID, _, active := m.ActiveTurn(child.ID); active {
		if _, cerr := m.CancelTurn(ctx, child.ID, activeTurnID); cerr != nil && !errors.Is(cerr, ErrTurnNotFound) {
			end(slog.String("err_code", "ERR_CANCEL"))
			return CancelSubagentResult{}, cerr
		}
		result.Cancelled = true
		result.TurnID = activeTurnID
	} else if tid, st := m.latestTurnState(ctx, child.ID); st == "running" || st == "approval_pending" {
		// Best effort if the in-memory slot is gone but DB still shows a running turn.
		result.TurnID = tid
	}
	updated, _ := m.GetThread(ctx, child.ID)
	result.Subagent = m.subagentInfo(ctx, updated, true)
	m.emit(OutboundEvent{Event: EventThreadUpdated, ThreadID: child.ID, Data: updated})
	end(slog.String("thread_id", child.ID), slog.Bool("cancelled", result.Cancelled))
	return result, nil
}

// CollectSubagent returns the latest assistant output plus status for a subagent.
func (m *SessionManager) CollectSubagent(ctx context.Context, req SubagentRequest) (CollectSubagentResult, error) {
	end := diag.StartSpan(ctx, "orchestrator", "subagent.collect")
	child, err := m.subagentThread(ctx, req)
	if err != nil {
		end(slog.String("err_code", "ERR_SUBAGENT_NOT_FOUND"))
		return CollectSubagentResult{}, err
	}
	info := m.subagentInfo(ctx, child, true)
	turnID, _ := m.latestTurnState(ctx, child.ID)
	result := CollectSubagentResult{Subagent: info, ThreadID: child.ID, Output: info.LastAssistantText, TurnID: turnID}
	end(slog.String("thread_id", child.ID), slog.Int("output_bytes", len(result.Output)))
	return result, nil
}

// MCPToolDefinitions advertises the handoff/subagent/checkpoint tools exposed over mcp.call.
func MCPToolDefinitions() []map[string]any {
	return []map[string]any{
		{"name": "oneagent.subagent_spawn", "description": "Spawn a parallel subagent (readonly shared workspace or isolated git worktree) and start its turn.", "scope": "write", "inputSchema": map[string]any{"type": "object", "properties": map[string]any{"prompt": map[string]any{"type": "string"}, "isolation_mode": map[string]any{"type": "string", "enum": []string{"readonly", "worktree"}}, "driver_id": map[string]any{"type": "string"}, "title": map[string]any{"type": "string"}}, "required": []string{"prompt"}}},
		{"name": "oneagent.subagent_list", "description": "List child subagents of the lease thread with status and latest output.", "scope": "read", "inputSchema": map[string]any{"type": "object", "properties": map[string]any{}}},
		{"name": "oneagent.subagent_collect", "description": "Collect the latest assistant output and status from a subagent.", "scope": "read", "inputSchema": map[string]any{"type": "object", "properties": map[string]any{"subagent_thread_id": map[string]any{"type": "string"}}, "required": []string{"subagent_thread_id"}}},
		{"name": "oneagent.subagent_cancel", "description": "Cancel the active turn of a subagent.", "scope": "write", "inputSchema": map[string]any{"type": "object", "properties": map[string]any{"subagent_thread_id": map[string]any{"type": "string"}}, "required": []string{"subagent_thread_id"}}},
		{"name": "oneagent.handoff", "description": "Build a bounded cross-driver handoff capsule and switch the lease thread to another driver.", "scope": "write", "inputSchema": map[string]any{"type": "object", "properties": map[string]any{"to_driver_id": map[string]any{"type": "string"}, "breakpoint": map[string]any{"type": "string"}}, "required": []string{"to_driver_id"}}},
		{"name": "oneagent.checkpoint_list", "description": "List turn-level git checkpoints for the lease thread.", "scope": "read", "inputSchema": map[string]any{"type": "object", "properties": map[string]any{}}},
		{"name": "oneagent.checkpoint_diff", "description": "Show the unified diff between a turn checkpoint and the current worktree.", "scope": "read", "inputSchema": map[string]any{"type": "object", "properties": map[string]any{"checkpoint_id": map[string]any{"type": "string"}, "turn_id": map[string]any{"type": "string"}}}},
		{"name": "oneagent.checkpoint_restore", "description": "Restore the worktree to a turn checkpoint after creating a safety snapshot.", "scope": "write", "inputSchema": map[string]any{"type": "object", "properties": map[string]any{"checkpoint_id": map[string]any{"type": "string"}, "turn_id": map[string]any{"type": "string"}}}},
	}
}
