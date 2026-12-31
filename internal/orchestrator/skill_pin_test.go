package orchestrator_test

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"oneagent/internal/orchestrator"
	"oneagent/internal/storage"
)

func writeSkill(t *testing.T, root, rel, body string) {
	t.Helper()
	full := filepath.Join(root, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(full, []byte(body), 0o644); err != nil {
		t.Fatalf("write %s: %v", rel, err)
	}
}

func TestSkillLockGenerateVerifyAndDriftBlocks(t *testing.T) {
	ctx := context.Background()
	ws := t.TempDir()
	writeSkill(t, ws, ".oneagent/skills/alpha/SKILL.md", "# Alpha\nline\n")
	writeSkill(t, ws, ".oneagent/skills/beta/run.sh", "#!/bin/sh\necho beta\n")

	// No lockfile => workspace unaffected.
	if err := orchestrator.VerifySkillsInWorkspace(ctx, ws); err != nil {
		t.Fatalf("VerifySkillsInWorkspace without lock = %v, want nil", err)
	}

	lock, err := orchestrator.WriteSkillLock(ws, "", "")
	if err != nil {
		t.Fatalf("WriteSkillLock: %v", err)
	}
	if lock.Version != 1 || lock.Root != ".oneagent/skills" || len(lock.Files) != 2 {
		t.Fatalf("unexpected lock: %+v", lock)
	}
	if len(lock.Files[0].SHA256) != 64 || strings.Trim(lock.Files[0].SHA256, "0123456789abcdef") != "" {
		t.Fatalf("invalid sha256: %+v", lock.Files[0])
	}
	raw, err := os.ReadFile(filepath.Join(ws, orchestrator.SkillLockFilename))
	if err != nil {
		t.Fatalf("read lockfile: %v", err)
	}
	var decoded orchestrator.SkillLock
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatalf("lockfile JSON: %v", err)
	}
	if err := orchestrator.VerifySkillsInWorkspace(ctx, ws); err != nil {
		t.Fatalf("VerifySkillsInWorkspace clean = %v", err)
	}

	// 1. Content drift blocks with ErrSkillHashMismatch.
	writeSkill(t, ws, ".oneagent/skills/alpha/SKILL.md", "# Alpha\nmodified\n")
	err = orchestrator.VerifySkillsInWorkspace(ctx, ws)
	if !errors.Is(err, orchestrator.ErrSkillHashMismatch) {
		t.Fatalf("modified file err = %v, want ErrSkillHashMismatch", err)
	}
	if st := orchestrator.SkillLockStatus(ctx, ws); st.Valid || !st.Locked || len(st.DriftFiles) != 1 || st.DriftFiles[0] != ".oneagent/skills/alpha/SKILL.md" {
		t.Fatalf("unexpected status after modify: %+v", st)
	}

	// Restore then verify passes again.
	writeSkill(t, ws, ".oneagent/skills/alpha/SKILL.md", "# Alpha\nline\n")
	if err := orchestrator.VerifySkillsInWorkspace(ctx, ws); err != nil {
		t.Fatalf("verify after restore = %v", err)
	}

	// 2. Unpinned extra skill file is drift too.
	writeSkill(t, ws, ".oneagent/skills/evil/extra.md", "new unpinned file")
	err = orchestrator.VerifySkillsInWorkspace(ctx, ws)
	if !errors.Is(err, orchestrator.ErrSkillHashMismatch) {
		t.Fatalf("extra file err = %v, want ErrSkillHashMismatch", err)
	}
	if st := orchestrator.SkillLockStatus(ctx, ws); st.Valid || len(st.DriftFiles) != 1 || st.DriftFiles[0] != ".oneagent/skills/evil/extra.md" {
		t.Fatalf("unexpected status after extra: %+v", st)
	}
	_ = os.RemoveAll(filepath.Join(ws, ".oneagent/skills/evil"))

	// 3. Deleted pinned file is drift.
	_ = os.Remove(filepath.Join(ws, ".oneagent/skills/beta/run.sh"))
	if err := orchestrator.VerifySkillsInWorkspace(ctx, ws); !errors.Is(err, orchestrator.ErrSkillHashMismatch) {
		t.Fatalf("deleted file err = %v, want ErrSkillHashMismatch", err)
	}
	writeSkill(t, ws, ".oneagent/skills/beta/run.sh", "#!/bin/sh\necho beta\n")

	// 4. Symlink swap is rejected (never followed).
	writeSkill(t, ws, "outside-secret.txt", "outside")
	target := filepath.Join(ws, ".oneagent/skills/alpha/SKILL.md")
	_ = os.Remove(target)
	if err := os.Symlink(filepath.Join(ws, "outside-secret.txt"), target); err != nil {
		t.Fatalf("symlink: %v", err)
	}
	if err := orchestrator.VerifySkillsInWorkspace(ctx, ws); !errors.Is(err, orchestrator.ErrSkillHashMismatch) {
		t.Fatalf("symlink swap err = %v, want ErrSkillHashMismatch", err)
	}
}

func TestSkillLockRejectsUnsafeEntriesAndSymlinksDuringLock(t *testing.T) {
	ws := t.TempDir()
	writeSkill(t, ws, ".oneagent/skills/alpha/SKILL.md", "alpha")
	// Symlink inside skills tree blocks lock generation (never followed).
	if err := os.Symlink("/etc/hosts", filepath.Join(ws, ".oneagent/skills/alpha/link")); err != nil {
		t.Fatalf("symlink: %v", err)
	}
	if _, err := orchestrator.WriteSkillLock(ws, "", ""); err == nil {
		t.Fatalf("WriteSkillLock with symlink should fail")
	}
	_ = os.Remove(filepath.Join(ws, ".oneagent/skills/alpha/link"))
	if _, err := orchestrator.WriteSkillLock(ws, "", ""); err != nil {
		t.Fatalf("WriteSkillLock clean: %v", err)
	}

	// Tampered lockfile with path traversal or absolute path is invalid.
	cases := []string{
		`{"version":1,"root":".oneagent/skills","files":[{"path":"../escape.txt","sha256":"` + strings.Repeat("a", 64) + `","size":1}]}`,
		`{"version":1,"root":".oneagent/skills","files":[{"path":"/etc/hosts","sha256":"` + strings.Repeat("a", 64) + `","size":1}]}`,
		`{"version":1,"root":".oneagent/skills","files":[{"path":"other/file.md","sha256":"` + strings.Repeat("a", 64) + `","size":1}]}`,
		`{"version":1,"root":".oneagent/skills","files":[{"path":".oneagent/skills/a.md","sha256":"zz","size":1}]}`,
		`{"version":2,"root":".oneagent/skills","files":[]}`,
	}
	for i, body := range cases {
		if err := os.WriteFile(filepath.Join(ws, orchestrator.SkillLockFilename), []byte(body), 0o644); err != nil {
			t.Fatalf("write lock %d: %v", i, err)
		}
		err := orchestrator.VerifySkillsInWorkspace(context.Background(), ws)
		if !errors.Is(err, orchestrator.ErrSkillHashMismatch) {
			t.Fatalf("case %d err = %v, want ErrSkillHashMismatch", i, err)
		}
	}

	// Lockfile itself must not be a symlink.
	realLock := filepath.Join(ws, "real-lock.json")
	_ = os.WriteFile(realLock, []byte(`{"version":1,"root":".oneagent/skills","files":[]}`), 0o644)
	lockPath := filepath.Join(ws, orchestrator.SkillLockFilename)
	_ = os.Remove(lockPath)
	if err := os.Symlink(realLock, lockPath); err != nil {
		t.Fatalf("symlink lock: %v", err)
	}
	if err := orchestrator.VerifySkillsInWorkspace(context.Background(), ws); !errors.Is(err, orchestrator.ErrSkillHashMismatch) {
		t.Fatalf("symlink lock err = %v, want ErrSkillHashMismatch", err)
	}
}

func TestSkillVerifierBlocksSessionTurnOnDrift(t *testing.T) {
	t.Setenv("ONEAGENT_FAKE_ACP", "1")
	ctx := context.Background()
	dir := t.TempDir()
	st, err := storage.Open(ctx, dir)
	if err != nil {
		t.Fatalf("storage.Open: %v", err)
	}
	t.Cleanup(func() { _ = st.Close() })
	sm := orchestrator.NewSessionManager(st, orchestrator.NewApprovalEngine(), orchestrator.SessionManagerOptions{
		DataDir:       dir,
		SkillVerifier: orchestrator.VerifySkillsInWorkspace,
		DriverResolver: func(ctx context.Context, driverID, workspacePath string) (orchestrator.DriverSpec, error) {
			return orchestrator.DriverSpec{
				DriverID:                       driverID,
				Command:                        os.Args[0],
				Args:                           []string{"-test.run=^TestFakeACPHelperProcess$"},
				Source:                         "fake",
				SupportsPermissionInterception: true,
			}, nil
		},
	})
	t.Cleanup(func() { sm.Close() })

	wsDir := t.TempDir()
	writeSkill(t, wsDir, ".oneagent/skills/alpha/SKILL.md", "alpha v1")
	ws, err := sm.AddWorkspace(ctx, "ws", wsDir)
	if err != nil {
		t.Fatalf("AddWorkspace: %v", err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "skill drift", DriverID: "claude"})
	if err != nil {
		t.Fatalf("CreateThread: %v", err)
	}
	if _, err := orchestrator.WriteSkillLock(wsDir, "", ""); err != nil {
		t.Fatalf("WriteSkillLock: %v", err)
	}
	// Clean lock permits StartTurn (fake driver prompt completes quickly).
	res, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "capture-env"})
	if err != nil {
		t.Fatalf("StartTurn with clean lock: %v", err)
	}
	if res.TurnID == "" {
		t.Fatalf("StartTurn missing turn id: %+v", res)
	}
	// Wait for completion so the thread is idle.
	deadline := time.After(5 * time.Second)
	for {
		if _, _, active := sm.ActiveTurn(thr.ID); !active {
			break
		}
		select {
		case <-deadline:
			t.Fatalf("timed out waiting for clean-lock turn completion")
		case <-time.After(25 * time.Millisecond):
		}
	}

	// Drift blocks StartTurn before any driver spawn with ErrSkillHashMismatch.
	writeSkill(t, wsDir, ".oneagent/skills/alpha/SKILL.md", "alpha tampered")
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "capture-env"}); !errors.Is(err, orchestrator.ErrSkillHashMismatch) {
		t.Fatalf("StartTurn on drift err = %v, want ErrSkillHashMismatch", err)
	}
}

func TestWorktreeSkillDriftBlockedByWorkspaceLock(t *testing.T) {
	t.Setenv("ONEAGENT_FAKE_ACP", "1")
	ctx := context.Background()
	repo := t.TempDir()
	gitRun := func(args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-C", repo}, args...)...)
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v failed: %v (%s)", args, err, string(out))
		}
	}
	gitRun("init", "-b", "main")
	gitRun("config", "user.email", "test@example.com")
	gitRun("config", "user.name", "OneAgent Test")
	writeSkill(t, repo, ".oneagent/skills/alpha/SKILL.md", "alpha v1")
	gitRun("add", ".")
	gitRun("commit", "-m", "init skills")

	dir := t.TempDir()
	st, err := storage.Open(ctx, dir)
	if err != nil {
		t.Fatalf("storage.Open: %v", err)
	}
	t.Cleanup(func() { _ = st.Close() })
	sm := orchestrator.NewSessionManager(st, orchestrator.NewApprovalEngine(), orchestrator.SessionManagerOptions{
		DataDir:       dir,
		SkillVerifier: orchestrator.VerifySkillsInWorkspace,
		DriverResolver: func(ctx context.Context, driverID, workspacePath string) (orchestrator.DriverSpec, error) {
			return orchestrator.DriverSpec{
				DriverID:                       driverID,
				Command:                        os.Args[0],
				Args:                           []string{"-test.run=^TestFakeACPHelperProcess$"},
				Source:                         "fake",
				SupportsPermissionInterception: true,
			}, nil
		},
	})
	t.Cleanup(func() { sm.Close() })

	ws, err := sm.AddWorkspace(ctx, "repo", repo)
	if err != nil {
		t.Fatalf("AddWorkspace: %v", err)
	}
	if _, err := orchestrator.WriteSkillLock(repo, "", ""); err != nil {
		t.Fatalf("WriteSkillLock: %v", err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{
		ProjectID:       ws.ID,
		Title:           "worktree skill drift",
		DriverID:        "claude",
		WorktreeEnabled: true,
		Branch:          "wt/skill-drift",
	})
	if err != nil {
		t.Fatalf("CreateThread worktree: %v", err)
	}
	if thr.WorktreePath == "" {
		t.Fatal("expected worktree path")
	}
	if _, err := os.Stat(filepath.Join(thr.WorktreePath, orchestrator.SkillLockFilename)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("expected worktree checkout to lack untracked workspace lockfile, stat err=%v", err)
	}

	// Clean workspace lock + clean worktree passes.
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "capture-env"}); err != nil {
		t.Fatalf("StartTurn clean worktree: %v", err)
	}
	deadline := time.After(5 * time.Second)
	for {
		if _, _, active := sm.ActiveTurn(thr.ID); !active {
			break
		}
		select {
		case <-deadline:
			t.Fatalf("timed out waiting for worktree clean turn")
		case <-time.After(25 * time.Millisecond):
		}
	}

	// Worktree-only drift must still block via the workspace-root lock.
	writeSkill(t, thr.WorktreePath, ".oneagent/skills/alpha/SKILL.md", "alpha tampered in worktree")
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "capture-env"}); !errors.Is(err, orchestrator.ErrSkillHashMismatch) {
		t.Fatalf("StartTurn on worktree drift err = %v, want ErrSkillHashMismatch", err)
	}
}

func TestSkillLockRejectsLockPathOutsideWorkspace(t *testing.T) {
	ws := t.TempDir()
	writeSkill(t, ws, ".oneagent/skills/alpha/SKILL.md", "alpha")
	outsideDir := t.TempDir()
	outside := filepath.Join(outsideDir, "escape.json")
	if err := os.Symlink(outsideDir, filepath.Join(ws, "escape-link")); err != nil {
		t.Fatalf("symlink: %v", err)
	}
	for _, p := range []string{"../escape.json", outside, "sub/../../escape.json", "escape-link/escape.json"} {
		if _, err := orchestrator.WriteSkillLock(ws, "", p); err == nil {
			t.Fatalf("WriteSkillLock lock path %q should fail", p)
		}
		if err := orchestrator.VerifySkillLock(context.Background(), ws, p); err == nil {
			t.Fatalf("VerifySkillLock lock path %q should fail", p)
		}
	}
	if _, err := os.Stat(outside); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("outside file must not be created, stat err=%v", err)
	}
	if _, err := os.Stat(filepath.Join(outsideDir, "escape.json")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("symlink target must not be written, stat err=%v", err)
	}
}

func TestSkillLockRejectsLockInsideSkillsRootAndUnreadableWalk(t *testing.T) {
	ws := t.TempDir()
	writeSkill(t, ws, ".oneagent/skills/alpha/SKILL.md", "alpha")
	if _, err := orchestrator.WriteSkillLock(ws, "", ".oneagent/skills/skills.lock.json"); !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("lock inside skills root err = %v, want ErrInvalidParams", err)
	}
	if _, err := orchestrator.WriteSkillLock(ws, "", ""); err != nil {
		t.Fatalf("WriteSkillLock: %v", err)
	}
	evilDir := filepath.Join(ws, ".oneagent", "skills", "evil")
	if err := os.MkdirAll(evilDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(evilDir, "SKILL.md"), []byte("unpinned"), 0o644); err != nil {
		t.Fatal(err)
	}
	if os.Geteuid() != 0 {
		if err := os.Chmod(evilDir, 0o111); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(evilDir, 0o755) })
		if err := orchestrator.VerifySkillLock(context.Background(), ws, ""); !errors.Is(err, orchestrator.ErrSkillHashMismatch) {
			t.Fatalf("unreadable skills dir err = %v, want ErrSkillHashMismatch", err)
		}
	}
}
