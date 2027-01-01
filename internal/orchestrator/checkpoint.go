package orchestrator

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"strings"
	"time"

	"oneagent/internal/diag"
	"oneagent/internal/id"
)

// TurnCheckpoint is a metadata row for an isolated git snapshot captured before a turn.
type TurnCheckpoint struct {
	ID           string `json:"id"`
	ThreadID     string `json:"thread_id"`
	TurnID       string `json:"turn_id"`
	Ref          string `json:"ref"`
	CommitSHA    string `json:"commit_sha"`
	TreeSHA      string `json:"tree_sha,omitempty"`
	ParentSHA    string `json:"parent_sha,omitempty"`
	Label        string `json:"label"`
	DiffStat     string `json:"diff_stat,omitempty"`
	CreatedAtMs  int64  `json:"created_at_ms"`
	RestoredAtMs int64  `json:"restored_at_ms,omitempty"`
}

// CheckpointRef returns the isolated snapshot ref for one turn.
func CheckpointRef(threadID, turnID string) string {
	return fmt.Sprintf("refs/oneagent/checkpoints/%s/%s", threadID, turnID)
}

func runGitWithEnv(ctx context.Context, dir string, extraEnv []string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "git", append([]string{"-C", dir}, args...)...)
	cmd.Env = append(append(os.Environ(), "LC_ALL=C", "LANG=C"), extraEnv...)
	out, err := cmd.CombinedOutput()
	return string(out), err
}

func snapshotGitWorktree(ctx context.Context, workDir, message string) (commit, tree, parent, diffStat string, err error) {
	if !IsGitRepo(ctx, workDir) {
		return "", "", "", "", ErrCheckpointUnavailable
	}
	idxFile, terr := os.CreateTemp("", "oneagent-checkpoint-index-*")
	if terr != nil {
		return "", "", "", "", terr
	}
	idxPath := idxFile.Name()
	_ = idxFile.Close()
	_ = os.Remove(idxPath)
	defer os.Remove(idxPath)

	baseEnv := []string{
		"GIT_INDEX_FILE=" + idxPath,
		"GIT_AUTHOR_NAME=OneAgent Checkpoint",
		"GIT_AUTHOR_EMAIL=checkpoint@oneagent.local",
		"GIT_COMMITTER_NAME=OneAgent Checkpoint",
		"GIT_COMMITTER_EMAIL=checkpoint@oneagent.local",
	}
	if out, herr := runGit(ctx, "-C", workDir, "rev-parse", "--verify", "HEAD"); herr == nil {
		parent = strings.TrimSpace(out)
		if _, rerr := runGitWithEnv(ctx, workDir, baseEnv, "read-tree", "HEAD"); rerr != nil {
			return "", "", "", "", fmt.Errorf("read-tree: %w", rerr)
		}
	}
	if out, aerr := runGitWithEnv(ctx, workDir, baseEnv, "add", "-A"); aerr != nil {
		return "", "", "", "", fmt.Errorf("git add: %v: %s", aerr, strings.TrimSpace(out))
	}
	tree, err = runGitWithEnv(ctx, workDir, baseEnv, "write-tree")
	tree = strings.TrimSpace(tree)
	if err != nil {
		return "", "", "", "", fmt.Errorf("write-tree: %w", err)
	}
	commitArgs := []string{"commit-tree", tree}
	if parent != "" {
		commitArgs = append(commitArgs, "-p", parent)
	}
	commitArgs = append(commitArgs, "-m", message)
	commit, err = runGitWithEnv(ctx, workDir, baseEnv, commitArgs...)
	commit = strings.TrimSpace(commit)
	if err != nil {
		return "", "", "", "", fmt.Errorf("commit-tree: %w", err)
	}
	if parent != "" {
		if out, derr := runGit(ctx, "-C", workDir, "diff", "--stat", parent, commit); derr == nil {
			diffStat = strings.TrimSpace(out)
		}
	}
	return commit, tree, parent, diffStat, nil
}

// CreateTurnCheckpoint snapshots the thread worktree before write operations and records metadata.
func (m *SessionManager) CreateTurnCheckpoint(ctx context.Context, threadID, turnID, label string) (TurnCheckpoint, error) {
	end := diag.StartSpan(ctx, "orchestrator", "checkpoint.create")
	thread, err := m.GetThread(ctx, threadID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return TurnCheckpoint{}, err
	}
	turnID = strings.TrimSpace(turnID)
	if turnID == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return TurnCheckpoint{}, fmt.Errorf("%w: turn_id is required", ErrInvalidParams)
	}
	workDir := thread.WorktreePath
	if workDir == "" {
		workDir = thread.WorkspacePath
	}
	ref := CheckpointRef(threadID, turnID)
	commit, tree, parent, diffStat, err := snapshotGitWorktree(ctx, workDir, "oneagent checkpoint "+turnID)
	if err != nil {
		if errors.Is(err, ErrCheckpointUnavailable) {
			end(slog.String("err_code", "ERR_CHECKPOINT_UNAVAILABLE"))
			return TurnCheckpoint{}, err
		}
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return TurnCheckpoint{}, fmt.Errorf("%w: checkpoint snapshot failed: %v", ErrWorktreeGit, err)
	}
	if _, err := runGit(ctx, "-C", workDir, "update-ref", ref, commit); err != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return TurnCheckpoint{}, fmt.Errorf("%w: update checkpoint ref: %v", ErrWorktreeGit, err)
	}
	if strings.TrimSpace(label) == "" {
		label = "Before turn"
	}
	now := time.Now().UnixMilli()
	cp := TurnCheckpoint{
		ID:          id.New(id.PrefixCheckpoint),
		ThreadID:    threadID,
		TurnID:      turnID,
		Ref:         ref,
		CommitSHA:   commit,
		TreeSHA:     tree,
		ParentSHA:   parent,
		Label:       label,
		DiffStat:    diffStat,
		CreatedAtMs: now,
	}
	err = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		var existingID string
		qerr := conn.QueryRowContext(ctx, `SELECT id FROM turn_checkpoints WHERE thread_id = ? AND turn_id = ?;`, threadID, turnID).Scan(&existingID)
		if qerr == nil {
			cp.ID = existingID
			_, uerr := conn.ExecContext(ctx, `
				UPDATE turn_checkpoints
				SET ref = ?, commit_sha = ?, tree_sha = ?, parent_sha = ?, label = ?, diff_stat = ?, created_at_ms = ?, restored_at_ms = NULL
				WHERE id = ?;`,
				cp.Ref, cp.CommitSHA, cp.TreeSHA, cp.ParentSHA, cp.Label, cp.DiffStat, cp.CreatedAtMs, cp.ID)
			return uerr
		}
		if !errors.Is(qerr, sql.ErrNoRows) {
			return qerr
		}
		_, ierr := conn.ExecContext(ctx, `
			INSERT INTO turn_checkpoints (id, thread_id, turn_id, ref, commit_sha, tree_sha, parent_sha, label, diff_stat, created_at_ms)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);`,
			cp.ID, cp.ThreadID, cp.TurnID, cp.Ref, cp.CommitSHA, cp.TreeSHA, cp.ParentSHA, cp.Label, cp.DiffStat, cp.CreatedAtMs)
		return ierr
	})
	if err != nil {
		end(slog.String("err_code", "ERR_INTERNAL"))
		return TurnCheckpoint{}, err
	}
	end(slog.String("checkpoint_id", cp.ID), slog.Int("diff_stat_bytes", len(cp.DiffStat)))
	m.emit(OutboundEvent{Event: EventCheckpointUpdate, ThreadID: threadID, Data: cp})
	return cp, nil
}

func scanTurnCheckpoint(sc interface{ Scan(...any) error }) (TurnCheckpoint, error) {
	var cp TurnCheckpoint
	var tree, parent, diffStat sql.NullString
	var restored sql.NullInt64
	err := sc.Scan(&cp.ID, &cp.ThreadID, &cp.TurnID, &cp.Ref, &cp.CommitSHA, &tree, &parent, &cp.Label, &diffStat, &cp.CreatedAtMs, &restored)
	if err != nil {
		return TurnCheckpoint{}, err
	}
	cp.TreeSHA = tree.String
	cp.ParentSHA = parent.String
	cp.DiffStat = diffStat.String
	cp.RestoredAtMs = restored.Int64
	return cp, nil
}

// ListTurnCheckpoints returns all checkpoints for a thread in chronological order.
func (m *SessionManager) ListTurnCheckpoints(ctx context.Context, threadID string) ([]TurnCheckpoint, error) {
	if _, err := m.GetThread(ctx, threadID); err != nil {
		return nil, err
	}
	rows, err := m.store.Reader().QueryContext(ctx, `
		SELECT id, thread_id, turn_id, ref, commit_sha, tree_sha, parent_sha, label, diff_stat, created_at_ms, restored_at_ms
		FROM turn_checkpoints WHERE thread_id = ? ORDER BY created_at_ms ASC, id ASC;`, threadID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []TurnCheckpoint{}
	for rows.Next() {
		cp, serr := scanTurnCheckpoint(rows)
		if serr != nil {
			return nil, serr
		}
		out = append(out, cp)
	}
	return out, rows.Err()
}

func (m *SessionManager) findTurnCheckpoint(ctx context.Context, threadID, checkpointID, turnID string) (TurnCheckpoint, error) {
	var row *sql.Row
	switch {
	case strings.TrimSpace(checkpointID) != "":
		row = m.store.Reader().QueryRowContext(ctx, `
			SELECT id, thread_id, turn_id, ref, commit_sha, tree_sha, parent_sha, label, diff_stat, created_at_ms, restored_at_ms
			FROM turn_checkpoints WHERE thread_id = ? AND id = ?;`, threadID, checkpointID)
	case strings.TrimSpace(turnID) != "":
		row = m.store.Reader().QueryRowContext(ctx, `
			SELECT id, thread_id, turn_id, ref, commit_sha, tree_sha, parent_sha, label, diff_stat, created_at_ms, restored_at_ms
			FROM turn_checkpoints WHERE thread_id = ? AND turn_id = ?;`, threadID, turnID)
	default:
		return TurnCheckpoint{}, fmt.Errorf("%w: checkpoint_id or turn_id is required", ErrInvalidParams)
	}
	cp, err := scanTurnCheckpoint(row)
	if errors.Is(err, sql.ErrNoRows) {
		return TurnCheckpoint{}, ErrCheckpointNotFound
	}
	return cp, err
}

// TurnCheckpointDiff returns the unified diff between a checkpoint snapshot and the current worktree.
func (m *SessionManager) TurnCheckpointDiff(ctx context.Context, threadID, checkpointID, turnID string) (string, error) {
	end := diag.StartSpan(ctx, "orchestrator", "checkpoint.diff")
	thread, err := m.GetThread(ctx, threadID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return "", err
	}
	cp, err := m.findTurnCheckpoint(ctx, threadID, checkpointID, turnID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return "", err
	}
	workDir := thread.WorktreePath
	if workDir == "" {
		workDir = thread.WorkspacePath
	}
	out, derr := runGit(ctx, "-C", workDir, "diff", cp.CommitSHA)
	if derr != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return "", fmt.Errorf("%w: checkpoint diff failed: %v", ErrWorktreeGit, derr)
	}
	end(slog.String("checkpoint_id", cp.ID))
	return out, nil
}

// RestoreTurnCheckpoint restores the thread worktree to a checkpoint snapshot after saving a safety snapshot.
func (m *SessionManager) RestoreTurnCheckpoint(ctx context.Context, threadID, checkpointID, turnID string) (TurnCheckpoint, error) {
	end := diag.StartSpan(ctx, "orchestrator", "checkpoint.restore")
	thread, err := m.GetThread(ctx, threadID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return TurnCheckpoint{}, err
	}
	if _, _, active := m.ActiveTurn(threadID); active {
		end(slog.String("err_code", "ERR_TURN_RUNNING"))
		return TurnCheckpoint{}, fmt.Errorf("%w: cannot restore while a turn is running", ErrTurnRunning)
	}
	cp, err := m.findTurnCheckpoint(ctx, threadID, checkpointID, turnID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return TurnCheckpoint{}, err
	}
	workDir := thread.WorktreePath
	if workDir == "" {
		workDir = thread.WorkspacePath
	}
	if !IsGitRepo(ctx, workDir) {
		end(slog.String("err_code", "ERR_CHECKPOINT_UNAVAILABLE"))
		return TurnCheckpoint{}, ErrCheckpointUnavailable
	}
	if _, err := runGit(ctx, "-C", workDir, "cat-file", "-e", cp.CommitSHA+"^{commit}"); err != nil {
		end(slog.String("err_code", "ERR_CHECKPOINT_UNAVAILABLE"))
		return TurnCheckpoint{}, fmt.Errorf("%w: snapshot commit missing", ErrCheckpointUnavailable)
	}
	// Save a safety snapshot before overwriting the worktree so a restore remains reversible.
	nowMs := time.Now().UnixMilli()
	safetyRef := fmt.Sprintf("refs/oneagent/checkpoints/%s/pre_restore_%d", threadID, nowMs)
	safetyCommit, _, _, _, serr := snapshotGitWorktree(ctx, workDir, fmt.Sprintf("oneagent pre-restore %s", cp.TurnID))
	if serr != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return TurnCheckpoint{}, fmt.Errorf("%w: safety snapshot failed: %v", ErrWorktreeGit, serr)
	}
	if _, uerr := runGit(ctx, "-C", workDir, "update-ref", safetyRef, safetyCommit); uerr != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return TurnCheckpoint{}, fmt.Errorf("%w: safety ref failed: %v", ErrWorktreeGit, uerr)
	}
	if out, rerr := runGit(ctx, "-C", workDir, "restore", "--source", cp.CommitSHA, "--staged", "--worktree", "--", "."); rerr != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return TurnCheckpoint{}, fmt.Errorf("%w: restore failed: %v: %s", ErrWorktreeGit, rerr, strings.TrimSpace(out))
	}
	if _, cerr := runGit(ctx, "-C", workDir, "clean", "-fd"); cerr != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return TurnCheckpoint{}, fmt.Errorf("%w: clean failed: %v", ErrWorktreeGit, cerr)
	}
	restoredAt := time.Now().UnixMilli()
	err = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		_, uerr := conn.ExecContext(ctx, `UPDATE turn_checkpoints SET restored_at_ms = ? WHERE id = ?;`, restoredAt, cp.ID)
		if uerr != nil {
			return uerr
		}
		_, uerr = conn.ExecContext(ctx, `UPDATE threads SET updated_at_ms = ? WHERE id = ?;`, restoredAt, threadID)
		return uerr
	})
	if err != nil {
		end(slog.String("err_code", "ERR_INTERNAL"))
		return TurnCheckpoint{}, err
	}
	cp.RestoredAtMs = restoredAt
	if updated, gerr := m.GetThread(ctx, threadID); gerr == nil {
		m.emit(OutboundEvent{Event: EventThreadUpdated, ThreadID: threadID, Data: updated})
	}
	m.emit(OutboundEvent{Event: EventCheckpointUpdate, ThreadID: threadID, Data: map[string]any{"action": "restored", "checkpoint": cp, "safety_ref": safetyRef}})
	end(slog.String("checkpoint_id", cp.ID))
	return cp, nil
}
