package cli_test

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"oneagent/internal/cli"
	"oneagent/internal/diag"
	"oneagent/internal/platform"
	"oneagent/internal/transport"
)

type jsonRPCResponse struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Result  map[string]any  `json:"result,omitempty"`
	Error   *struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	} `json:"error,omitempty"`
}

func startTestDaemon(t *testing.T) (string, *transport.IPCClient, func()) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "oa-sub-*")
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

	client, err := transport.DialLocal(paths.SocketPath, string(tokBytes))
	if err != nil {
		t.Fatalf("DialUnix: %v", err)
	}

	shutdown := func() {
		var shut map[string]any
		if err := client.Call("daemon.shutdown", nil, &shut); err != nil {
			t.Errorf("daemon.shutdown: %v", err)
		}
		_ = client.Close()
		select {
		case code := <-done:
			if code != 0 {
				t.Errorf("daemon exit code = %d, want 0; stderr=%q", code, stderr.String())
			}
		case <-time.After(3 * time.Second):
			t.Error("daemon did not shut down within 3s")
		}
	}
	return dir, client, shutdown
}

func decodeJSONLines(t *testing.T, raw string) []jsonRPCResponse {
	t.Helper()
	var out []jsonRPCResponse
	sc := bufio.NewScanner(strings.NewReader(raw))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		var r jsonRPCResponse
		if err := json.Unmarshal([]byte(line), &r); err != nil {
			t.Fatalf("unmarshal response line %q: %v", line, err)
		}
		out = append(out, r)
	}
	if err := sc.Err(); err != nil {
		t.Fatalf("scan responses: %v", err)
	}
	return out
}

func TestMCPStdioBridgeValidInvalidAndRevokedTokens(t *testing.T) {
	_, client, shutdown := startTestDaemon(t)
	defer shutdown()

	// Issue a valid lease token via CLI.
	var tokOut, tokErr bytes.Buffer
	if code := cli.Execute([]string{"token", "issue", "--thread", "thr_mcp_1", "--scope", "write", "--ttl", "60"}, &tokOut, &tokErr); code != 0 {
		t.Fatalf("token issue failed (%d): %s", code, tokErr.String())
	}
	var issued struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(tokOut.Bytes(), &issued); err != nil || !strings.HasPrefix(issued.Token, "oal_") {
		t.Fatalf("unexpected token issue output: %q", tokOut.String())
	}

	// 1. Valid lease token via --token flag bridges multiple JSON-RPC calls to daemon mcp.call.
	t.Run("valid_token_flag", func(t *testing.T) {
		in := strings.Join([]string{
			`{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}`,
			`{"jsonrpc":"2.0","id":"req-2","method":"oneagent.dispatch_task","params":{"prompt":"run tests"}}`,
		}, "\n") + "\n"
		var stdout, stderr bytes.Buffer
		code := cli.ExecuteWithIO([]string{"mcp-stdio", "--token", issued.Token}, strings.NewReader(in), &stdout, &stderr)
		if code != 0 {
			t.Fatalf("mcp-stdio exit = %d, stderr=%q", code, stderr.String())
		}
		resps := decodeJSONLines(t, stdout.String())
		if len(resps) != 2 {
			t.Fatalf("got %d responses, want 2: %q", len(resps), stdout.String())
		}
		if resps[0].Error != nil || string(resps[0].ID) != "1" {
			t.Fatalf("resp[0] unexpected: %+v", resps[0])
		}
		if resps[0].Result["ok"] != true || resps[0].Result["thread_id"] != "thr_mcp_1" || resps[0].Result["scope"] != "write" || resps[0].Result["method"] != "tools/list" {
			t.Fatalf("resp[0].Result unexpected: %+v", resps[0].Result)
		}
		if resps[1].Error != nil || string(resps[1].ID) != `"req-2"` || resps[1].Result["method"] != "oneagent.dispatch_task" {
			t.Fatalf("resp[1] unexpected: %+v", resps[1])
		}
	})

	// 2. Valid lease token via default env var and --token-env flag.
	t.Run("valid_token_env_and_token_env_flag", func(t *testing.T) {
		t.Setenv("ONEAGENT_MCP_LEASE_TOKEN", issued.Token)
		var stdout, stderr bytes.Buffer
		in := `{"jsonrpc":"2.0","id":10,"method":"oneagent.get_task_status","params":{"run_id":"r1"}}` + "\n"
		if code := cli.ExecuteWithIO([]string{"mcp-stdio"}, strings.NewReader(in), &stdout, &stderr); code != 0 {
			t.Fatalf("mcp-stdio env exit = %d, stderr=%q", code, stderr.String())
		}
		resps := decodeJSONLines(t, stdout.String())
		if len(resps) != 1 || resps[0].Error != nil || resps[0].Result["ok"] != true {
			t.Fatalf("unexpected env response: %+v", resps)
		}

		t.Setenv("ONEAGENT_MCP_LEASE_TOKEN", "")
		t.Setenv("CUSTOM_SSH_MCP_TOKEN", issued.Token)
		stdout.Reset()
		stderr.Reset()
		if code := cli.ExecuteWithIO([]string{"mcp-stdio", "--token-env", "CUSTOM_SSH_MCP_TOKEN"}, strings.NewReader(in), &stdout, &stderr); code != 0 {
			t.Fatalf("mcp-stdio --token-env exit = %d, stderr=%q", code, stderr.String())
		}
		resps = decodeJSONLines(t, stdout.String())
		if len(resps) != 1 || resps[0].Error != nil || resps[0].Result["thread_id"] != "thr_mcp_1" {
			t.Fatalf("unexpected --token-env response: %+v", resps)
		}
	})

	// 3. Invalid lease token is rejected by daemon mcp.call with JSON-RPC error.
	t.Run("invalid_token_rejected", func(t *testing.T) {
		in := `{"jsonrpc":"2.0","id":2,"method":"oneagent.dispatch_task","params":{}}` + "\n"
		var stdout, stderr bytes.Buffer
		code := cli.ExecuteWithIO([]string{"mcp-stdio", "--token", "oal_invalid_deadbeef"}, strings.NewReader(in), &stdout, &stderr)
		if code != 0 {
			t.Fatalf("mcp-stdio exit = %d, stderr=%q", code, stderr.String())
		}
		resps := decodeJSONLines(t, stdout.String())
		if len(resps) != 1 || resps[0].Error == nil || resps[0].Error.Code != -32001 {
			t.Fatalf("expected JSON-RPC -32001 error for invalid token, got: %+v", resps)
		}
		if !strings.Contains(resps[0].Error.Message, "invalid lease token") {
			t.Fatalf("unexpected error message: %q", resps[0].Error.Message)
		}
		if resps[0].Result != nil {
			t.Fatalf("expected nil result on auth failure, got: %+v", resps[0].Result)
		}
	})

	// 4. Malformed JSON line emits -32700 parse error without breaking subsequent valid calls.
	t.Run("malformed_json_recovers", func(t *testing.T) {
		in := "{not-valid-json\n" + `{"jsonrpc":"2.0","id":3,"method":"tools/list"}` + "\n"
		var stdout, stderr bytes.Buffer
		if code := cli.ExecuteWithIO([]string{"mcp-stdio", "--token", issued.Token}, strings.NewReader(in), &stdout, &stderr); code != 0 {
			t.Fatalf("mcp-stdio exit = %d, stderr=%q", code, stderr.String())
		}
		resps := decodeJSONLines(t, stdout.String())
		if len(resps) != 2 {
			t.Fatalf("got %d responses, want 2", len(resps))
		}
		if resps[0].Error == nil || resps[0].Error.Code != -32700 {
			t.Fatalf("expected -32700 parse error for bad line, got: %+v", resps[0])
		}
		if resps[1].Error != nil || resps[1].Result["ok"] != true {
			t.Fatalf("expected recovery on second request, got: %+v", resps[1])
		}
	})

	// 5. Revoked token is rejected by daemon mcp.call.
	t.Run("revoked_token_rejected", func(t *testing.T) {
		var revOut, revErr bytes.Buffer
		if code := cli.Execute([]string{"token", "revoke", issued.Token}, &revOut, &revErr); code != 0 {
			t.Fatalf("token revoke failed (%d): %s", code, revErr.String())
		}
		in := `{"jsonrpc":"2.0","id":4,"method":"tools/list"}` + "\n"
		var stdout, stderr bytes.Buffer
		if code := cli.ExecuteWithIO([]string{"mcp-stdio", "--token", issued.Token}, strings.NewReader(in), &stdout, &stderr); code != 0 {
			t.Fatalf("mcp-stdio exit = %d, stderr=%q", code, stderr.String())
		}
		resps := decodeJSONLines(t, stdout.String())
		if len(resps) != 1 || resps[0].Error == nil || resps[0].Error.Code != -32001 || !strings.Contains(resps[0].Error.Message, "revoked") {
			t.Fatalf("expected revoked token error, got: %+v", resps)
		}
	})

	// 6. Missing token exits with usage code 2.
	t.Run("missing_token_returns_2", func(t *testing.T) {
		t.Setenv("ONEAGENT_MCP_LEASE_TOKEN", "")
		var stdout, stderr bytes.Buffer
		code := cli.ExecuteWithIO([]string{"mcp-stdio"}, strings.NewReader(""), &stdout, &stderr)
		if code != 2 {
			t.Fatalf("exit code = %d, want 2", code)
		}
	})

	// 7. Approve --deny path and flag validation with TTY guard.
	t.Run("approve_deny_and_flag_validation", func(t *testing.T) {
		var reg struct {
			ID string `json:"id"`
		}
		if err := client.Call("approval.register", map[string]any{
			"thread_id": "thr_mcp_1",
			"tool_name": "shell_exec",
			"command":   "rm -rf /tmp/demo",
		}, &reg); err != nil || reg.ID == "" {
			t.Fatalf("approval.register: %v (%+v)", err, reg)
		}

		t.Setenv("ONEAGENT_TEST_TTY", "1")
		var out, errBuf bytes.Buffer
		if code := cli.Execute([]string{"approve", reg.ID, "--allow", "--deny"}, &out, &errBuf); code != 2 {
			t.Fatalf("conflicting flags exit = %d, want 2", code)
		}
		out.Reset()
		errBuf.Reset()
		if code := cli.Execute([]string{"approve", reg.ID, "--deny", "--reason", "too risky"}, &out, &errBuf); code != 0 {
			t.Fatalf("approve --deny failed (%d): %s", code, errBuf.String())
		}
		var resolved struct {
			Decision string `json:"decision"`
			Reason   string `json:"reason"`
		}
		if err := json.Unmarshal(out.Bytes(), &resolved); err != nil || resolved.Decision != "denied" || resolved.Reason != "too risky" {
			t.Fatalf("unexpected deny response: %q", out.String())
		}
	})
}

func TestInspectTraceMergesDualLogsAndHighlightsSlowSpans(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("ONEAGENT_DATA_DIR", dir)
	logsDir := filepath.Join(dir, "logs")
	if err := os.MkdirAll(logsDir, 0o700); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}

	daemonLines := strings.Join([]string{
		`{"ts_ms":1700000000200,"source":"go","layer":"ipc","trace_id":"trc_cross_001","op":"approval.resolve","dur_ms":68.42,"bytes_in":120,"bytes_out":240}`,
		`{"ts_ms":1700000000150,"source":"go","layer":"storage","trace_id":"trc_cross_001","op":"sqlite.write_tx","dur_ms":3.10}`,
	}, "\n") + "\n"
	macosLines := strings.Join([]string{
		`{"ts_ms":1700000000100,"source":"macos","layer":"macos.uds","trace_id":"trc_cross_001","op":"approval.resolve","dur_ms":72.50,"bytes_in":240,"bytes_out":120,"rss_mb":64.2}`,
		`{"ts_ms":1700000000300,"source":"macos","layer":"macos.mem","op":"memory.sample","rss_mb":65.0,"daemon_rss_mb":14.5}`,
	}, "\n") + "\n"

	if err := os.WriteFile(filepath.Join(logsDir, "daemon-debug.jsonl"), []byte(daemonLines), 0o600); err != nil {
		t.Fatalf("write daemon log: %v", err)
	}
	if err := os.WriteFile(filepath.Join(logsDir, "macos-debug.jsonl"), []byte(macosLines), 0o600); err != nil {
		t.Fatalf("write macos log: %v", err)
	}

	var out, errBuf bytes.Buffer
	code := cli.Execute([]string{"inspect", "--trace", "--slow-ms", "50", "--once"}, &out, &errBuf)
	if code != 0 {
		t.Fatalf("inspect --trace exit=%d stderr=%q", code, errBuf.String())
	}
	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 4 {
		t.Fatalf("expected 4 merged lines, got %d:\n%s", len(lines), out.String())
	}
	// Verify chronological ordering across macOS + Go logs.
	if !strings.Contains(lines[0], "macos.uds") || !strings.Contains(lines[0], "[SLOW]") {
		t.Fatalf("line[0] expected macos.uds [SLOW], got: %q", lines[0])
	}
	if !strings.Contains(lines[1], "storage") || strings.Contains(lines[1], "[SLOW]") {
		t.Fatalf("line[1] expected fast storage span, got: %q", lines[1])
	}
	if !strings.Contains(lines[2], "ipc") || !strings.Contains(lines[2], "[SLOW]") {
		t.Fatalf("line[2] expected slow ipc span, got: %q", lines[2])
	}
	if !strings.Contains(lines[3], "macos.mem") || !strings.Contains(lines[3], "daemon_rss=14.5MB") {
		t.Fatalf("line[3] expected memory sample, got: %q", lines[3])
	}
}

func TestDaemonDebugPropagatesTraceIDAcrossLayers(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "oa-dbg-*")
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	t.Cleanup(func() {
		diag.Close()
		_ = os.RemoveAll(dir)
	})
	t.Setenv("ONEAGENT_DATA_DIR", dir)

	paths, err := platform.DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths: %v", err)
	}

	var stdout, stderr syncBuffer
	done := make(chan int, 1)
	go func() {
		done <- cli.Execute([]string{"daemon", "--debug"}, &stdout, &stderr)
	}()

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
		t.Fatalf("debug daemon did not start; stderr=%q", stderr.String())
	}

	client, err := transport.DialLocal(paths.SocketPath, string(tokBytes))
	if err != nil {
		t.Fatalf("DialUnix: %v", err)
	}
	defer client.Close()

	const fixedTrace = "trc_e2e_prop_01"
	ctx := diag.ContextWithTraceID(context.Background(), fixedTrace)
	if err := client.CallContext(ctx, "settings.set", map[string]any{"key": "trace_check", "value": "ok"}, nil); err != nil {
		t.Fatalf("settings.set: %v", err)
	}
	var shut map[string]any
	_ = client.CallContext(ctx, "daemon.shutdown", nil, &shut)
	select {
	case code := <-done:
		if code != 0 {
			t.Fatalf("daemon exit=%d stderr=%q", code, stderr.String())
		}
	case <-time.After(3 * time.Second):
		t.Fatal("daemon shutdown timed out")
	}

	rawLog, err := os.ReadFile(filepath.Join(dir, "logs", "daemon-debug.jsonl"))
	if err != nil {
		t.Fatalf("read daemon-debug.jsonl: %v", err)
	}
	logStr := string(rawLog)
	if strings.Contains(logStr, string(tokBytes)) {
		t.Fatalf("daemon-debug.jsonl leaked ipc_boot_token!")
	}
	if !strings.Contains(logStr, `"trace_id":"`+fixedTrace+`"`) {
		t.Fatalf("expected trace_id %q in daemon-debug.jsonl:\n%s", fixedTrace, logStr)
	}
	if !strings.Contains(logStr, `"layer":"ipc"`) || !strings.Contains(logStr, `"layer":"storage"`) {
		t.Fatalf("expected both ipc and storage spans in daemon-debug.jsonl:\n%s", logStr)
	}
}
