package transport

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"testing"
	"time"

	"oneagent/internal/platform"
)

// testTempRoot keeps Unix socket paths short on macOS (/tmp) while using the OS temp dir on Windows.
func testTempRoot() string {
	if runtime.GOOS == "windows" {
		return ""
	}
	return "/tmp"
}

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
	ln, err := ListenLocal(sockPath)
	if err != nil {
		t.Fatalf("ListenUnix: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	done := make(chan error, 1)
	go func() { done <- srv.Serve(ctx, ln) }()

	// 1. Wrong boot token must fail
	if _, err := DialLocal(sockPath, "wrong-token"); err == nil {
		t.Fatal("expected DialUnix with wrong token to fail")
	}

	// 2. Skipping auth.hello must fail
	rawConn, err := rawDialLocal(sockPath)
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
			cli, err := DialLocal(sockPath, tok)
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

func TestEventsSubscribePushFilterAndFullDuplex(t *testing.T) {
	dir, err := os.MkdirTemp(testTempRoot(), "oa-push-")
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	tok := "push-test-token"
	srv := NewIPCServer(tok)
	srv.Handle("trace.echo", func(ctx context.Context, params json.RawMessage) (any, *RPCErrorObj) {
		return map[string]any{"ok": true}, nil
	})
	srv.Handle("events.subscribe", func(ctx context.Context, params json.RawMessage) (any, *RPCErrorObj) {
		sub, ok := SubscriptionFromContext(ctx)
		if !ok {
			return nil, &RPCErrorObj{Code: CodeInternalError, ErrorCode: ErrCodeInternal, Message: "no sub"}
		}
		var p struct {
			ThreadID string   `json:"thread_id"`
			Topics   []string `json:"topics"`
		}
		_ = json.Unmarshal(params, &p)
		sub.SetFilter(p.ThreadID, p.Topics)
		return map[string]any{"subscribed": true}, nil
	})
	sockPath := filepath.Join(dir, "push.sock")
	ln, err := ListenLocal(sockPath)
	if err != nil {
		t.Fatalf("ListenUnix: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _ = srv.Serve(ctx, ln) }()

	cliA, err := DialLocal(sockPath, tok)
	if err != nil {
		t.Fatalf("DialUnix A: %v", err)
	}
	defer cliA.Close()
	cliB, err := DialLocal(sockPath, tok)
	if err != nil {
		t.Fatalf("DialUnix B: %v", err)
	}
	defer cliB.Close()

	evA, err := cliA.Subscribe(ctx, nil, "thr_a")
	if err != nil {
		t.Fatalf("Subscribe A: %v", err)
	}
	evB, err := cliB.Subscribe(ctx, []string{"approval.created"}, "thr_b")
	if err != nil {
		t.Fatalf("Subscribe B: %v", err)
	}

	srv.Publish(PushEvent{Event: "turn.delta", ThreadID: "thr_a", TraceID: "trace_a", Data: map[string]any{"text": "hi"}})
	srv.Publish(PushEvent{Event: "turn.delta", ThreadID: "thr_b", TraceID: "trace_b"}) // filtered out for B (topic)
	srv.Publish(PushEvent{Event: "approval.created", ThreadID: "thr_b", TraceID: "trace_b", Data: map[string]any{"id": "apr_1"}})
	srv.Publish(PushEvent{Event: "turn.delta", ThreadID: "thr_c"}) // filtered out for both

	gotA := make([]PushEvent, 0, 2)
	deadline := time.After(3 * time.Second)
	for len(gotA) < 1 {
		select {
		case ev := <-evA:
			gotA = append(gotA, ev)
		case <-deadline:
			t.Fatalf("timed out waiting for client A event")
		}
	}
	if gotA[0].Event != "turn.delta" || gotA[0].ThreadID != "thr_a" || gotA[0].TraceID != "trace_a" {
		t.Fatalf("unexpected event A: %+v", gotA[0])
	}
	if data, ok := gotA[0].Data.(map[string]any); !ok || data["text"] != "hi" {
		t.Fatalf("unexpected event A data: %#v", gotA[0].Data)
	}

	deadline = time.After(3 * time.Second)
	var gotB PushEvent
	for {
		select {
		case ev := <-evB:
			gotB = ev
			goto haveB
		case <-deadline:
			t.Fatalf("timed out waiting for client B event")
		}
	}
haveB:
	if gotB.Event != "approval.created" || gotB.ThreadID != "thr_b" {
		t.Fatalf("unexpected event B: %+v", gotB)
	}
	// Ensure no stray events were delivered to A within a short window.
	select {
	case stray := <-evA:
		t.Fatalf("client A received unexpected extra event: %+v", stray)
	case <-time.After(100 * time.Millisecond):
	}

	// Full-duplex: a normal RPC call must succeed while push writer is active.
	var out map[string]any
	if err := cliA.Call("trace.echo", map[string]any{"x": 1}, &out); err != nil {
		t.Fatalf("Call while subscribed: %v", err)
	}
	if out["ok"] != true {
		t.Fatalf("unexpected echo: %+v", out)
	}
}

func TestIPCServerConcurrentDispatchOnSingleConnection(t *testing.T) {
	dir, err := os.MkdirTemp(testTempRoot(), "oa-conc-")
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	srv := NewIPCServer("concurrent-test-token")
	started := make(chan struct{})
	release := make(chan struct{})
	srv.Handle("slow.wait", func(ctx context.Context, params json.RawMessage) (any, *RPCErrorObj) {
		select {
		case <-started:
		default:
			close(started)
		}
		select {
		case <-release:
			return map[string]any{"done": true}, nil
		case <-ctx.Done():
			return nil, &RPCErrorObj{Code: CodeInternalError, ErrorCode: ErrCodeCancelled, Message: "cancelled"}
		}
	})
	srv.Handle("ping", func(ctx context.Context, params json.RawMessage) (any, *RPCErrorObj) {
		return map[string]any{"pong": true}, nil
	})
	sockPath := filepath.Join(dir, "conc.sock")
	ln, err := ListenLocal(sockPath)
	if err != nil {
		t.Fatalf("ListenUnix: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	serveDone := make(chan error, 1)
	go func() { serveDone <- srv.Serve(ctx, ln) }()
	cli, err := DialLocal(sockPath, "concurrent-test-token")
	if err != nil {
		t.Fatalf("DialUnix: %v", err)
	}
	defer cli.Close()

	slowDone := make(chan error, 1)
	go func() {
		var out map[string]any
		slowDone <- cli.CallContext(context.Background(), "slow.wait", nil, &out)
	}()
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("slow handler did not start")
	}

	// A second request on the same connection must complete while the first is blocked.
	pingCtx, pingCancel := context.WithTimeout(context.Background(), time.Second)
	defer pingCancel()
	var pong map[string]any
	if err := cli.CallContext(pingCtx, "ping", nil, &pong); err != nil {
		t.Fatalf("ping while slow request blocked: %v", err)
	}
	if pong["pong"] != true {
		t.Fatalf("unexpected ping result: %+v", pong)
	}
	close(release)
	if err := <-slowDone; err != nil {
		t.Fatalf("slow request after release: %v", err)
	}
	cancel()
	if err := <-serveDone; err != nil {
		t.Fatalf("Serve exit: %v", err)
	}
}
