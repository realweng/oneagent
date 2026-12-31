package transport

import (
	"context"
	"encoding/json"
	"net"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"oneagent/internal/platform"
)

func TestIPCServerAuthAndConcurrency(t *testing.T) {
	dir := t.TempDir()
	paths := platform.PathsFromRoot(dir)
	tok, err := platform.WriteBootToken(paths.BootTokenPath)
	if err != nil {
		t.Fatalf("WriteBootToken: %v", err)
	}

	srv := NewIPCServer(tok)
	srv.Handle("daemon.status", func(ctx context.Context, params json.RawMessage) (any, *RPCErrorObj) {
		return map[string]any{"status": "ok", "version": "0.1.0-test"}, nil
	})

	// Use short socket path under /tmp to stay well below macOS 104-byte sun_path limit.
	sockPath := filepath.Join(dir, "d.sock")
	ln, err := ListenUnix(sockPath)
	if err != nil {
		t.Fatalf("ListenUnix: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	done := make(chan error, 1)
	go func() { done <- srv.Serve(ctx, ln) }()

	// 1. Wrong boot token must fail
	if _, err := DialUnix(sockPath, "wrong-token"); err == nil {
		t.Fatal("expected DialUnix with wrong token to fail")
	}

	// 2. Skipping auth.hello must fail
	rawConn, err := net.DialTimeout("unix", sockPath, time.Second)
	if err != nil {
		t.Fatalf("raw dial: %v", err)
	}
	_ = WriteFrame(rawConn, []byte(`{"jsonrpc":"2.0","id":1,"method":"daemon.status"}`))
	respBytes, err := ReadFrame(rawConn)
	_ = rawConn.Close()
	if err != nil {
		t.Fatalf("expected error frame before close, got %v", err)
	}
	var errResp RPCResponse
	if err := json.Unmarshal(respBytes, &errResp); err != nil || errResp.Error == nil || errResp.Error.Code != CodeUnauthenticated || errResp.Error.ErrorCode != ErrCodeUnauthenticated {
		t.Fatalf("expected CodeUnauthenticated/ERR_UNAUTHENTICATED, got %s", string(respBytes))
	}

	// 3. Concurrent authenticated clients must succeed under -race
	var wg sync.WaitGroup
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			cli, err := DialUnix(sockPath, tok)
			if err != nil {
				t.Errorf("DialUnix: %v", err)
				return
			}
			defer cli.Close()
			var res map[string]string
			if err := cli.Call("daemon.status", nil, &res); err != nil {
				t.Errorf("Call daemon.status: %v", err)
				return
			}
			if res["status"] != "ok" {
				t.Errorf("unexpected status: %+v", res)
			}
		}()
	}
	wg.Wait()

	cancel()
	if err := <-done; err != nil {
		t.Fatalf("Serve exit error: %v", err)
	}
}
