package cli

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"oneagent/internal/platform"
	"oneagent/internal/storage"
	"oneagent/internal/transport"
)

type wsSession struct {
	ClientInstanceID string
	ExpiresAt        time.Time
}

func runDaemon(args []string, stdout, stderr io.Writer) int {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	paths, err := platform.DefaultRuntimePaths()
	if err != nil {
		fmt.Fprintf(stderr, "daemon paths error: %v\n", err)
		return 1
	}
	store, err := storage.Open(ctx, paths.DataDir)
	if err != nil {
		fmt.Fprintf(stderr, "daemon storage open error: %v\n", err)
		return 1
	}
	defer store.Close()

	rec, err := store.RecoverAfterRestart(ctx)
	if err != nil {
		fmt.Fprintf(stderr, "daemon recovery error: %v\n", err)
		return 1
	}

	bootToken, err := platform.WriteBootToken(paths.BootTokenPath)
	if err != nil {
		fmt.Fprintf(stderr, "daemon boot token error: %v\n", err)
		return 1
	}

	srv := transport.NewIPCServer(bootToken)
	var wsMu sync.Mutex
	wsSessions := make(map[string]wsSession)

	srv.Handle("daemon.status", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		return map[string]any{
			"version":            Version,
			"data_dir":           paths.DataDir,
			"socket_path":        paths.SocketPath,
			"interrupted_turns":  rec.InterruptedTurns,
			"cancelled_approval": rec.CancelledApproval,
		}, nil
	})

	srv.Handle("ws.mint_session", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ClientInstanceID string `json:"client_instance_id"`
		}
		_ = json.Unmarshal(params, &p)
		var raw [24]byte
		_, _ = rand.Read(raw[:])
		tok := hex.EncodeToString(raw[:])
		exp := time.Now().Add(15 * time.Second)

		wsMu.Lock()
		wsSessions[tok] = wsSession{ClientInstanceID: p.ClientInstanceID, ExpiresAt: exp}
		wsMu.Unlock()

		return map[string]any{
			"rpc_ws_path":      "/ws/rpc",
			"pty_ws_base_path": "/ws/pty",
			"ws_token":         tok,
			"expires_at_ms":    exp.UnixMilli(),
		}, nil
	})

	srv.Handle("daemon.shutdown", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		go func() {
			time.Sleep(50 * time.Millisecond)
			stop()
		}()
		return map[string]any{"stopping": true}, nil
	})

	ln, err := transport.ListenUnix(paths.SocketPath)
	if err != nil {
		fmt.Fprintf(stderr, "daemon listen error: %v\n", err)
		return 1
	}
	fmt.Fprintf(stdout, "oneagent daemon %s listening on %s (recovered turns=%d approvals=%d)\n",
		Version, paths.SocketPath, rec.InterruptedTurns, rec.CancelledApproval)

	if err := srv.Serve(ctx, ln); err != nil {
		fmt.Fprintf(stderr, "daemon serve error: %v\n", err)
		return 1
	}
	return 0
}
