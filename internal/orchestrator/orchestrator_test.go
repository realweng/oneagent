package orchestrator_test

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"oneagent/internal/orchestrator"
)

func initTestRepo(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	cmds := [][]string{
		{"init", "-b", "main"},
		{"config", "user.email", "test@oneagent.local"},
		{"config", "user.name", "OneAgent Test"},
		{"config", "core.autocrlf", "false"},
	}
	for _, args := range cmds {
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v failed: %v (%s)", args, err, string(out))
		}
	}
	if err := os.WriteFile(filepath.Join(dir, "README.md"), []byte("# test\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"add", "README.md"}, {"commit", "-m", "init"}} {
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v failed: %v (%s)", args, err, string(out))
		}
	}
	return dir
}

func TestWorktreeManagerConcurrentSameRepo(t *testing.T) {
	repo := initTestRepo(t)
	wtBase := t.TempDir()
	mgr := orchestrator.NewWorktreeManager()
	ctx := context.Background()

	var wg sync.WaitGroup
	errs := make(chan error, 4)
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			wtPath := filepath.Join(wtBase, "wt-"+string(rune('a'+idx)))
			branch := "agent/task-" + string(rune('a'+idx))
			if _, err := mgr.CreateWorktree(ctx, repo, wtPath, branch, "HEAD"); err != nil {
				errs <- err
				return
			}
			if err := mgr.RemoveWorktree(ctx, repo, wtPath, true); err != nil {
				errs <- err
			}
		}(i)
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Fatalf("concurrent worktree op failed: %v", err)
	}

	list, err := mgr.ListWorktrees(ctx, repo)
	if err != nil {
		t.Fatalf("ListWorktrees: %v", err)
	}
	if len(list) != 1 {
		t.Fatalf("expected 1 remaining worktree (main), got %d: %+v", len(list), list)
	}
}

func TestScrubEnvAndLeaseStore(t *testing.T) {
	base := []string{
		"PATH=/usr/bin",
		"ONEAGENT_IPC_BOOT_TOKEN=supersecret",
		"ONEAGENT_MCP_LEASE_TOKEN=parentlease",
		"ONEAGENT_MCP_TOKEN=parentmcp",
		"ONEAGENT_TEST_TTY=1",
		"AWS_SECRET_ACCESS_KEY=awssecret",
		"ONEAGENT_SECRET_FOO=bar",
	}
	scrubbed := orchestrator.ScrubEnv(base, map[string]string{"CUSTOM": "ok"})
	joined := strings.Join(scrubbed, "\n")
	if strings.Contains(joined, "supersecret") || strings.Contains(joined, "parentlease") || strings.Contains(joined, "parentmcp") || strings.Contains(joined, "ONEAGENT_TEST_TTY") || strings.Contains(joined, "awssecret") || strings.Contains(joined, "ONEAGENT_SECRET_FOO") {
		t.Fatalf("sensitive env leaked: %s", joined)
	}
	if !strings.Contains(joined, "ONEAGENT_MANAGED=1") || !strings.Contains(joined, "CUSTOM=ok") {
		t.Fatalf("expected managed/custom env missing: %s", joined)
	}

	store := orchestrator.NewLeaseStore()
	lease, err := store.Issue("thr_1", "write", 100*time.Millisecond)
	if err != nil {
		t.Fatalf("Issue: %v", err)
	}
	if _, err := store.Validate(lease.Token); err != nil {
		t.Fatalf("Validate fresh token: %v", err)
	}
	if !store.Revoke(lease.Token) {
		t.Fatal("Revoke returned false")
	}
	if _, err := store.Validate(lease.Token); err == nil {
		t.Fatal("expected revoked token to fail validation")
	}
}

func TestApprovalEngineFailClosedAndSafePath(t *testing.T) {
	eng := orchestrator.NewApprovalEngine()

	// 1. Fail-Closed on TTL expiry
	expired := eng.Request(context.Background(), orchestrator.ApprovalRecord{
		ThreadID: "thr_1",
		ToolName: "shell_exec",
		Command:  "rm -rf /tmp/x",
	}, 40*time.Millisecond)
	if expired.Decision != orchestrator.DecisionExpired {
		t.Fatalf("decision = %s, want expired", expired.Decision)
	}

	// 2. Explicit approve
	reg := eng.Register(orchestrator.ApprovalRecord{
		ThreadID: "thr_1",
		ToolName: "fs_write",
	}, 5*time.Second)
	if len(eng.ListPending()) != 1 {
		t.Fatalf("expected 1 pending approval")
	}
	res, err := eng.Resolve(reg.ID, true, "tty-user", "looks safe")
	if err != nil || res.Decision != orchestrator.DecisionApproved {
		t.Fatalf("Resolve failed: %+v, err=%v", res, err)
	}

	// 3. ValidateSafePath blocks .. traversal and symlinks
	root := t.TempDir()
	outside := t.TempDir()
	link := filepath.Join(root, "escape")
	if err := os.Symlink(outside, link); err != nil {
		t.Fatalf("Symlink: %v", err)
	}
	if _, err := orchestrator.ValidateSafePath(root, filepath.Join(root, "ok", "file.txt")); err != nil {
		t.Fatalf("valid path rejected: %v", err)
	}
	if _, err := orchestrator.ValidateSafePath(root, "../outside.txt"); err == nil {
		t.Fatal("expected .. traversal to be rejected")
	}
	if _, err := orchestrator.ValidateSafePath(root, filepath.Join(link, "secret.txt")); err == nil {
		t.Fatal("expected symlink traversal to be rejected")
	}
}
