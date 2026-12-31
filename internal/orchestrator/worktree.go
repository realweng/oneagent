package orchestrator

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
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
	mu, canonRepo, err := m.lockFor(repoPath)
	if err != nil {
		return nil, err
	}
	mu.Lock()
	defer mu.Unlock()

	if err := os.MkdirAll(filepath.Dir(worktreeDir), 0o755); err != nil {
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
	if out, err := runGit(ctx, args...); err != nil {
		return nil, fmt.Errorf("git worktree add: %w (%s)", err, strings.TrimSpace(out))
	}
	absWT, _ := filepath.Abs(worktreeDir)
	return &WorktreeInfo{
		Path:   absWT,
		Branch: branchName,
	}, nil
}

// RemoveWorktree removes worktreeDir and prunes stale worktree metadata under the repo lock.
func (m *WorktreeManager) RemoveWorktree(ctx context.Context, repoPath, worktreeDir string, force bool) error {
	mu, canonRepo, err := m.lockFor(repoPath)
	if err != nil {
		return err
	}
	mu.Lock()
	defer mu.Unlock()

	args := []string{"-C", canonRepo, "worktree", "remove"}
	if force {
		args = append(args, "--force")
	}
	args = append(args, worktreeDir)
	if out, err := runGit(ctx, args...); err != nil {
		return fmt.Errorf("git worktree remove: %w (%s)", err, strings.TrimSpace(out))
	}
	_, _ = runGit(ctx, "-C", canonRepo, "worktree", "prune")
	return nil
}

// ListWorktrees returns all active worktrees for repoPath.
func (m *WorktreeManager) ListWorktrees(ctx context.Context, repoPath string) ([]WorktreeInfo, error) {
	mu, canonRepo, err := m.lockFor(repoPath)
	if err != nil {
		return nil, err
	}
	mu.Lock()
	defer mu.Unlock()

	out, err := runGit(ctx, "-C", canonRepo, "worktree", "list", "--porcelain")
	if err != nil {
		return nil, fmt.Errorf("git worktree list: %w (%s)", err, strings.TrimSpace(out))
	}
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
	var buf bytes.Buffer
	cmd.Stdout = &buf
	cmd.Stderr = &buf
	err := cmd.Run()
	return buf.String(), err
}
