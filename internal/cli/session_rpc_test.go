package cli_test

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"oneagent/internal/cli"
	"oneagent/internal/platform"
	"oneagent/internal/transport"
)

func startDaemonForTest(t *testing.T) (*transport.IPCClient, *syncBuffer, *syncBuffer, func()) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "oa-rpc-*")
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	t.Setenv("ONEAGENT_DATA_DIR", dir)

	paths, err := platform.DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths: %v", err)
	}
	var stdout, stderr syncBuffer
	done := make(chan int, 1)
	go func() { done <- cli.Execute([]string{"daemon"}, &stdout, &stderr) }()

	deadline := time.Now().Add(5 * time.Second)
	var tok string
	for time.Now().Before(deadline) {
		b, rerr := os.ReadFile(paths.BootTokenPath)
		if rerr == nil && len(bytes.TrimSpace(b)) > 0 {
			if _, serr := os.Stat(paths.SocketPath); serr == nil {
				tok = string(bytes.TrimSpace(b))
				break
			}
		}
		time.Sleep(25 * time.Millisecond)
	}
	if tok == "" {
		t.Fatalf("daemon did not become ready; stdout=%q stderr=%q", stdout.String(), stderr.String())
	}
	client, err := transport.DialLocal(paths.SocketPath, tok)
	if err != nil {
		t.Fatalf("DialUnix: %v", err)
	}
	cleanup := func() {
		_ = client.Call("daemon.shutdown", nil, nil)
		_ = client.Close()
		select {
		case <-done:
		case <-time.After(3 * time.Second):
		}
	}
	return client, &stdout, &stderr, cleanup
}

func TestDaemonSessionAndPushRPCs(t *testing.T) {
	client, _, _, cleanup := startDaemonForTest(t)
	defer cleanup()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	// Subscribe to a dedicated thread filter for approval push verification.
	eventsCh, err := client.Subscribe(ctx, nil, "thr_push")
	if err != nil {
		t.Fatalf("Subscribe: %v", err)
	}

	// Workspaces
	var wsList struct {
		Workspaces []map[string]any `json:"workspaces"`
	}
	if err := client.Call("workspace.list", nil, &wsList); err != nil {
		t.Fatalf("workspace.list: %v", err)
	}
	if len(wsList.Workspaces) != 0 {
		t.Fatalf("expected empty workspace list, got %d", len(wsList.Workspaces))
	}

	repo := filepath.Join(t.TempDir(), "repo")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"init", "-b", "main"}, {"config", "user.email", "test@example.com"}, {"config", "user.name", "Test"}} {
		if out, err := exec.Command("git", append([]string{"-C", repo}, args...)...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	if err := os.WriteFile(filepath.Join(repo, "main.go"), []byte("package main\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if out, err := exec.Command("git", "-C", repo, "add", ".").CombinedOutput(); err != nil {
		t.Fatalf("git add: %v %s", err, out)
	}
	if out, err := exec.Command("git", "-C", repo, "commit", "-m", "init").CombinedOutput(); err != nil {
		t.Fatalf("git commit: %v %s", err, out)
	}

	var ws struct {
		ID        string `json:"id"`
		RootPath  string `json:"root_path"`
		IsGitRepo bool   `json:"is_git_repo"`
	}
	if err := client.Call("workspace.add", map[string]any{"name": "demo", "root_path": repo}, &ws); err != nil {
		t.Fatalf("workspace.add: %v", err)
	}
	if ws.ID == "" || !ws.IsGitRepo {
		t.Fatalf("unexpected workspace: %+v", ws)
	}

	// Threads
	var thr struct {
		ID              string `json:"id"`
		ProjectID       string `json:"project_id"`
		WorkspacePath   string `json:"workspace_path"`
		Status          string `json:"status"`
		DriverSessionID string `json:"driver_session_id"`
		WorktreeEnabled bool   `json:"worktree_enabled"`
	}
	if err := client.Call("thread.create", map[string]any{"project_id": ws.ID, "title": "RPC thread", "driver_id": "claude"}, &thr); err != nil {
		t.Fatalf("thread.create: %v", err)
	}
	wantRepo, _ := filepath.EvalSymlinks(repo)
	gotWS, _ := filepath.EvalSymlinks(thr.WorkspacePath)
	if thr.ID == "" || gotWS != wantRepo {
		t.Fatalf("unexpected thread: %+v", thr)
	}
	var thrList struct {
		Threads []map[string]any `json:"threads"`
	}
	if err := client.Call("thread.list", map[string]any{"project_id": ws.ID}, &thrList); err != nil || len(thrList.Threads) != 1 {
		t.Fatalf("thread.list: %v len=%d", err, len(thrList.Threads))
	}

	// turn.start with unknown driver must yield ERR_DRIVER_UNAVAILABLE.
	err = client.Call("turn.start", map[string]any{"thread_id": thr.ID, "prompt": "hi", "driver_id": "definitely_not_a_driver"}, nil)
	var rpcErr *transport.RPCErrorObj
	if !errors.As(err, &rpcErr) || rpcErr.ErrorCode != transport.ErrCodeDriverUnavailable {
		t.Fatalf("expected %s, got %v", transport.ErrCodeDriverUnavailable, err)
	}

	// git.diff returns structured diff from real repo changes.
	if err := os.WriteFile(filepath.Join(repo, "main.go"), []byte("package main\n\nfunc main() {}\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	var diff struct {
		ThreadID string `json:"thread_id"`
		Files    []struct {
			Path  string `json:"path"`
			Added int    `json:"added"`
		} `json:"files"`
		Added   int `json:"added"`
		Removed int `json:"removed"`
	}
	if err := client.Call("git.diff", map[string]any{"thread_id": thr.ID}, &diff); err != nil {
		t.Fatalf("git.diff: %v", err)
	}
	if diff.ThreadID != thr.ID || len(diff.Files) != 1 || diff.Files[0].Path != "main.go" || diff.Added != 2 {
		t.Fatalf("unexpected git.diff: %+v", diff)
	}

	// approval.register / resolve push events filtered by thread.
	var reg struct {
		ID string `json:"id"`
	}
	if err := client.Call("approval.register", map[string]any{
		"thread_id":  "thr_push",
		"tool_name":  "Bash",
		"command":    "rm -rf /tmp/x",
		"risk_level": "high",
	}, &reg); err != nil || reg.ID == "" {
		t.Fatalf("approval.register: %v", err)
	}
	waitPush := func(event string) transport.PushEvent {
		deadline := time.After(3 * time.Second)
		for {
			select {
			case ev := <-eventsCh:
				if ev.Event == event {
					return ev
				}
			case <-deadline:
				t.Fatalf("timed out waiting for push event %s", event)
				return transport.PushEvent{}
			}
		}
	}
	created := waitPush("approval.created")
	if created.ThreadID != "thr_push" {
		t.Fatalf("approval.created thread = %q", created.ThreadID)
	}
	if err := client.Call("approval.resolve", map[string]any{"approval_id": reg.ID, "allow": true, "actor": "tester", "reason": "ok"}, nil); err != nil {
		t.Fatalf("approval.resolve: %v", err)
	}
	resolved := waitPush("approval.resolved")
	if resolved.ThreadID != "thr_push" {
		t.Fatalf("approval.resolved thread = %q", resolved.ThreadID)
	}

	// archive
	var arch struct {
		IsArchived bool `json:"is_archived"`
	}
	if err := client.Call("thread.archive", map[string]any{"thread_id": thr.ID}, &arch); err != nil || !arch.IsArchived {
		t.Fatalf("thread.archive: %v %+v", err, arch)
	}
	// non-existent thread error code
	err = client.Call("git.diff", map[string]any{"thread_id": "thr_missing"}, nil)
	if !errors.As(err, &rpcErr) || rpcErr.ErrorCode != transport.ErrCodeNotFound {
		t.Fatalf("expected NOT_FOUND for missing thread, got %v", err)
	}
}
