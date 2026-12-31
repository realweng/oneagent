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

	"oneagent/internal/orchestrator"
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
	approvals := orchestrator.NewApprovalEngine()
	leases := orchestrator.NewLeaseStore()

	var wsMu sync.Mutex
	wsSessions := make(map[string]wsSession)

	srv.Handle("daemon.status", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		return map[string]any{
			"version":            Version,
			"data_dir":           paths.DataDir,
			"socket_path":        paths.SocketPath,
			"interrupted_turns":  rec.InterruptedTurns,
			"cancelled_approval": rec.CancelledApproval,
			"pending_approvals":  len(approvals.ListPending()),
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

	srv.Handle("approval.register", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID   string `json:"thread_id"`
			TurnID     string `json:"turn_id"`
			ToolName   string `json:"tool_name"`
			TargetPath string `json:"target_path"`
			Command    string `json:"command"`
			RiskLevel  string `json:"risk_level"`
			TTLSeconds int    `json:"ttl_seconds"`
		}
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, &transport.RPCErrorObj{Code: transport.CodeInvalidParams, Message: err.Error()}
		}
		ttl := time.Duration(p.TTLSeconds) * time.Second
		reg := approvals.Register(orchestrator.ApprovalRecord{
			ThreadID:   p.ThreadID,
			TurnID:     p.TurnID,
			ToolName:   p.ToolName,
			TargetPath: p.TargetPath,
			Command:    p.Command,
			RiskLevel:  p.RiskLevel,
		}, ttl)
		return reg, nil
	})

	srv.Handle("approval.list", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		return map[string]any{"pending": approvals.ListPending()}, nil
	})

	srv.Handle("approval.resolve", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ApprovalID string `json:"approval_id"`
			Allow      bool   `json:"allow"`
			Actor      string `json:"actor"`
			Reason     string `json:"reason"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.ApprovalID == "" {
			return nil, &transport.RPCErrorObj{Code: transport.CodeInvalidParams, Message: "approval_id is required"}
		}
		res, err := approvals.Resolve(p.ApprovalID, p.Allow, p.Actor, p.Reason)
		if err != nil {
			return nil, &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, Message: err.Error()}
		}
		return res, nil
	})

	srv.Handle("token.issue", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID   string `json:"thread_id"`
			Scope      string `json:"scope"`
			TTLSeconds int    `json:"ttl_seconds"`
		}
		_ = json.Unmarshal(params, &p)
		l, err := leases.Issue(p.ThreadID, p.Scope, time.Duration(p.TTLSeconds)*time.Second)
		if err != nil {
			return nil, &transport.RPCErrorObj{Code: transport.CodeInternalError, Message: err.Error()}
		}
		return l, nil
	})

	srv.Handle("token.validate", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			Token string `json:"token"`
		}
		_ = json.Unmarshal(params, &p)
		l, err := leases.Validate(p.Token)
		if err != nil {
			return nil, &transport.RPCErrorObj{Code: transport.CodeUnauthenticated, Message: err.Error()}
		}
		return l, nil
	})

	srv.Handle("token.revoke", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			Token string `json:"token"`
		}
		_ = json.Unmarshal(params, &p)
		return map[string]any{"revoked": leases.Revoke(p.Token)}, nil
	})

	srv.Handle("mcp.call", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			LeaseToken string          `json:"lease_token"`
			Method     string          `json:"method"`
			Params     json.RawMessage `json:"params"`
		}
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, &transport.RPCErrorObj{Code: transport.CodeInvalidParams, Message: err.Error()}
		}
		lease, err := leases.Validate(p.LeaseToken)
		if err != nil {
			return nil, &transport.RPCErrorObj{Code: transport.CodeUnauthenticated, Message: err.Error()}
		}
		return map[string]any{
			"ok":        true,
			"thread_id": lease.ThreadID,
			"scope":     lease.Scope,
			"method":    p.Method,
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
