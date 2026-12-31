package orchestrator

import (
	"bytes"
	"context"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"oneagent/internal/diag"
)

// WorktreeInfo describes one active git worktree.
type WorktreeInfo struct {
	Path   string `json:"path"`
	HEAD   string `json:"head"`
	Branch string `json:"branch"`
}

// WorktreeManager serializes git worktree mutations per canonical repository root
// so concurrent threads targeting the same repo never race on .git/worktrees locks.
type WorktreeManager struct {
	repoLocks sync.Map // map[string]*sync.Mutex
}

func NewWorktreeManager() *WorktreeManager {
	return &WorktreeManager{}
}

func (m *WorktreeManager) lockFor(repoPath string) (*sync.Mutex, string, error) {
	abs, err := filepath.Abs(repoPath)
	if err != nil {
		return nil, "", fmt.Errorf("abs repo path: %w", err)
	}
	canon, err := filepath.EvalSymlinks(abs)
	if err != nil {
		canon = abs
	}
	v, _ := m.repoLocks.LoadOrStore(canon, &sync.Mutex{})
	return v.(*sync.Mutex), canon, nil
}

// CreateWorktree creates an isolated git worktree under worktreeDir on a new branchName from baseRef.
func (m *WorktreeManager) CreateWorktree(ctx context.Context, repoPath, worktreeDir, branchName, baseRef string) (*WorktreeInfo, error) {
	end := diag.StartSpan(ctx, "orchestrator", "worktree.create")
	var lockStart time.Time
	debugOn := diag.Enabled()
	if debugOn {
		lockStart = time.Now()
	}
	mu, canonRepo, err := m.lockFor(repoPath)
	if err != nil {
		end(slog.String("err_code", "ERR_WORKTREE_PATH"))
		return nil, err
	}
	mu.Lock()
	var lockWait time.Duration
	if debugOn {
		lockWait = time.Since(lockStart)
	}
	defer mu.Unlock()

	if err := os.MkdirAll(filepath.Dir(worktreeDir), 0o755); err != nil {
		end(slog.Float64("lock_wait_ms", diag.RoundMS(lockWait)), slog.String("err_code", "ERR_WORKTREE_MKDIR"))
		return nil, fmt.Errorf("mkdir worktree parent: %w", err)
	}
	args := []string{"-C", canonRepo, "worktree", "add"}
	if branchName != "" {
		args = append(args, "-b", branchName, worktreeDir)
		if baseRef != "" {
			args = append(args, baseRef)
		}
	} else {
		args = append(args, "--detach", worktreeDir)
		if baseRef != "" {
			args = append(args, baseRef)
		}
	}
	var gitStart time.Time
	if debugOn {
		gitStart = time.Now()
	}
	out, err := runGit(ctx, args...)
	var gitDur time.Duration
	if debugOn {
		gitDur = time.Since(gitStart)
	}
	if err != nil {
		end(
			slog.Float64("lock_wait_ms", diag.RoundMS(lockWait)),
			slog.Float64("git_ms", diag.RoundMS(gitDur)),
			slog.Int("bytes_in", len(out)),
			slog.String("err_code", "ERR_WORKTREE_GIT"),
		)
		return nil, fmt.Errorf("git worktree add: %w (%s)", err, strings.TrimSpace(out))
	}
	end(
		slog.Float64("lock_wait_ms", diag.RoundMS(lockWait)),
		slog.Float64("git_ms", diag.RoundMS(gitDur)),
		slog.Int("bytes_in", len(out)),
	)
	absWT, _ := filepath.Abs(worktreeDir)
	return &WorktreeInfo{
		Path:   absWT,
		Branch: branchName,
	}, nil
}

// RemoveWorktree removes worktreeDir and prunes stale worktree metadata under the repo lock.
func (m *WorktreeManager) RemoveWorktree(ctx context.Context, repoPath, worktreeDir string, force bool) error {
	end := diag.StartSpan(ctx, "orchestrator", "worktree.remove")
	var lockStart time.Time
	debugOn := diag.Enabled()
	if debugOn {
		lockStart = time.Now()
	}
	mu, canonRepo, err := m.lockFor(repoPath)
	if err != nil {
		end(slog.String("err_code", "ERR_WORKTREE_PATH"))
		return err
	}
	mu.Lock()
	var lockWait time.Duration
	if debugOn {
		lockWait = time.Since(lockStart)
	}
	defer mu.Unlock()

	args := []string{"-C", canonRepo, "worktree", "remove"}
	if force {
		args = append(args, "--force")
	}
	args = append(args, worktreeDir)
	var gitStart time.Time
	if debugOn {
		gitStart = time.Now()
	}
	out, err := runGit(ctx, args...)
	if err != nil {
		var gitDur time.Duration
		if debugOn {
			gitDur = time.Since(gitStart)
		}
		end(
			slog.Float64("lock_wait_ms", diag.RoundMS(lockWait)),
			slog.Float64("git_ms", diag.RoundMS(gitDur)),
			slog.Int("bytes_in", len(out)),
			slog.String("err_code", "ERR_WORKTREE_GIT"),
		)
		return fmt.Errorf("git worktree remove: %w (%s)", err, strings.TrimSpace(out))
	}
	_, _ = runGit(ctx, "-C", canonRepo, "worktree", "prune")
	var gitDur time.Duration
	if debugOn {
		gitDur = time.Since(gitStart)
	}
	end(
		slog.Float64("lock_wait_ms", diag.RoundMS(lockWait)),
		slog.Float64("git_ms", diag.RoundMS(gitDur)),
		slog.Int("bytes_in", len(out)),
	)
	return nil
}

// ListWorktrees returns all active worktrees for repoPath.
func (m *WorktreeManager) ListWorktrees(ctx context.Context, repoPath string) ([]WorktreeInfo, error) {
	end := diag.StartSpan(ctx, "orchestrator", "worktree.list")
	var lockStart time.Time
	debugOn := diag.Enabled()
	if debugOn {
		lockStart = time.Now()
	}
	mu, canonRepo, err := m.lockFor(repoPath)
	if err != nil {
		end(slog.String("err_code", "ERR_WORKTREE_PATH"))
		return nil, err
	}
	mu.Lock()
	var lockWait time.Duration
	if debugOn {
		lockWait = time.Since(lockStart)
	}
	defer mu.Unlock()

	var gitStart time.Time
	if debugOn {
		gitStart = time.Now()
	}
	out, err := runGit(ctx, "-C", canonRepo, "worktree", "list", "--porcelain")
	var gitDur time.Duration
	if debugOn {
		gitDur = time.Since(gitStart)
	}
	if err != nil {
		end(
			slog.Float64("lock_wait_ms", diag.RoundMS(lockWait)),
			slog.Float64("git_ms", diag.RoundMS(gitDur)),
			slog.Int("bytes_in", len(out)),
			slog.String("err_code", "ERR_WORKTREE_GIT"),
		)
		return nil, fmt.Errorf("git worktree list: %w (%s)", err, strings.TrimSpace(out))
	}
	end(
		slog.Float64("lock_wait_ms", diag.RoundMS(lockWait)),
		slog.Float64("git_ms", diag.RoundMS(gitDur)),
		slog.Int("bytes_in", len(out)),
	)
	var list []WorktreeInfo
	var cur *WorktreeInfo
	for _, line := range strings.Split(out, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			if cur != nil {
				list = append(list, *cur)
				cur = nil
			}
			continue
		}
		switch {
		case strings.HasPrefix(line, "worktree "):
			cur = &WorktreeInfo{Path: strings.TrimPrefix(line, "worktree ")}
		case cur != nil && strings.HasPrefix(line, "HEAD "):
			cur.HEAD = strings.TrimPrefix(line, "HEAD ")
		case cur != nil && strings.HasPrefix(line, "branch "):
			cur.Branch = strings.TrimPrefix(line, "branch refs/heads/")
		}
	}
	if cur != nil {
		list = append(list, *cur)
	}
	return list, nil
}

func runGit(ctx context.Context, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "git", args...)
	// Force stable English diagnostics so localized git installs still map error classes correctly.
	cmd.Env = append(os.Environ(), "LC_ALL=C", "LANG=C")
	var buf bytes.Buffer
	cmd.Stdout = &buf
	cmd.Stderr = &buf
	err := cmd.Run()
	return buf.String(), err
}
