package cli_test

import (
	"bytes"
	"encoding/json"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"oneagent/internal/cli"
	"oneagent/internal/platform"
	"oneagent/internal/transport"
)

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
	dir, err := os.MkdirTemp("/tmp", "oa-e2e-*")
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
	go func() {
		done <- cli.Execute([]string{"daemon"}, &stdout, &stderr)
	}()

	// Wait for daemon socket and boot token.
	deadline := time.Now().Add(5 * time.Second)
	var tokBytes []byte
	for time.Now().Before(deadline) {
		b, err := os.ReadFile(paths.BootTokenPath)
		if err == nil && len(bytes.TrimSpace(b)) > 0 {
			if _, serr := os.Stat(paths.SocketPath); serr == nil {
				tokBytes = bytes.TrimSpace(b)
				break
			}
		}
		time.Sleep(25 * time.Millisecond)
	}
	if len(tokBytes) == 0 {
		t.Fatalf("daemon did not become ready; stdout=%q stderr=%q", stdout.String(), stderr.String())
	}

	fi, err := os.Stat(paths.BootTokenPath)
	if err != nil {
		t.Fatalf("stat token: %v", err)
	}
	if fi.Mode().Perm() != 0o600 {
		t.Fatalf("boot token mode = %o, want 0600", fi.Mode().Perm())
	}

	client, err := transport.DialUnix(paths.SocketPath, string(tokBytes))
	if err != nil {
		t.Fatalf("DialUnix: %v", err)
	}
	defer client.Close()

	// 1. daemon.status
	var status struct {
		Version string `json:"version"`
		DataDir string `json:"data_dir"`
	}
	if err := client.Call("daemon.status", nil, &status); err != nil {
		t.Fatalf("daemon.status: %v", err)
	}
	if status.DataDir != dir {
		t.Fatalf("data_dir = %q, want %q", status.DataDir, dir)
	}

	// 2. ws.mint_session
	var wsResp struct {
		RPCWSPath string `json:"rpc_ws_path"`
		WSToken   string `json:"ws_token"`
		ExpiresAt int64  `json:"expires_at_ms"`
	}
	if err := client.Call("ws.mint_session", map[string]string{"client_instance_id": "mac-test-1"}, &wsResp); err != nil {
		t.Fatalf("ws.mint_session: %v", err)
	}
	if wsResp.RPCWSPath != "/ws/rpc" || len(wsResp.WSToken) < 32 || wsResp.ExpiresAt <= time.Now().UnixMilli() {
		t.Fatalf("unexpected ws.mint_session response: %+v", wsResp)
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
