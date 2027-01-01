package cli_test

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"

	"oneagent/internal/cli"
	"oneagent/internal/platform"
)

// TestDaemonLockHelperProcess re-executes the test binary as a real `oneagent daemon`
// process so the exclusive OS lock and socket ownership are exercised across processes.
func TestDaemonLockHelperProcess(t *testing.T) {
	if os.Getenv("ONEAGENT_DAEMON_LOCK_HELPER") != "1" {
		return
	}
	code := cli.Execute([]string{"daemon"}, os.Stdout, os.Stderr)
	os.Exit(code)
}

func startDaemonHelper(t *testing.T, dataDir string) (*exec.Cmd, *syncBuffer, *syncBuffer) {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatalf("resolve test executable: %v", err)
	}
	cmd := exec.Command(exe, "-test.run=^TestDaemonLockHelperProcess$")
	var stdout, stderr syncBuffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	env := append(os.Environ(), "ONEAGENT_DAEMON_LOCK_HELPER=1", "ONEAGENT_DATA_DIR="+dataDir)
	cmd.Env = env
	if err := cmd.Start(); err != nil {
		t.Fatalf("start daemon helper: %v", err)
	}
	return cmd, &stdout, &stderr
}

func TestDaemonSingleInstanceLockProtectsLiveDaemon(t *testing.T) {
	dir := testTempDir(t, "oa-lock-*")
	paths := platform.PathsFromRoot(dir)

	firstCmd, firstOut, firstErr := startDaemonHelper(t, dir)
	defer func() {
		if firstCmd.Process != nil {
			_ = firstCmd.Process.Kill()
		}
		_, _ = firstCmd.Process.Wait()
	}()

	client, tok := waitDaemonReady(paths, 8*time.Second)
	if client == nil {
		t.Fatalf("first daemon did not become ready; stdout=%q stderr=%q", firstOut.String(), firstErr.String())
	}
	defer client.Close()

	// Record the live boot token and socket identity.
	tokenBefore, err := os.ReadFile(paths.BootTokenPath)
	if err != nil {
		t.Fatalf("read boot token: %v", err)
	}
	var statusBefore struct {
		PID int `json:"pid"`
	}
	if err := client.Call("daemon.status", nil, &statusBefore); err != nil {
		t.Fatalf("daemon.status: %v", err)
	}
	if statusBefore.PID == 0 || statusBefore.PID != firstCmd.Process.Pid {
		t.Fatalf("daemon.status pid = %d, want helper pid %d", statusBefore.PID, firstCmd.Process.Pid)
	}
	if tok == "" {
		t.Fatal("empty boot token")
	}

	// Launch a competing daemon with the same data dir. It must be rejected by the
	// exclusive lock, emit ERR_DAEMON_ALREADY_RUNNING, and exit non-zero.
	secondCmd, secondOut, secondErr := startDaemonHelper(t, dir)
	waitDone := make(chan error, 1)
	go func() { waitDone <- secondCmd.Wait() }()
	select {
	case werr := <-waitDone:
		if werr == nil {
			t.Fatalf("second daemon unexpectedly exited cleanly; stdout=%q stderr=%q", secondOut.String(), secondErr.String())
		}
	case <-time.After(5 * time.Second):
		_ = secondCmd.Process.Kill()
		t.Fatalf("second daemon did not exit promptly; stdout=%q stderr=%q", secondOut.String(), secondErr.String())
	}
	combined := secondOut.String() + secondErr.String()
	if !strings.Contains(combined, "ERR_DAEMON_ALREADY_RUNNING") {
		t.Fatalf("second daemon output missing ERR_DAEMON_ALREADY_RUNNING: %q", combined)
	}

	// The live daemon's boot token and socket must be untouched and still functional.
	tokenAfter, err := os.ReadFile(paths.BootTokenPath)
	if err != nil {
		t.Fatalf("read boot token after second launch: %v", err)
	}
	if !bytes.Equal(tokenBefore, tokenAfter) {
		t.Fatalf("boot token was overwritten by duplicate daemon")
	}
	if _, err := os.Stat(paths.SocketPath); err != nil {
		t.Fatalf("live socket disappeared after duplicate daemon: %v", err)
	}
	var statusAfter struct {
		PID int `json:"pid"`
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	if err := client.CallContext(ctx, "daemon.status", nil, &statusAfter); err != nil {
		t.Fatalf("live daemon became unreachable after duplicate launch: %v", err)
	}
	if statusAfter.PID != statusBefore.PID {
		t.Fatalf("live daemon pid changed: %d -> %d", statusBefore.PID, statusAfter.PID)
	}
	if lockPID := platform.ReadLockPID(paths.LockPath); lockPID != statusBefore.PID {
		t.Fatalf("lock file pid = %d, want %d", lockPID, statusBefore.PID)
	}

	// Gracefully stop the helper.
	_ = client.Call("daemon.shutdown", nil, nil)
	client.Close()
	select {
	case <-waitDone:
	default:
	}
	done := make(chan struct{})
	go func() { _, _ = firstCmd.Process.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		_ = firstCmd.Process.Kill()
	}
}
