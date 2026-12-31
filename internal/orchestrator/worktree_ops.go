package orchestrator

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"time"

	"oneagent/internal/diag"
)

// SessionWorktree describes one git worktree plus its thread association for the Worktrees tab.
type SessionWorktree struct {
	Path         string `json:"path"`
	HEAD         string `json:"head"`
	Branch       string `json:"branch"`
	IsMain       bool   `json:"is_main"`
	Dirty        bool   `json:"dirty"`
	ThreadID     string `json:"thread_id,omitempty"`
	ThreadTitle  string `json:"thread_title,omitempty"`
	ThreadStatus string `json:"thread_status,omitempty"`
}

// WorktreeListResult is returned by worktree.list.
type WorktreeListResult struct {
	WorkspaceID   string            `json:"workspace_id,omitempty"`
	RepoPath      string            `json:"repo_path"`
	CurrentBranch string            `json:"current_branch,omitempty"`
	Worktrees     []SessionWorktree `json:"worktrees"`
}

// MergeWorktreeResult is returned by worktree.merge.
type MergeWorktreeResult struct {
	ThreadID     string `json:"thread_id"`
	Branch       string `json:"branch"`
	TargetBranch string `json:"target_branch"`
	CommitSHA    string `json:"commit_sha"`
	Merged       bool   `json:"merged"`
	Message      string `json:"message,omitempty"`
}

type worktreeThreadRef struct {
	ID             string
	Title          string
	WorktreePath   string
	WorktreeBranch string
	WorkspacePath  string
}

func canonicalPath(p string) string {
	abs, err := filepath.Abs(p)
	if err != nil {
		abs = p
	}
	if canon, err := filepath.EvalSymlinks(abs); err == nil {
		return canon
	}
	return filepath.Clean(abs)
}

// ListWorktrees returns worktrees for a workspace (or explicit repo path) enriched with thread links.
func (m *SessionManager) ListWorktrees(ctx context.Context, workspaceID, repoPath string) (WorktreeListResult, error) {
	end := diag.StartSpan(ctx, "orchestrator", "worktree.list")
	res := WorktreeListResult{WorkspaceID: workspaceID, Worktrees: []SessionWorktree{}}
	if strings.TrimSpace(repoPath) == "" && workspaceID != "" {
		err := m.store.Reader().QueryRowContext(ctx, `SELECT root_path FROM projects WHERE id = ?;`, workspaceID).Scan(&repoPath)
		if errors.Is(err, sql.ErrNoRows) {
			end(slog.String("err_code", "ERR_NOT_FOUND"))
			return res, fmt.Errorf("%w: workspace %q", ErrWorkspaceNotFound, workspaceID)
		}
		if err != nil {
			end(slog.String("err_code", "ERR_INTERNAL"))
			return res, err
		}
	}
	if strings.TrimSpace(repoPath) == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return res, fmt.Errorf("%w: workspace_id or repo_path is required", ErrInvalidParams)
	}
	canonRepo := canonicalPath(repoPath)
	res.RepoPath = canonRepo

	raw, err := m.worktrees.ListWorktrees(ctx, canonRepo)
	if err != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return res, fmt.Errorf("%w: %v", ErrWorktreeGit, err)
	}
	if out, err := runGit(ctx, "-C", canonRepo, "rev-parse", "--abbrev-ref", "HEAD"); err == nil {
		res.CurrentBranch = strings.TrimSpace(out)
	}

	refs, err := m.worktreeThreadRefs(ctx)
	if err != nil {
		end(slog.String("err_code", "ERR_INTERNAL"))
		return res, err
	}
	active := map[string]bool{}
	m.mu.Lock()
	for tid := range m.active {
		active[tid] = true
	}
	m.mu.Unlock()

	for _, wt := range raw {
		wtPath := canonicalPath(wt.Path)
		row := SessionWorktree{
			Path:   wtPath,
			HEAD:   wt.HEAD,
			Branch: wt.Branch,
			IsMain: wtPath == canonRepo,
		}
		if out, err := runGit(ctx, "-C", wtPath, "status", "--porcelain"); err == nil {
			row.Dirty = strings.TrimSpace(out) != ""
		} else {
			// Never report a broken/unreadable worktree as clean.
			row.Dirty = true
		}
		for _, ref := range refs {
			if canonicalPath(ref.WorktreePath) == wtPath {
				row.ThreadID = ref.ID
				row.ThreadTitle = ref.Title
				row.ThreadStatus = "idle"
				if active[ref.ID] {
					row.ThreadStatus = "running"
				}
				break
			}
		}
		res.Worktrees = append(res.Worktrees, row)
	}
	end(slog.Int("worktree_count", len(res.Worktrees)))
	return res, nil
}

func (m *SessionManager) worktreeThreadRefs(ctx context.Context) ([]worktreeThreadRef, error) {
	rows, err := m.store.Reader().QueryContext(ctx, `
		SELECT id, title, COALESCE(worktree_path, ''), COALESCE(worktree_branch, ''), workspace_path
		FROM threads
		WHERE worktree_path IS NOT NULL AND worktree_path != ''
		ORDER BY updated_at_ms DESC;`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []worktreeThreadRef
	for rows.Next() {
		var r worktreeThreadRef
		if err := rows.Scan(&r.ID, &r.Title, &r.WorktreePath, &r.WorktreeBranch, &r.WorkspacePath); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// MergeWorktree merges the thread's worktree branch back into the workspace's currently checked out branch.
// On conflict the merge is aborted and ErrWorktreeConflict is returned, leaving the repo untouched.
func (m *SessionManager) MergeWorktree(ctx context.Context, threadID, targetBranch string) (MergeWorktreeResult, error) {
	end := diag.StartSpan(ctx, "orchestrator", "worktree.merge")
	res := MergeWorktreeResult{ThreadID: threadID}
	thr, err := m.GetThread(ctx, threadID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return res, err
	}
	m.mu.Lock()
	_, turnRunning := m.active[threadID]
	m.mu.Unlock()
	if turnRunning {
		end(slog.String("err_code", "ERR_TURN_RUNNING"))
		return res, fmt.Errorf("%w: thread %q", ErrTurnRunning, threadID)
	}
	if strings.TrimSpace(thr.WorktreePath) == "" || strings.TrimSpace(thr.WorktreeBranch) == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return res, fmt.Errorf("%w: thread %q has no active worktree", ErrInvalidParams, threadID)
	}
	if strings.TrimSpace(thr.WorkspacePath) == "" {
		end(slog.String("err_code", "ERR_WORKTREE_PATH"))
		return res, fmt.Errorf("%w: thread %q has no workspace path", ErrWorktreeGit, threadID)
	}
	res.Branch = thr.WorktreeBranch

	mu, canonRepo, err := m.worktrees.lockFor(thr.WorkspacePath)
	if err != nil {
		end(slog.String("err_code", "ERR_WORKTREE_PATH"))
		return res, fmt.Errorf("%w: %v", ErrWorktreeGit, err)
	}
	mu.Lock()
	defer mu.Unlock()

	curOut, err := runGit(ctx, "-C", canonRepo, "rev-parse", "--abbrev-ref", "HEAD")
	if err != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return res, fmt.Errorf("%w: resolve current branch: %s", ErrWorktreeGit, strings.TrimSpace(curOut))
	}
	current := strings.TrimSpace(curOut)
	if current == "" || current == "HEAD" {
		end(slog.String("err_code", "ERR_WORKTREE_CONFLICT"))
		return res, fmt.Errorf("%w: workspace is in detached HEAD state", ErrWorktreeConflict)
	}
	target := strings.TrimSpace(targetBranch)
	if target == "" {
		target = current
	}
	if target != current {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return res, fmt.Errorf("%w: target_branch %q is not checked out in workspace (current: %q)", ErrInvalidParams, target, current)
	}
	res.TargetBranch = target

	statusOut, err := runGit(ctx, "-C", canonRepo, "status", "--porcelain")
	if err != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return res, fmt.Errorf("%w: git status failed: %s", ErrWorktreeGit, strings.TrimSpace(statusOut))
	}
	if strings.TrimSpace(statusOut) != "" {
		end(slog.String("err_code", "ERR_WORKTREE_CONFLICT"))
		return res, fmt.Errorf("%w: workspace has uncommitted changes", ErrWorktreeConflict)
	}
	if verifyOut, err := runGit(ctx, "-C", canonRepo, "rev-parse", "--verify", "refs/heads/"+thr.WorktreeBranch); err != nil {
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return res, fmt.Errorf("%w: branch %q not found: %s", ErrWorktreeGit, thr.WorktreeBranch, strings.TrimSpace(verifyOut))
	}

	mergeOut, err := runGit(ctx, "-C", canonRepo, "merge", "--no-ff", "--no-edit", "--", thr.WorktreeBranch)
	if err != nil {
		// Always perform conflict inspection/abort with a fresh background context so a
		// cancelled RPC/daemon shutdown never leaves the main checkout mid-merge.
		cleanupCtx, cleanupCancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cleanupCancel()
		conflicted, _ := runGit(cleanupCtx, "-C", canonRepo, "diff", "--name-only", "--diff-filter=U")
		conflictFiles := strings.TrimSpace(conflicted)
		_, mergeHeadErr := runGit(cleanupCtx, "-C", canonRepo, "rev-parse", "-q", "--verify", "MERGE_HEAD")
		abortOut, abortErr := runGit(cleanupCtx, "-C", canonRepo, "merge", "--abort")
		if conflictFiles != "" || mergeHeadErr == nil || strings.Contains(strings.ToLower(mergeOut), "conflict") {
			if conflictFiles == "" {
				conflictFiles = "unknown"
			}
			if abortErr != nil {
				conflictFiles += " (abort failed: " + strings.TrimSpace(abortOut) + ")"
			}
			end(slog.String("err_code", "ERR_WORKTREE_CONFLICT"))
			return res, fmt.Errorf("%w: conflicting files: %s", ErrWorktreeConflict, conflictFiles)
		}
		if ctx.Err() != nil {
			end(slog.String("err_code", "ERR_CANCELLED"))
			return res, fmt.Errorf("%w: merge interrupted: %v", ErrWorktreeConflict, ctx.Err())
		}
		end(slog.String("err_code", "ERR_WORKTREE_GIT"))
		return res, fmt.Errorf("%w: %s", ErrWorktreeGit, strings.TrimSpace(mergeOut))
	}
	sha, _ := runGit(ctx, "-C", canonRepo, "rev-parse", "HEAD")
	res.CommitSHA = strings.TrimSpace(sha)
	res.Merged = true
	res.Message = strings.TrimSpace(mergeOut)
	end(slog.String("target_branch", target))
	return res, nil
}

// RemoveThreadWorktree removes a thread's worktree (force required if dirty) and clears the thread binding.
func (m *SessionManager) RemoveThreadWorktree(ctx context.Context, threadID string, force bool) error {
	end := diag.StartSpan(ctx, "orchestrator", "worktree.remove")
	thr, err := m.GetThread(ctx, threadID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return err
	}
	m.mu.Lock()
	_, turnRunning := m.active[threadID]
	m.mu.Unlock()
	if turnRunning {
		end(slog.String("err_code", "ERR_TURN_RUNNING"))
		return fmt.Errorf("%w: thread %q", ErrTurnRunning, threadID)
	}
	if strings.TrimSpace(thr.WorktreePath) == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return fmt.Errorf("%w: thread %q has no worktree", ErrInvalidParams, threadID)
	}
	if strings.TrimSpace(thr.WorkspacePath) == "" {
		end(slog.String("err_code", "ERR_WORKTREE_PATH"))
		return fmt.Errorf("%w: thread %q has no workspace path", ErrWorktreeGit, threadID)
	}
	// Explicit dirty probe avoids depending on localized git error text and allows a clean
	// idempotent retry when the worktree directory was already deleted.
	if _, statErr := os.Stat(thr.WorktreePath); statErr == nil {
		if !force {
			if statusOut, serr := runGit(ctx, "-C", thr.WorktreePath, "status", "--porcelain"); serr == nil && strings.TrimSpace(statusOut) != "" {
				end(slog.String("err_code", "ERR_WORKTREE_CONFLICT"))
				return fmt.Errorf("%w: worktree has uncommitted changes (use force to remove)", ErrWorktreeConflict)
			}
		}
		if err := m.worktrees.RemoveWorktree(ctx, thr.WorkspacePath, thr.WorktreePath, force); err != nil {
			msg := strings.ToLower(err.Error())
			_, statAfter := os.Stat(thr.WorktreePath)
			if !os.IsNotExist(statAfter) {
				if !force && (strings.Contains(msg, "modified") || strings.Contains(msg, "untracked") || strings.Contains(msg, "contains")) {
					end(slog.String("err_code", "ERR_WORKTREE_CONFLICT"))
					return fmt.Errorf("%w: worktree has uncommitted changes (use force to remove): %v", ErrWorktreeConflict, err)
				}
				end(slog.String("err_code", "ERR_WORKTREE_GIT"))
				return fmt.Errorf("%w: %v", ErrWorktreeGit, err)
			}
			// Directory is already gone; fall through to clear the DB binding.
		}
	} else if !os.IsNotExist(statErr) {
		end(slog.String("err_code", "ERR_WORKTREE_PATH"))
		return fmt.Errorf("%w: stat worktree: %v", ErrWorktreeGit, statErr)
	}
	if err := m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		_, err := conn.ExecContext(ctx, `
			UPDATE threads SET worktree_path = '', worktree_branch = '', base_commit_sha = '', updated_at_ms = ?
			WHERE id = ?;`, time.Now().UnixMilli(), threadID)
		return err
	}); err != nil {
		end(slog.String("err_code", "ERR_INTERNAL"))
		return err
	}
	if updated, err := m.GetThread(ctx, threadID); err == nil {
		m.emit(OutboundEvent{Event: EventThreadUpdated, ThreadID: threadID, Data: updated})
	}
	end()
	return nil
}
