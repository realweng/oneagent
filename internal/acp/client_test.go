package acp

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"sync/atomic"
	"testing"
	"time"
)

func TestInitializeWithAuthMethodsAndPermissionCallback(t *testing.T) {
	// Create in-memory bidirectional pipes simulating an ACP v1 server.
	c2sR, c2sW := io.Pipe()
	s2cR, s2cW := io.Pipe()
	defer c2sR.Close()
	defer s2cW.Close()

	var gotUpdate atomic.Int32
	var gotPerm atomic.Int32

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	// Fake ACP server goroutine
	go func() {
		sc := bufio.NewScanner(c2sR)
		enc := json.NewEncoder(s2cW)
		for sc.Scan() {
			var req RPCMessage
			if err := json.Unmarshal(sc.Bytes(), &req); err != nil {
				continue
			}
			switch req.Method {
			case "initialize":
				// Intentionally return non-empty authMethods like kimi acp v2.11.1
				_ = enc.Encode(map[string]any{
					"jsonrpc": "2.0",
					"id":      req.ID,
					"result": map[string]any{
						"protocolVersion": 1,
						"authMethods":     []map[string]any{{"id": "login", "type": "terminal"}},
					},
				})
			case "session/new":
				_ = enc.Encode(map[string]any{
					"jsonrpc": "2.0",
					"id":      req.ID,
					"result":  map[string]any{"sessionId": "session_test_123"},
				})
				// Emit session/update notification
				_ = enc.Encode(map[string]any{
					"jsonrpc": "2.0",
					"method":  "session/update",
					"params":  map[string]any{"sessionId": "session_test_123", "update": map[string]any{"sessionUpdate": "available_commands_update"}},
				})
				// Emit incoming session/request_permission request
				_ = enc.Encode(map[string]any{
					"jsonrpc": "2.0",
					"id":      "perm_1",
					"method":  "session/request_permission",
					"params":  map[string]any{"toolName": "Bash", "command": "go test"},
				})
			}
		}
	}()

	cli := NewFromPipes(
		ctx,
		c2sW,
		s2cR,
		func(params json.RawMessage) { gotUpdate.Add(1) },
		func(ctx context.Context, params json.RawMessage) (any, *RPCError) {
			gotPerm.Add(1)
			return map[string]any{"outcome": map[string]any{"outcome": "selected", "optionId": "allow_once"}}, nil
		},
	)
	defer cli.Close()

	initRes, err := cli.Initialize(ctx)
	if err != nil {
		t.Fatalf("Initialize failed: %v", err)
	}
	if initRes.ProtocolVersion != 1 || len(initRes.AuthMethods) == 0 {
		t.Fatalf("unexpected initRes: %+v", initRes)
	}

	sessRes, err := cli.NewSession(ctx, "/tmp", nil)
	if err != nil {
		t.Fatalf("NewSession failed: %v", err)
	}
	if sessRes.SessionID != "session_test_123" {
		t.Fatalf("got sessionId %q, want session_test_123", sessRes.SessionID)
	}

	// Wait briefly for async notification & permission callback
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if gotUpdate.Load() >= 1 && gotPerm.Load() >= 1 {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if gotUpdate.Load() < 1 || gotPerm.Load() < 1 {
		t.Fatalf("expected update and permission callback, got update=%d perm=%d", gotUpdate.Load(), gotPerm.Load())
	}
}

func FuzzParseAcpLine(f *testing.F) {
	f.Add([]byte(`{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}`))
	f.Add([]byte(`{"jsonrpc":"1.0"}`))
	f.Add([]byte(`not-json`))
	f.Fuzz(func(t *testing.T, data []byte) {
		_, _ = ParseLine(data)
	})
}
