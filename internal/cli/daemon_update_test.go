package cli_test

import (
	"bytes"
	"encoding/json"
	"errors"
	"runtime"
	"strings"
	"testing"
	"time"

	"oneagent/internal/cli"
	"oneagent/internal/platform"
	"oneagent/internal/transport"
	"oneagent/internal/update"
)

func TestDaemonUpdateRPCContract(t *testing.T) {
	dir := testTempDir(t, "oa-upd-*")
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
	client, _ := waitDaemonReady(paths, 5*time.Second)
	if client == nil {
		t.Fatalf("daemon did not become ready; stdout=%q stderr=%q", stdout.String(), stderr.String())
	}
	defer client.Close()

	var daemonStatus struct {
		Version      string   `json:"version"`
		Capabilities []string `json:"capabilities"`
	}
	if err := client.Call("daemon.status", nil, &daemonStatus); err != nil {
		t.Fatalf("daemon.status: %v", err)
	}
	hasUpdateCap := false
	for _, c := range daemonStatus.Capabilities {
		if c == "update" {
			hasUpdateCap = true
		}
	}
	if !hasUpdateCap {
		t.Fatalf("daemon capabilities missing update: %v", daemonStatus.Capabilities)
	}

	// update.status with no params: exact required keys, no nulls, valid values.
	var raw map[string]json.RawMessage
	if err := client.Call("update.status", nil, &raw); err != nil {
		t.Fatalf("update.status: %v", err)
	}
	wantKeys := map[string]bool{"current_version": true, "platform": true, "arch": true, "repository": true, "state": true}
	if len(raw) != len(wantKeys) {
		t.Fatalf("update.status keys = %v, want %v", raw, wantKeys)
	}
	for k, v := range raw {
		if !wantKeys[k] {
			t.Fatalf("unexpected update.status key %q", k)
		}
		if string(v) == "null" {
			t.Fatalf("update.status key %q is null", k)
		}
	}
	var st update.Status
	if err := client.Call("update.status", map[string]any{}, &st); err != nil {
		t.Fatalf("update.status with empty params: %v", err)
	}
	wantArch := runtime.GOARCH
	switch wantArch {
	case "x86_64", "x64":
		wantArch = "amd64"
	case "aarch64":
		wantArch = "arm64"
	}
	if st.State != "idle" || st.CurrentVersion != daemonStatus.Version || st.Platform != runtime.GOOS || st.Arch != wantArch || st.Repository != update.DefaultRepository {
		t.Fatalf("unexpected update.status: %+v (daemon version %q)", st, daemonStatus.Version)
	}
	if st.Check != nil || st.Download != nil || st.Staged != nil || st.LastInstall != nil || st.Error != nil {
		t.Fatalf("idle status has unexpected optional fields: %+v", st)
	}

	// cancel is a no-op when idle.
	var canceled update.Status
	if err := client.Call("update.cancel", map[string]any{}, &canceled); err != nil {
		t.Fatalf("update.cancel idle: %v", err)
	}
	if canceled.State != "idle" || canceled.Error != nil {
		t.Fatalf("unexpected update.cancel idle status: %+v", canceled)
	}

	// Precondition failures map to CodeInvalidRequest (-32600) with stable codes.
	preconditions := []struct {
		method string
		code   string
	}{
		{"update.download", update.ErrCodeNotChecked},
		{"update.install", update.ErrCodeNotStaged},
	}
	for _, tc := range preconditions {
		var out any
		err := client.Call(tc.method, map[string]any{}, &out)
		var rpcErr *transport.RPCErrorObj
		if !errors.As(err, &rpcErr) {
			t.Fatalf("%s error type = %T %v, want *RPCErrorObj", tc.method, err, err)
		}
		if rpcErr.Code != transport.CodeInvalidRequest || rpcErr.ErrorCode != tc.code {
			t.Fatalf("%s error = {%d %s %q}, want {%d %s}", tc.method, rpcErr.Code, rpcErr.ErrorCode, rpcErr.Message, transport.CodeInvalidRequest, tc.code)
		}
		if rpcErr.Message == "" || len(rpcErr.Message) > 512 {
			t.Fatalf("%s message out of bounds: %q", tc.method, rpcErr.Message)
		}
	}

	// Malformed update.check params map to CodeInvalidParams (-32602).
	var out any
	err = client.Call("update.check", 123, &out)
	var rpcErr *transport.RPCErrorObj
	if !errors.As(err, &rpcErr) {
		t.Fatalf("update.check invalid params error type = %T %v", err, err)
	}
	if rpcErr.Code != transport.CodeInvalidParams || rpcErr.ErrorCode != transport.ErrCodeInvalidParams {
		t.Fatalf("update.check invalid params = %+v", rpcErr)
	}
	if !strings.Contains(rpcErr.Message, "invalid update.check params") {
		t.Fatalf("unexpected invalid params message: %q", rpcErr.Message)
	}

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
	if bytes.Contains([]byte(stderr.String()), []byte("daemon update init error")) {
		t.Fatalf("daemon update init error in stderr: %q", stderr.String())
	}
}
