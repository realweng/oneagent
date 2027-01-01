package cli_test

import (
	"bytes"
	"encoding/json"
	"os"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"oneagent/internal/cli"
	"oneagent/internal/platform"
	"oneagent/internal/transport"
)

// testTempDir creates a short-path temp dir (/tmp on Unix for sun_path limits; os.TempDir on Windows).
func testTempDir(t *testing.T, pattern string) string {
	t.Helper()
	root := "/tmp"
	if runtime.GOOS == "windows" {
		root = ""
	}
	dir, err := os.MkdirTemp(root, pattern)
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

// waitDaemonReady polls the boot token and dials the local IPC endpoint. On Windows the
// socket path maps to a Named Pipe (not a stat-able file), so readiness is a successful dial.
func waitDaemonReady(paths platform.RuntimePaths, timeout time.Duration) (*transport.IPCClient, string) {
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		b, err := os.ReadFile(paths.BootTokenPath)
		if err == nil {
			tok := string(bytes.TrimSpace(b))
			if tok != "" {
				if client, derr := transport.DialLocal(paths.SocketPath, tok); derr == nil {
					return client, tok
				}
			}
		}
		time.Sleep(25 * time.Millisecond)
	}
	return nil, ""
}

type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (s *syncBuffer) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.buf.Write(p)
}

func (s *syncBuffer) String() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.buf.String()
}

func TestDaemonEndToEndLifecycle(t *testing.T) {
	dir := testTempDir(t, "oa-e2e-*")
	t.Setenv("ONEAGENT_DATA_DIR", dir)

	paths, err := platform.DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths: %v", err)
	}

	var stdout, stderr syncBuffer
	done := make(chan int, 1)
	go func() {
		done <- cli.Execute([]string{"daemon"}, &stdout, &stderr)
	}()

	// Wait for daemon socket/pipe and boot token.
	client, tok := waitDaemonReady(paths, 5*time.Second)
	if client == nil {
		t.Fatalf("daemon did not become ready; stdout=%q stderr=%q", stdout.String(), stderr.String())
	}
	defer client.Close()
	_ = tok

	fi, err := os.Stat(paths.BootTokenPath)
	if err != nil {
		t.Fatalf("stat token: %v", err)
	}
	if runtime.GOOS != "windows" && fi.Mode().Perm() != 0o600 {
		t.Fatalf("boot token mode = %o, want 0600", fi.Mode().Perm())
	}

	// 1. daemon.status
	var status struct {
		Version string `json:"version"`
		DataDir string `json:"data_dir"`
		Pid     int    `json:"pid"`
	}
	if err := client.Call("daemon.status", nil, &status); err != nil {
		t.Fatalf("daemon.status: %v", err)
	}
	if status.DataDir != dir {
		t.Fatalf("data_dir = %q, want %q", status.DataDir, dir)
	}
	if status.Pid == 0 || status.Pid != os.Getpid() {
		t.Fatalf("daemon.status pid = %d, want %d", status.Pid, os.Getpid())
	}

	// 1b. driver.list reports all Tier-1 drivers with the doctor schema.
	var driverList struct {
		Drivers []map[string]any `json:"drivers"`
	}
	if err := client.Call("driver.list", map[string]any{}, &driverList); err != nil {
		t.Fatalf("driver.list: %v", err)
	}
	if len(driverList.Drivers) != 3 {
		t.Fatalf("driver.list returned %d drivers, want 3", len(driverList.Drivers))
	}
	seenDrivers := map[string]bool{}
	for _, d := range driverList.Drivers {
		id, _ := d["driver_id"].(string)
		seenDrivers[id] = true
		for _, key := range []string{"label", "adapter", "source", "status", "protocol", "policy", "detail"} {
			if _, ok := d[key]; !ok {
				t.Fatalf("driver %q missing field %q: %+v", id, key, d)
			}
		}
		if d["status"] != "ready" && d["status"] != "unavailable" {
			t.Fatalf("driver %q unexpected status %v", id, d["status"])
		}
	}
	for _, id := range []string{"claude", "codex", "kimi"} {
		if !seenDrivers[id] {
			t.Fatalf("driver.list missing %q: %+v", id, seenDrivers)
		}
	}

	// 2. Verify legacy WebView ws.mint_session RPC is removed (pure-native v3.1)
	if err := client.Call("ws.mint_session", map[string]string{"client_instance_id": "mac-test-1"}, nil); err == nil || !strings.Contains(err.Error(), transport.ErrCodeMethodNotFound) {
		t.Fatalf("expected ws.mint_session removed (%s), got: %v", transport.ErrCodeMethodNotFound, err)
	}

	// 3. token issue / validate / revoke via CLI
	var tokOut, tokErr bytes.Buffer
	if code := cli.Execute([]string{"token", "issue", "--thread", "thr_e2e", "--scope", "write", "--ttl", "60"}, &tokOut, &tokErr); code != 0 {
		t.Fatalf("token issue failed (%d): %s", code, tokErr.String())
	}
	var issued struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(tokOut.Bytes(), &issued); err != nil || !strings.HasPrefix(issued.Token, "oal_") {
		t.Fatalf("unexpected token issue output: %q", tokOut.String())
	}
	tokOut.Reset()
	if code := cli.Execute([]string{"token", "validate", issued.Token}, &tokOut, &tokErr); code != 0 {
		t.Fatalf("token validate failed (%d): %s", code, tokErr.String())
	}
	tokOut.Reset()
	if code := cli.Execute([]string{"token", "revoke", issued.Token}, &tokOut, &tokErr); code != 0 {
		t.Fatalf("token revoke failed (%d): %s", code, tokErr.String())
	}

	// 4. approval register + non-TTY block + TTY allow
	var reg struct {
		ID string `json:"id"`
	}
	if err := client.Call("approval.register", map[string]any{
		"thread_id": "thr_e2e",
		"tool_name": "shell_exec",
		"command":   "go test ./...",
	}, &reg); err != nil || reg.ID == "" {
		t.Fatalf("approval.register: %v (%+v)", err, reg)
	}
	var aprOut, aprErr bytes.Buffer
	t.Setenv("ONEAGENT_TEST_TTY", "")
	if code := cli.Execute([]string{"approve", reg.ID, "--allow"}, &aprOut, &aprErr); code == 0 || !strings.Contains(aprErr.String(), transport.ErrCodeNonTTYBlocked) {
		t.Fatalf("expected non-TTY approve blocked with %s, code=%d stderr=%q", transport.ErrCodeNonTTYBlocked, code, aprErr.String())
	}
	t.Setenv("ONEAGENT_TEST_TTY", "1")
	aprOut.Reset()
	aprErr.Reset()
	if code := cli.Execute([]string{"approve", reg.ID, "--allow", "--reason", "verified"}, &aprOut, &aprErr); code != 0 {
		t.Fatalf("TTY approve failed (%d): %s", code, aprErr.String())
	}

	// 4b. Structured error codes: approval not found + path escape + settings persistence
	if err := client.Call("approval.resolve", map[string]any{"approval_id": "apr_missing", "allow": true}, nil); err == nil || !strings.Contains(err.Error(), transport.ErrCodeApprovalNotFound) {
		t.Fatalf("expected %s, got %v", transport.ErrCodeApprovalNotFound, err)
	}
	// Approval resolve uses the allow boolean contract (not decision strings).
	var reg2 struct {
		ID string `json:"id"`
	}
	if err := client.Call("approval.register", map[string]any{
		"thread_id": "thr_e2e",
		"tool_name": "shell_exec",
		"command":   "go test ./internal/...",
	}, &reg2); err != nil || reg2.ID == "" {
		t.Fatalf("approval.register second: %v (%+v)", err, reg2)
	}
	var resolved struct {
		Decision string `json:"decision"`
		Actor    string `json:"actor"`
		Reason   string `json:"reason"`
	}
	if err := client.Call("approval.resolve", map[string]any{
		"approval_id": reg2.ID,
		"allow":       true,
		"actor":       "linux-desktop",
		"reason":      "approved in test",
	}, &resolved); err != nil {
		t.Fatalf("approval.resolve allow=true: %v", err)
	}
	if resolved.Decision != "approved" || resolved.Actor != "linux-desktop" || resolved.Reason != "approved in test" {
		t.Fatalf("approval.resolve allow=true returned %+v", resolved)
	}
	if err := client.Call("path.validate_open", map[string]any{"root_dir": dir, "target_path": "../escape.txt"}, nil); err == nil || !strings.Contains(err.Error(), transport.ErrCodePathEscape) {
		t.Fatalf("expected %s, got %v", transport.ErrCodePathEscape, err)
	}
	if err := client.Call("settings.set", map[string]any{"key": "locale", "value": "zh-CN"}, nil); err != nil {
		t.Fatalf("settings.set: %v", err)
	}
	var gotSetting struct {
		Found bool   `json:"found"`
		Value string `json:"value"`
	}
	if err := client.Call("settings.get", map[string]any{"key": "locale"}, &gotSetting); err != nil || !gotSetting.Found || gotSetting.Value != "zh-CN" {
		t.Fatalf("settings.get unexpected: %+v err=%v", gotSetting, err)
	}

	// 5. inspect
	var insOut, insErr bytes.Buffer
	if code := cli.Execute([]string{"inspect"}, &insOut, &insErr); code != 0 {
		t.Fatalf("inspect failed (%d): %s", code, insErr.String())
	}

	// 6. daemon.shutdown
	var shut map[string]any
	if err := client.Call("daemon.shutdown", nil, &shut); err != nil {
		t.Fatalf("daemon.shutdown: %v", err)
	}

	select {
	case code := <-done:
		if code != 0 {
			t.Fatalf("daemon exit code = %d, want 0; stderr=%q", code, stderr.String())
		}
	case <-time.After(3 * time.Second):
		t.Fatal("daemon did not shut down within 3s")
	}

	if !strings.Contains(stdout.String(), "listening on") {
		t.Fatalf("unexpected daemon stdout: %q", stdout.String())
	}
}
