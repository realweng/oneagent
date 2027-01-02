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

func daemonSessionHelperEnv(overrides map[string]string) []string {
	out := make([]string, 0, len(os.Environ())+len(overrides))
	for _, kv := range os.Environ() {
		key := kv
		if i := strings.IndexByte(kv, '='); i >= 0 {
			key = kv[:i]
		}
		if _, replaced := overrides[key]; replaced {
			continue
		}
		if key == "ONEAGENT_DAEMON_LOCK_HELPER" {
			continue
		}
		out = append(out, kv)
	}
	for k, v := range overrides {
		out = append(out, k+"="+v)
	}
	return out
}

func startDaemonSessionHelper(t *testing.T, session string) (*exec.Cmd, *syncBuffer, *syncBuffer) {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatalf("resolve test executable: %v", err)
	}
	cmd := exec.Command(exe, "-test.run=^TestDaemonLockHelperProcess$")
	var stdout, stderr syncBuffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	cmd.Env = daemonSessionHelperEnv(map[string]string{
		"ONEAGENT_DAEMON_LOCK_HELPER": "1",
		"ONEAGENT_SESSION_ID":         session,
	})
	if err := cmd.Start(); err != nil {
		t.Fatalf("start session daemon helper: %v", err)
	}
	return cmd, &stdout, &stderr
}

func waitCmdExit(t *testing.T, cmd *exec.Cmd, timeout time.Duration) error {
	t.Helper()
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		return err
	case <-time.After(timeout):
		_ = cmd.Process.Kill()
		t.Fatalf("daemon helper did not exit promptly")
		return nil
	}
}

func TestDaemonPerLoginSessionIsolation(t *testing.T) {
	home := testTempDir(t, "oas-*")
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	t.Setenv("LOCALAPPDATA", home+"/AppData/Local")
	t.Setenv("XDG_DATA_HOME", home+"/xdg-data")
	t.Setenv("XDG_RUNTIME_DIR", home+"/xdg-run")
	t.Setenv("ONEAGENT_DATA_DIR", "")

	t.Setenv("ONEAGENT_SESSION_ID", "alpha")
	pathsA, err := platform.DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths alpha: %v", err)
	}
	t.Setenv("ONEAGENT_SESSION_ID", "beta")
	pathsB, err := platform.DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths beta: %v", err)
	}
	if pathsA.DataDir == pathsB.DataDir || pathsA.SocketPath == pathsB.SocketPath || pathsA.LockPath == pathsB.LockPath {
		t.Fatalf("alpha and beta paths must differ: A=%+v B=%+v", pathsA, pathsB)
	}

	cmdA, outA, errA := startDaemonSessionHelper(t, "alpha")
	defer func() {
		if cmdA.Process != nil {
			_ = cmdA.Process.Kill()
		}
		_, _ = cmdA.Process.Wait()
	}()
	clientA, _ := waitDaemonReady(pathsA, 8*time.Second)
	if clientA == nil {
		t.Fatalf("alpha daemon not ready; stdout=%q stderr=%q", outA.String(), errA.String())
	}
	defer clientA.Close()
	tokenA, err := os.ReadFile(pathsA.BootTokenPath)
	if err != nil {
		t.Fatalf("read alpha token: %v", err)
	}

	cmdB, outB, errB := startDaemonSessionHelper(t, "beta")
	defer func() {
		if cmdB.Process != nil {
			_ = cmdB.Process.Kill()
		}
		_, _ = cmdB.Process.Wait()
	}()
	clientB, _ := waitDaemonReady(pathsB, 8*time.Second)
	if clientB == nil {
		t.Fatalf("beta daemon not ready alongside alpha; stdout=%q stderr=%q", outB.String(), errB.String())
	}
	defer clientB.Close()

	var statusA, statusB struct {
		PID          int    `json:"pid"`
		DataDir      string `json:"data_dir"`
		SessionScope string `json:"session_scope"`
	}
	if err := clientA.Call("daemon.status", nil, &statusA); err != nil {
		t.Fatalf("alpha daemon.status: %v", err)
	}
	if err := clientB.Call("daemon.status", nil, &statusB); err != nil {
		t.Fatalf("beta daemon.status: %v", err)
	}
	if statusA.SessionScope != "custom-alpha" || statusB.SessionScope != "custom-beta" {
		t.Fatalf("session scopes = %q/%q, want custom-alpha/custom-beta", statusA.SessionScope, statusB.SessionScope)
	}
	if statusA.PID == statusB.PID || statusA.DataDir != pathsA.DataDir || statusB.DataDir != pathsB.DataDir {
		t.Fatalf("daemons not isolated: A=%+v B=%+v", statusA, statusB)
	}

	// Duplicate in alpha's session scope must be rejected and leave alpha untouched.
	dupCmd, dupOut, dupErr := startDaemonSessionHelper(t, "alpha")
	if werr := waitCmdExit(t, dupCmd, 5*time.Second); werr == nil {
		t.Fatalf("duplicate alpha daemon unexpectedly exited cleanly; stdout=%q stderr=%q", dupOut.String(), dupErr.String())
	}
	combined := dupOut.String() + dupErr.String()
	if !strings.Contains(combined, "ERR_DAEMON_ALREADY_RUNNING") || !strings.Contains(combined, `"session_scope":"custom-alpha"`) {
		t.Fatalf("duplicate output missing session lock error: %q", combined)
	}
	tokenAAfter, err := os.ReadFile(pathsA.BootTokenPath)
	if err != nil {
		t.Fatalf("read alpha token after duplicate: %v", err)
	}
	if !bytes.Equal(tokenA, tokenAAfter) {
		t.Fatal("alpha boot token was overwritten by duplicate")
	}
	if _, err := os.Stat(pathsA.SocketPath); err != nil {
		t.Fatalf("alpha socket disappeared after duplicate: %v", err)
	}
	if err := clientB.Call("daemon.status", nil, &statusB); err != nil {
		t.Fatalf("beta daemon became unreachable after alpha duplicate: %v", err)
	}
	if err := clientA.Call("daemon.status", nil, &statusA); err != nil {
		t.Fatalf("alpha daemon became unreachable after duplicate: %v", err)
	}

	_ = clientA.Call("daemon.shutdown", nil, nil)
	_ = clientB.Call("daemon.shutdown", nil, nil)
	clientA.Close()
	clientB.Close()
	_ = waitCmdExit(t, cmdA, 3*time.Second)
	_ = waitCmdExit(t, cmdB, 3*time.Second)
}
