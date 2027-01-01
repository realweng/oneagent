package orchestrator_test

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"oneagent/internal/orchestrator"
)

func writeLoaderFixture(t *testing.T, root, driverID, content string) (adapterPath string, shaHex string) {
	t.Helper()
	if err := os.MkdirAll(root, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(root, 0o700); err != nil {
		t.Fatal(err)
	}
	adapterPath = filepath.Join(root, driverID)
	if err := os.WriteFile(adapterPath, []byte(content), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(adapterPath, 0o700); err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256([]byte(content))
	shaHex = hex.EncodeToString(sum[:])
	mf := map[string]any{
		"version": 1,
		"adapters": map[string]any{
			driverID: map[string]any{"file": driverID, "sha256": shaHex},
		},
	}
	raw, _ := json.Marshal(mf)
	manifestPath := filepath.Join(root, "manifest.json")
	if err := os.WriteFile(manifestPath, raw, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(manifestPath, 0o600); err != nil {
		t.Fatal(err)
	}
	return adapterPath, shaHex
}

func TestAdapterLoaderHotpatchChecksumAndPermissions(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("POSIX permission-bit and symlink semantics; covered on Unix hosts")
	}
	ctx := context.Background()

	// No manifest => built-in fallback.
	empty := t.TempDir()
	if err := os.Chmod(empty, 0o700); err != nil {
		t.Fatal(err)
	}
	l := orchestrator.NewAdapterLoader(empty)
	if spec, err := l.Resolve(ctx, "claude", "/tmp"); err != nil || spec != nil {
		t.Fatalf("empty root Resolve = %+v, %v; want nil, nil", spec, err)
	}

	// Missing root is created 0700 and resolves to built-in fallback.
	fresh := filepath.Join(t.TempDir(), "nested", "adapters")
	lFresh := orchestrator.NewAdapterLoader(fresh)
	if spec, err := lFresh.Resolve(ctx, "claude", "/tmp"); err != nil || spec != nil {
		t.Fatalf("fresh root Resolve = %+v, %v; want nil, nil", spec, err)
	}
	if fi, err := os.Stat(fresh); err != nil || fi.Mode().Perm() != 0o700 {
		t.Fatalf("fresh root perms = %v err=%v, want 0700", fi, err)
	}

	// Valid pinned hot-patch resolves to source=hotpatch.
	root := t.TempDir()
	adapterPath, sha := writeLoaderFixture(t, root, "claude", "#!/bin/sh\nexit 0\n")
	loader := orchestrator.NewAdapterLoader(root)
	spec, err := loader.Resolve(ctx, "claude", "/tmp")
	if err != nil || spec == nil {
		t.Fatalf("valid Resolve = %+v, %v", spec, err)
	}
	if spec.Source != "hotpatch" || spec.Command != adapterPath || !spec.SupportsPermissionInterception {
		t.Fatalf("unexpected hotpatch spec: %+v", spec)
	}
	// Driver without an entry falls back to built-in.
	if spec, err := loader.Resolve(ctx, "codex", "/tmp"); err != nil || spec != nil {
		t.Fatalf("unlisted driver Resolve = %+v, %v; want nil, nil", spec, err)
	}

	// Tampered content fails closed with checksum mismatch.
	if err := os.WriteFile(adapterPath, []byte("#!/bin/sh\necho evil\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("tampered Resolve err = %v, want ErrAdapterChecksumMismatch", err)
	}
	if _, err := os.Stat(adapterPath); err != nil {
		t.Fatalf("adapter missing: %v", err)
	}

	// Restore correct content but loosen adapter permissions => fail closed.
	if err := os.WriteFile(adapterPath, []byte("#!/bin/sh\nexit 0\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(adapterPath, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("loose adapter perms err = %v, want ErrAdapterChecksumMismatch", err)
	}
	_ = os.Chmod(adapterPath, 0o700)

	// Manifest with group/world perms => fail closed.
	mfPath := filepath.Join(root, "manifest.json")
	_ = os.Chmod(mfPath, 0o644)
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("loose manifest perms err = %v, want ErrAdapterChecksumMismatch", err)
	}
	_ = os.Chmod(mfPath, 0o600)

	// Path traversal in manifest file field => fail closed.
	bad, _ := json.Marshal(map[string]any{
		"version":  1,
		"adapters": map[string]any{"claude": map[string]any{"file": "../escape", "sha256": sha}},
	})
	_ = os.WriteFile(mfPath, bad, 0o600)
	_ = os.Chmod(mfPath, 0o600)
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("traversal err = %v, want ErrAdapterChecksumMismatch", err)
	}

	// Restore valid manifest, then test non-executable adapter, symlink swap, malformed manifest, and bad driver id.
	good, _ := json.Marshal(map[string]any{
		"version":  1,
		"adapters": map[string]any{"claude": map[string]any{"file": "claude", "sha256": sha}},
	})
	_ = os.WriteFile(mfPath, good, 0o600)
	_ = os.Chmod(mfPath, 0o600)
	if err := os.Chmod(adapterPath, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("non-executable adapter err = %v, want ErrAdapterChecksumMismatch", err)
	}
	_ = os.Chmod(adapterPath, 0o700)
	realAdapter := filepath.Join(root, "real-claude")
	if err := os.Rename(adapterPath, realAdapter); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(realAdapter, adapterPath); err != nil {
		t.Fatal(err)
	}
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("symlink adapter err = %v, want ErrAdapterChecksumMismatch", err)
	}
	_ = os.Remove(adapterPath)
	_ = os.Rename(realAdapter, adapterPath)
	_ = os.WriteFile(mfPath, []byte("{malformed"), 0o600)
	_ = os.Chmod(mfPath, 0o600)
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("malformed manifest err = %v, want ErrAdapterChecksumMismatch", err)
	}
	_ = os.WriteFile(mfPath, good, 0o600)
	_ = os.Chmod(mfPath, 0o600)
	if _, err := loader.Resolve(ctx, "BadID!", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("invalid driver id err = %v, want ErrAdapterChecksumMismatch", err)
	}
}

func testGit(t *testing.T, repo string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", append([]string{"-C", repo}, args...)...)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v failed: %v (%s)", args, err, string(out))
	}
	return string(out)
}

func TestWorktreeListMergeConflictAbortAndRemove(t *testing.T) {
	sm, _, _, _ := newFakeDriverSM(t)
	ctx := context.Background()
	repo := initTestRepo(t)
	ws, err := sm.AddWorkspace(ctx, "repo", repo)
	if err != nil {
		t.Fatalf("AddWorkspace: %v", err)
	}

	// Thread 1: clean merge path.
	thr1, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{
		ProjectID: ws.ID, Title: "merge ok", DriverID: "claude", WorktreeEnabled: true, Branch: "wt/merge-ok",
	})
	if err != nil {
		t.Fatalf("CreateThread thr1: %v", err)
	}
	if err := os.WriteFile(filepath.Join(thr1.WorktreePath, "feature.txt"), []byte("feature\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	testGit(t, thr1.WorktreePath, "add", "feature.txt")
	testGit(t, thr1.WorktreePath, "commit", "-m", "add feature")

	list, err := sm.ListWorktrees(ctx, ws.ID, "")
	if err != nil {
		t.Fatalf("ListWorktrees: %v", err)
	}
	if len(list.Worktrees) < 2 {
		t.Fatalf("expected main + linked worktree, got %+v", list.Worktrees)
	}
	var linked *orchestrator.SessionWorktree
	for i := range list.Worktrees {
		if list.Worktrees[i].ThreadID == thr1.ID {
			linked = &list.Worktrees[i]
		}
		if list.Worktrees[i].IsMain && list.Worktrees[i].Branch != "main" {
			t.Fatalf("main worktree branch = %q, want main", list.Worktrees[i].Branch)
		}
	}
	if linked == nil || linked.Branch != "wt/merge-ok" || linked.IsMain || linked.ThreadTitle != "merge ok" {
		t.Fatalf("linked worktree not enriched correctly: %+v", list.Worktrees)
	}

	merged, err := sm.MergeWorktree(ctx, thr1.ID, "")
	if err != nil {
		t.Fatalf("MergeWorktree clean: %v", err)
	}
	if !merged.Merged || merged.CommitSHA == "" || merged.TargetBranch != "main" || merged.Branch != "wt/merge-ok" {
		t.Fatalf("unexpected merge result: %+v", merged)
	}
	if _, err := os.Stat(filepath.Join(repo, "feature.txt")); err != nil {
		t.Fatalf("merged file missing in main repo: %v", err)
	}

	// Thread 2: conflict must abort safely without leaving MERGE_HEAD or partially merged state.
	thr2, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{
		ProjectID: ws.ID, Title: "merge conflict", DriverID: "claude", WorktreeEnabled: true, Branch: "wt/conflict",
	})
	if err != nil {
		t.Fatalf("CreateThread thr2: %v", err)
	}
	if err := os.WriteFile(filepath.Join(thr2.WorktreePath, "README.md"), []byte("# from worktree\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	testGit(t, thr2.WorktreePath, "add", "README.md")
	testGit(t, thr2.WorktreePath, "commit", "-m", "worktree readme change")
	if err := os.WriteFile(filepath.Join(repo, "README.md"), []byte("# from main\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	testGit(t, repo, "add", "README.md")
	testGit(t, repo, "commit", "-m", "main readme change")
	mainHeadBefore := strings.TrimSpace(testGit(t, repo, "rev-parse", "HEAD"))
	mainReadmeBefore, _ := os.ReadFile(filepath.Join(repo, "README.md"))

	if _, err := sm.MergeWorktree(ctx, thr2.ID, ""); !errors.Is(err, orchestrator.ErrWorktreeConflict) {
		t.Fatalf("MergeWorktree conflict err = %v, want ErrWorktreeConflict", err)
	}
	if out, err := exec.Command("git", "-C", repo, "rev-parse", "-q", "--verify", "MERGE_HEAD").CombinedOutput(); err == nil {
		t.Fatalf("MERGE_HEAD still present after conflict abort: %s", string(out))
	}
	status := strings.TrimSpace(testGit(t, repo, "status", "--porcelain"))
	if status != "" {
		t.Fatalf("main repo dirty after conflict abort: %q", status)
	}
	mainHeadAfter := strings.TrimSpace(testGit(t, repo, "rev-parse", "HEAD"))
	if mainHeadBefore != mainHeadAfter {
		t.Fatalf("main HEAD moved after aborted merge: %s -> %s", mainHeadBefore, mainHeadAfter)
	}
	mainReadmeAfter, _ := os.ReadFile(filepath.Join(repo, "README.md"))
	if string(mainReadmeBefore) != string(mainReadmeAfter) {
		t.Fatalf("main README changed after aborted merge")
	}

	// Thread 3: dirty worktree refuses non-forced removal, then force succeeds.
	thr3, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{
		ProjectID: ws.ID, Title: "dirty remove", DriverID: "claude", WorktreeEnabled: true, Branch: "wt/dirty",
	})
	if err != nil {
		t.Fatalf("CreateThread thr3: %v", err)
	}
	if err := os.WriteFile(filepath.Join(thr3.WorktreePath, "README.md"), []byte("dirty\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := sm.RemoveThreadWorktree(ctx, thr3.ID, false); !errors.Is(err, orchestrator.ErrWorktreeConflict) {
		t.Fatalf("dirty remove err = %v, want ErrWorktreeConflict", err)
	}
	if err := sm.RemoveThreadWorktree(ctx, thr3.ID, true); err != nil {
		t.Fatalf("forced dirty remove: %v", err)
	}
	if _, err := os.Stat(thr3.WorktreePath); !os.IsNotExist(err) {
		t.Fatalf("dirty worktree dir still exists: %v", err)
	}

	// Remove clean worktree: clears thread binding and removes directory.
	if err := sm.RemoveThreadWorktree(ctx, thr1.ID, false); err != nil {
		t.Fatalf("RemoveThreadWorktree: %v", err)
	}
	reloaded, err := sm.GetThread(ctx, thr1.ID)
	if err != nil {
		t.Fatal(err)
	}
	if reloaded.WorktreePath != "" || reloaded.WorktreeBranch != "" {
		t.Fatalf("thread worktree binding not cleared: %+v", reloaded)
	}
	if _, err := os.Stat(thr1.WorktreePath); !os.IsNotExist(err) {
		t.Fatalf("worktree dir still exists: %v", err)
	}
	// Remove a thread without a worktree is invalid params.
	if err := sm.RemoveThreadWorktree(ctx, thr1.ID, false); !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("second remove err = %v, want ErrInvalidParams", err)
	}
}

func TestDiffCommentsPersistenceAndAssembleFixPrompt(t *testing.T) {
	sm, _, _, _ := newFakeDriverSM(t)
	ctx := context.Background()
	repo := initTestRepo(t)
	ws, err := sm.AddWorkspace(ctx, "repo", repo)
	if err != nil {
		t.Fatal(err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "comments", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}
	if list, err := sm.ListDiffComments(ctx, thr.ID); err != nil || len(list) != 0 {
		t.Fatalf("initial ListDiffComments = %+v, %v", list, err)
	}
	c2, err := sm.AddDiffComment(ctx, thr.ID, "b.go", 12, "reviewer", "second file\nwith newline")
	if err != nil {
		t.Fatalf("AddDiffComment c2: %v", err)
	}
	c1, err := sm.AddDiffComment(ctx, thr.ID, "a.go", 3, "", "rename variable")
	if err != nil {
		t.Fatalf("AddDiffComment c1: %v", err)
	}
	if !strings.HasPrefix(c1.ID, "cmt_") || c1.Author != "user" || c1.State != "open" {
		t.Fatalf("unexpected comment: %+v", c1)
	}
	list, err := sm.ListDiffComments(ctx, thr.ID)
	if err != nil || len(list) != 2 {
		t.Fatalf("ListDiffComments = %+v, %v", list, err)
	}
	if list[0].ID != c1.ID || list[1].ID != c2.ID {
		t.Fatalf("comments not ordered by file/line: %+v", list)
	}
	promptZh, count, err := sm.AssembleFixPrompt(ctx, thr.ID, "zh-Hans")
	if err != nil || count != 2 {
		t.Fatalf("AssembleFixPrompt zh count=%d err=%v", count, err)
	}
	for _, want := range []string{"请根据以下行内评审意见", "`a.go:3` — rename variable", "`b.go:12` — second file", "   with newline"} {
		if !strings.Contains(promptZh, want) {
			t.Fatalf("zh prompt missing %q:\n%s", want, promptZh)
		}
	}
	promptEn, count, err := sm.AssembleFixPrompt(ctx, thr.ID, "en-US")
	if err != nil || count != 2 || !strings.Contains(promptEn, "Please address the following inline review comments") {
		t.Fatalf("en prompt unexpected (count=%d err=%v):\n%s", count, err, promptEn)
	}

	if after, err := sm.ListDiffComments(ctx, thr.ID); err != nil || len(after) != 2 || after[0].State != "sent" || after[1].State != "sent" {
		t.Fatalf("comments should be marked sent after assemble: %+v err=%v", after, err)
	}
	if err := sm.DeleteDiffComment(ctx, c1.ID); err != nil {
		t.Fatalf("DeleteDiffComment: %v", err)
	}
	if err := sm.DeleteDiffComment(ctx, c1.ID); !errors.Is(err, orchestrator.ErrDiffCommentNotFound) {
		t.Fatalf("delete missing err = %v, want ErrDiffCommentNotFound", err)
	}
	prompt2, count, err := sm.AssembleFixPrompt(ctx, thr.ID, "en")
	if err != nil || count != 1 || strings.Contains(prompt2, "a.go") {
		t.Fatalf("prompt after delete = count %d err=%v:\n%s", count, err, prompt2)
	}

	// Validation errors.
	if _, err := sm.AddDiffComment(ctx, thr.ID, "", 1, "u", "x"); !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("empty path err = %v", err)
	}
	if _, err := sm.AddDiffComment(ctx, thr.ID, "a.go", 0, "u", "x"); !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("line 0 err = %v", err)
	}
	if _, err := sm.AddDiffComment(ctx, "thr_missing", "a.go", 1, "u", "x"); !errors.Is(err, orchestrator.ErrThreadNotFound) {
		t.Fatalf("missing thread err = %v", err)
	}
}
