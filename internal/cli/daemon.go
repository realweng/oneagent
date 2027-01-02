package cli

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"

	"oneagent/internal/diag"
	"oneagent/internal/orchestrator"
	"oneagent/internal/platform"
	"oneagent/internal/storage"
	"oneagent/internal/transport"
	"oneagent/internal/update"
)

func invalidParams(msg string) *transport.RPCErrorObj {
	return &transport.RPCErrorObj{Code: transport.CodeInvalidParams, ErrorCode: transport.ErrCodeInvalidParams, Message: msg}
}

func internalError(err error) *transport.RPCErrorObj {
	return &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: transport.ErrCodeInternal, Message: err.Error()}
}

func runDaemon(args []string, stdout, stderr io.Writer) int {
	debugFlag := false
	for _, a := range args {
		if a == "--debug" || a == "-debug" {
			debugFlag = true
		}
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	paths, err := platform.DefaultRuntimePaths()
	if err != nil {
		fmt.Fprintf(stderr, "daemon paths error: %v\n", err)
		return 1
	}

	// Single-instance guard: acquire the per-login-session exclusive lock before
	// touching the socket or boot token. A duplicate daemon must never delete the
	// live socket or overwrite ipc_boot_token.
	instanceLock, err := platform.AcquireInstanceLock(paths.LockPath)
	if err != nil {
		if errors.Is(err, platform.ErrAlreadyLocked) {
			healthy, livePID := probeExistingDaemon(paths)
			pid := livePID
			if pid == 0 {
				pid = platform.ReadLockPID(paths.LockPath)
			}
			errPayload := map[string]any{
				"error_code":    transport.ErrCodeDaemonAlreadyRunning,
				"message":       "another oneagent daemon is already running for this user session",
				"healthy":       healthy,
				"lock_path":     paths.LockPath,
				"session_scope": paths.SessionScope,
			}
			if pid > 0 {
				errPayload["pid"] = pid
			}
			encoded, _ := json.Marshal(errPayload)
			fmt.Fprintln(stderr, string(encoded))
			fmt.Fprintf(stderr, "error [%s]: %s\n", transport.ErrCodeDaemonAlreadyRunning, errPayload["message"])
			return 1
		}
		fmt.Fprintf(stderr, "daemon lock error: %v\n", err)
		return 1
	}
	defer instanceLock.Release()

	if err := diag.Configure(diag.Config{
		Enabled: debugFlag || diag.EnvEnabled(),
		DataDir: paths.DataDir,
		Stderr:  stderr,
	}); err != nil {
		fmt.Fprintf(stderr, "daemon diag init error: %v\n", err)
		return 1
	}
	defer diag.Close()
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

	adapterRoot := strings.TrimSpace(os.Getenv("ONEAGENT_ADAPTERS_DIR"))
	if adapterRoot == "" {
		if home, herr := os.UserHomeDir(); herr == nil {
			adapterRoot = filepath.Join(home, ".oneagent", "adapters")
		}
	}
	selfExe, _ := os.Executable()
	sessions := orchestrator.NewSessionManager(store, approvals, orchestrator.SessionManagerOptions{
		DataDir:        paths.DataDir,
		SelfExecutable: selfExe,
		AdapterLoader:  orchestrator.NewAdapterLoader(adapterRoot),
		SkillVerifier:  orchestrator.VerifySkillsInWorkspace,
		OnEvent: func(ev orchestrator.OutboundEvent) {
			srv.Publish(transport.PushEvent{
				Event:    ev.Event,
				ThreadID: ev.ThreadID,
				TraceID:  ev.TraceID,
				Seq:      ev.Seq,
				Data:     ev.Data,
			})
		},
	})
	defer sessions.Close()

	sshBridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{
		Approvals: approvals,
		OnEvent: func(ev orchestrator.OutboundEvent) {
			srv.Publish(transport.PushEvent{
				Event:    ev.Event,
				ThreadID: ev.ThreadID,
				TraceID:  ev.TraceID,
				Data:     ev.Data,
			})
		},
	})

	updateRepo, validRepo := update.RepositoryFromEnv(os.Getenv("ONEAGENT_UPDATE_REPO"))
	if !validRepo {
		fmt.Fprintln(stderr, "daemon update: ignoring invalid ONEAGENT_UPDATE_REPO")
	}
	updateSvc, err := update.NewService(update.Options{
		CurrentVersion: Version,
		Repository:     updateRepo,
		DataDir:        paths.DataDir,
		CacheDir:       update.DefaultCacheDir(runtime.GOOS, paths.DataDir),
		OnState: func(st update.Status) {
			srv.Publish(transport.PushEvent{
				Event: "update.state",
				Data:  st,
			})
		},
	})
	if err != nil {
		fmt.Fprintf(stderr, "daemon update init error: %v\n", err)
		return 1
	}
	defer updateSvc.Close()

	srv.Handle("daemon.status", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		activeTurns := 0
		if threads, lerr := sessions.ListThreads(ctx, "", true); lerr == nil {
			for _, t := range threads {
				if t.Status == "running" || t.Status == "approval_pending" {
					activeTurns++
				}
			}
		}
		return map[string]any{
			"version":            Version,
			"pid":                os.Getpid(),
			"data_dir":           paths.DataDir,
			"socket_path":        paths.SocketPath,
			"session_scope":      paths.SessionScope,
			"interrupted_turns":  rec.InterruptedTurns,
			"cancelled_approval": rec.CancelledApproval,
			"pending_approvals":  len(approvals.ListPending()),
			"active_turns":       activeTurns,
			"debug":              diag.Enabled(),
			"capabilities":       []string{"events.push", "events.replay", "sessions", "git.diff", "worktree.list", "worktree.merge", "worktree.remove", "comment.add", "comment.list", "comment.delete", "comment.assemble_prompt", "skill.status", "skill.lock", "skill.verify", "ssh.call", "driver.list", "driver.capabilities", "thread.update_config", "thread.compact", "thread.handoff", "subagent.spawn", "subagent.list", "subagent.cancel", "subagent.collect", "checkpoint.list", "checkpoint.diff", "checkpoint.restore", "context.usage", "driver.quota_errors", "update"},
		}, nil
	})

	srv.Handle("driver.list", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			WorkspacePath string `json:"workspace_path"`
		}
		_ = json.Unmarshal(params, &p)
		resolver := sessions.EnvResolver()
		if resolver == nil {
			resolver = orchestrator.DefaultEnvResolver()
		}
		labels := map[string]string{
			"claude": "Claude Code",
			"codex":  "Codex",
			"kimi":   "Kimi CLI",
		}
		order := []string{"claude", "codex", "kimi"}
		drivers := make([]map[string]any, 0, len(order))
		for _, id := range order {
			spec, derr := sessions.ResolveDriver(ctx, id, p.WorkspacePath)
			status := "ready"
			adapter := "internal adapter"
			source := spec.Source
			detail := ""
			resolvedPath := ""
			cliVersion := ""
			probeVersion := false
			if derr == nil && spec.Source == "builtin-adapter" && id != "kimi" {
				if found, lerr := resolver.LookPath(id); lerr != nil {
					derr = fmt.Errorf("%w: %s binary not found in resolved PATH (install %s CLI)", orchestrator.ErrDriverUnavailable, id, id)
				} else {
					resolvedPath = found
					probeVersion = true
				}
			} else if derr == nil && id == "kimi" {
				resolvedPath = spec.Command
				probeVersion = true
			} else if derr == nil {
				resolvedPath = spec.Command
			}
			if derr != nil {
				status = "unavailable"
				source = ""
				resolvedPath = ""
				if id == "kimi" {
					adapter = "native ACP v1"
				} else {
					adapter = "internal adapter"
				}
				detail = derr.Error()
			} else if spec.Source == "native" {
				adapter = "native ACP v1"
			} else if spec.Source == "hotpatch" {
				adapter = "hotpatch adapter"
			}
			if probeVersion && resolvedPath != "" {
				vctx, cancel := context.WithTimeout(ctx, 2*time.Second)
				if v, verr := resolver.Version(vctx, resolvedPath); verr == nil {
					cliVersion = v
				}
				cancel()
			}
			caps := sessions.DriverCapabilities(ctx, id, p.WorkspacePath)
			caps.Available = derr == nil && caps.Available
			drivers = append(drivers, map[string]any{
				"driver_id":                        id,
				"label":                            labels[id],
				"adapter":                          adapter,
				"source":                           source,
				"status":                           status,
				"protocol":                         "ACP v1",
				"policy":                           "Enforced by OneAgent",
				"supports_permission_interception": derr == nil && spec.SupportsPermissionInterception,
				"supports_mcp_injection":           derr == nil && spec.SupportsMCPInjection,
				"detail":                           detail,
				"executable_path":                  resolvedPath,
				"cli_version":                      cliVersion,
				"capabilities":                     caps,
			})
		}
		return map[string]any{"drivers": drivers}, nil
	})

	srv.Handle("driver.capabilities", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			DriverID      string `json:"driver_id"`
			WorkspacePath string `json:"workspace_path"`
		}
		if len(params) > 0 {
			if err := json.Unmarshal(params, &p); err != nil {
				return nil, invalidParams(err.Error())
			}
		}
		p.DriverID = strings.ToLower(strings.TrimSpace(p.DriverID))
		if p.DriverID == "" {
			return nil, invalidParams("driver_id is required")
		}
		caps := sessions.DriverCapabilities(ctx, p.DriverID, p.WorkspacePath)
		return caps, nil
	})

	// ---- Event subscription ----

	srv.Handle("events.subscribe", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		sub, ok := transport.SubscriptionFromContext(ctx)
		if !ok {
			return nil, &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: transport.ErrCodeInternal, Message: "connection subscription unavailable"}
		}
		var p struct {
			ThreadID string   `json:"thread_id"`
			Topics   []string `json:"topics"`
		}
		if len(params) > 0 {
			_ = json.Unmarshal(params, &p)
		}
		sub.SetFilter(p.ThreadID, p.Topics)
		if p.Topics == nil {
			p.Topics = []string{}
		}
		return map[string]any{
			"subscribed": true,
			"thread_id":  p.ThreadID,
			"topics":     p.Topics,
		}, nil
	})

	srv.Handle("events.replay", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID string `json:"thread_id"`
			AfterSeq uint64 `json:"after_seq"`
			Limit    int    `json:"limit"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.ThreadID == "" {
			return nil, invalidParams("thread_id is required")
		}
		if p.Limit <= 0 || p.Limit > 2000 {
			p.Limit = 500
		}
		recs, hasMore, err := store.Events().ReadAfter(p.ThreadID, p.AfterSeq, p.Limit)
		if err != nil {
			return nil, mapSessionError(err)
		}
		if recs == nil {
			recs = []storage.EventRecord{}
		}
		return map[string]any{"events": recs, "has_more": hasMore}, nil
	})

	// ---- Workspaces / Threads / Turns ----

	srv.Handle("workspace.list", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		list, err := sessions.ListWorkspaces(ctx)
		if err != nil {
			return nil, internalError(err)
		}
		return map[string]any{"workspaces": list}, nil
	})

	srv.Handle("workspace.add", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			Name     string `json:"name"`
			RootPath string `json:"root_path"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.RootPath == "" {
			return nil, invalidParams("root_path is required")
		}
		ws, err := sessions.AddWorkspace(ctx, p.Name, p.RootPath)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return ws, nil
	})

	srv.Handle("thread.list", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ProjectID       string `json:"project_id"`
			IncludeArchived bool   `json:"include_archived"`
		}
		if len(params) > 0 {
			_ = json.Unmarshal(params, &p)
		}
		list, err := sessions.ListThreads(ctx, p.ProjectID, p.IncludeArchived)
		if err != nil {
			return nil, internalError(err)
		}
		return map[string]any{"threads": list}, nil
	})

	srv.Handle("thread.create", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p orchestrator.CreateThreadRequest
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		thr, err := sessions.CreateThread(ctx, p)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return thr, nil
	})

	srv.Handle("thread.archive", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID string `json:"thread_id"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.ThreadID == "" {
			return nil, invalidParams("thread_id is required")
		}
		thr, err := sessions.ArchiveThread(ctx, p.ThreadID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return thr, nil
	})

	srv.Handle("thread.update_config", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p orchestrator.UpdateThreadConfigRequest
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		thr, err := sessions.UpdateThreadConfig(ctx, p)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return thr, nil
	})

	srv.Handle("thread.compact", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p orchestrator.CompactThreadRequest
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		res, err := sessions.CompactThread(ctx, p)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return res, nil
	})

	srv.Handle("thread.handoff", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p orchestrator.ThreadHandoffRequest
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		res, err := sessions.HandoffThread(ctx, p)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return res, nil
	})

	srv.Handle("subagent.spawn", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p orchestrator.SpawnSubagentRequest
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		res, err := sessions.SpawnSubagent(ctx, p)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return res, nil
	})

	srv.Handle("subagent.list", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p orchestrator.ListSubagentsRequest
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		res, err := sessions.ListSubagents(ctx, p)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return res, nil
	})

	srv.Handle("subagent.cancel", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p orchestrator.SubagentRequest
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		res, err := sessions.CancelSubagent(ctx, p)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return res, nil
	})

	srv.Handle("subagent.collect", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p orchestrator.SubagentRequest
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		res, err := sessions.CollectSubagent(ctx, p)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return res, nil
	})

	srv.Handle("checkpoint.list", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID string `json:"thread_id"`
		}
		if err := json.Unmarshal(params, &p); err != nil || strings.TrimSpace(p.ThreadID) == "" {
			return nil, invalidParams("thread_id is required")
		}
		list, err := sessions.ListTurnCheckpoints(ctx, p.ThreadID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		if list == nil {
			list = []orchestrator.TurnCheckpoint{}
		}
		return map[string]any{"thread_id": p.ThreadID, "checkpoints": list}, nil
	})

	srv.Handle("checkpoint.diff", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID     string `json:"thread_id"`
			CheckpointID string `json:"checkpoint_id"`
			TurnID       string `json:"turn_id"`
		}
		if err := json.Unmarshal(params, &p); err != nil || strings.TrimSpace(p.ThreadID) == "" {
			return nil, invalidParams("thread_id is required")
		}
		diff, err := sessions.TurnCheckpointDiff(ctx, p.ThreadID, p.CheckpointID, p.TurnID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return map[string]any{"thread_id": p.ThreadID, "checkpoint_id": p.CheckpointID, "turn_id": p.TurnID, "diff": diff}, nil
	})

	srv.Handle("checkpoint.restore", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID     string `json:"thread_id"`
			CheckpointID string `json:"checkpoint_id"`
			TurnID       string `json:"turn_id"`
		}
		if err := json.Unmarshal(params, &p); err != nil || strings.TrimSpace(p.ThreadID) == "" {
			return nil, invalidParams("thread_id is required")
		}
		cp, err := sessions.RestoreTurnCheckpoint(ctx, p.ThreadID, p.CheckpointID, p.TurnID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return map[string]any{"thread_id": p.ThreadID, "checkpoint": cp, "restored": true}, nil
	})

	srv.Handle("turn.start", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p orchestrator.StartTurnRequest
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		res, err := sessions.StartTurn(ctx, p)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return res, nil
	})

	srv.Handle("turn.cancel", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID string `json:"thread_id"`
			TurnID   string `json:"turn_id"`
		}
		if err := json.Unmarshal(params, &p); err != nil || (p.ThreadID == "" && p.TurnID == "") {
			return nil, invalidParams("thread_id or turn_id is required")
		}
		turn, err := sessions.CancelTurn(ctx, p.ThreadID, p.TurnID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return map[string]any{"cancelled": true, "turn": turn}, nil
	})

	srv.Handle("git.diff", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID string `json:"thread_id"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.ThreadID == "" {
			return nil, invalidParams("thread_id is required")
		}
		diff, err := sessions.GetGitDiff(ctx, p.ThreadID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return diff, nil
	})

	// ---- Worktrees ----

	srv.Handle("worktree.list", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			WorkspaceID string `json:"workspace_id"`
			RepoPath    string `json:"repo_path"`
		}
		if len(params) > 0 {
			if err := json.Unmarshal(params, &p); err != nil {
				return nil, invalidParams("invalid worktree.list params")
			}
		}
		res, err := sessions.ListWorktrees(ctx, p.WorkspaceID, p.RepoPath)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return res, nil
	})

	srv.Handle("worktree.merge", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID     string `json:"thread_id"`
			TargetBranch string `json:"target_branch"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.ThreadID == "" {
			return nil, invalidParams("thread_id is required")
		}
		res, err := sessions.MergeWorktree(ctx, p.ThreadID, p.TargetBranch)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return res, nil
	})

	srv.Handle("worktree.remove", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID string `json:"thread_id"`
			Force    bool   `json:"force"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.ThreadID == "" {
			return nil, invalidParams("thread_id is required")
		}
		if err := sessions.RemoveThreadWorktree(ctx, p.ThreadID, p.Force); err != nil {
			return nil, mapSessionError(err)
		}
		return map[string]any{"removed": true, "thread_id": p.ThreadID}, nil
	})

	// ---- Diff review comments ----

	srv.Handle("comment.add", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID   string `json:"thread_id"`
			FilePath   string `json:"file_path"`
			LineNumber int    `json:"line_number"`
			Author     string `json:"author"`
			Body       string `json:"body"`
		}
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams(err.Error())
		}
		c, err := sessions.AddDiffComment(ctx, p.ThreadID, p.FilePath, p.LineNumber, p.Author, p.Body)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return c, nil
	})

	srv.Handle("comment.list", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID string `json:"thread_id"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.ThreadID == "" {
			return nil, invalidParams("thread_id is required")
		}
		list, err := sessions.ListDiffComments(ctx, p.ThreadID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return map[string]any{"comments": list}, nil
	})

	srv.Handle("comment.delete", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			CommentID string `json:"comment_id"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.CommentID == "" {
			return nil, invalidParams("comment_id is required")
		}
		if err := sessions.DeleteDiffComment(ctx, p.CommentID); err != nil {
			return nil, mapSessionError(err)
		}
		return map[string]any{"deleted": true, "comment_id": p.CommentID}, nil
	})

	srv.Handle("comment.assemble_prompt", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID string `json:"thread_id"`
			Locale   string `json:"locale"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.ThreadID == "" {
			return nil, invalidParams("thread_id is required")
		}
		prompt, count, err := sessions.AssembleFixPrompt(ctx, p.ThreadID, p.Locale)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return map[string]any{"prompt": prompt, "comment_count": count}, nil
	})

	// ---- Skill pinning (skills.lock.json) ----

	resolveSkillWorkspace := func(ctx context.Context, workspacePath, threadID, workspaceID string) (string, error) {
		if strings.TrimSpace(workspacePath) != "" {
			return strings.TrimSpace(workspacePath), nil
		}
		if strings.TrimSpace(threadID) != "" {
			thr, err := sessions.GetThread(ctx, threadID)
			if err != nil {
				return "", err
			}
			return thr.WorkspacePath, nil
		}
		if strings.TrimSpace(workspaceID) != "" {
			list, err := sessions.ListWorkspaces(ctx)
			if err != nil {
				return "", err
			}
			for _, ws := range list {
				if ws.ID == workspaceID {
					return ws.RootPath, nil
				}
			}
			return "", fmt.Errorf("%w: %q", orchestrator.ErrWorkspaceNotFound, workspaceID)
		}
		return "", fmt.Errorf("%w: workspace_path is required", orchestrator.ErrInvalidParams)
	}

	srv.Handle("skill.status", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			WorkspacePath string `json:"workspace_path"`
			ThreadID      string `json:"thread_id"`
			WorkspaceID   string `json:"workspace_id"`
			LockPath      string `json:"lock_path"`
		}
		if len(params) > 0 {
			if err := json.Unmarshal(params, &p); err != nil {
				return nil, invalidParams("invalid skill.status params")
			}
		}
		wsPath, err := resolveSkillWorkspace(ctx, p.WorkspacePath, p.ThreadID, p.WorkspaceID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return orchestrator.SkillLockStatusWithLock(ctx, wsPath, p.LockPath), nil
	})

	srv.Handle("skill.lock", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			WorkspacePath string `json:"workspace_path"`
			ThreadID      string `json:"thread_id"`
			WorkspaceID   string `json:"workspace_id"`
			SkillsDir     string `json:"skills_dir"`
			LockPath      string `json:"lock_path"`
		}
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams("invalid skill.lock params")
		}
		wsPath, err := resolveSkillWorkspace(ctx, p.WorkspacePath, p.ThreadID, p.WorkspaceID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		lock, err := orchestrator.WriteSkillLock(wsPath, p.SkillsDir, p.LockPath)
		if err != nil {
			return nil, mapSessionError(err)
		}
		return map[string]any{
			"lock":   lock,
			"status": orchestrator.SkillLockStatusWithLock(ctx, wsPath, p.LockPath),
		}, nil
	})

	srv.Handle("skill.verify", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			WorkspacePath string `json:"workspace_path"`
			ThreadID      string `json:"thread_id"`
			WorkspaceID   string `json:"workspace_id"`
			LockPath      string `json:"lock_path"`
		}
		if err := json.Unmarshal(params, &p); err != nil {
			return nil, invalidParams("invalid skill.verify params")
		}
		wsPath, err := resolveSkillWorkspace(ctx, p.WorkspacePath, p.ThreadID, p.WorkspaceID)
		if err != nil {
			return nil, mapSessionError(err)
		}
		if err := orchestrator.VerifySkillLock(ctx, wsPath, p.LockPath); err != nil {
			return nil, mapSessionError(err)
		}
		return orchestrator.SkillLockStatusWithLock(ctx, wsPath, p.LockPath), nil
	})

	// ---- SSH Remote MCP Bridge ----

	srv.Handle("ssh.call", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var req orchestrator.SSHBridgeRequest
		if err := json.Unmarshal(params, &req); err != nil {
			return nil, invalidParams("invalid ssh.call params")
		}
		resp, err := sshBridge.Call(ctx, req)
		if err != nil {
			return nil, mapSSHBridgeError(err)
		}
		return resp, nil
	})

	// ---- Approvals ----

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
			return nil, invalidParams(err.Error())
		}
		ttl := time.Duration(p.TTLSeconds) * time.Second
		reg := approvals.RegisterEphemeralContext(ctx, orchestrator.ApprovalRecord{
			ThreadID:   p.ThreadID,
			TurnID:     p.TurnID,
			ToolName:   p.ToolName,
			TargetPath: p.TargetPath,
			Command:    p.Command,
			RiskLevel:  p.RiskLevel,
		}, ttl)
		srv.Publish(transport.PushEvent{
			Event:    orchestrator.EventApprovalCreated,
			ThreadID: reg.ThreadID,
			TraceID:  diag.TraceIDFromContext(ctx),
			Data:     reg,
		})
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
			return nil, invalidParams("approval_id is required")
		}
		res, err := approvals.ResolveContext(ctx, p.ApprovalID, p.Allow, p.Actor, p.Reason)
		if err != nil {
			return nil, mapApprovalRPCError(err)
		}
		sessions.SyncApprovalResolution(ctx, res)
		srv.Publish(transport.PushEvent{
			Event:    orchestrator.EventApprovalResolved,
			ThreadID: res.ThreadID,
			TraceID:  diag.TraceIDFromContext(ctx),
			Data:     res,
		})
		return res, nil
	})

	// ---- Capability leases & MCP ----

	srv.Handle("token.issue", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			ThreadID   string `json:"thread_id"`
			Scope      string `json:"scope"`
			TTLSeconds int    `json:"ttl_seconds"`
		}
		_ = json.Unmarshal(params, &p)
		l, err := leases.Issue(p.ThreadID, p.Scope, time.Duration(p.TTLSeconds)*time.Second)
		if err != nil {
			return nil, internalError(err)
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
			return nil, mapLeaseRPCError(err)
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
			return nil, invalidParams(err.Error())
		}
		lease, err := leases.Validate(p.LeaseToken)
		if err != nil {
			return nil, mapLeaseRPCError(err)
		}
		base := map[string]any{
			"ok":        true,
			"thread_id": lease.ThreadID,
			"scope":     lease.Scope,
			"method":    p.Method,
		}
		requireWrite := func() *transport.RPCErrorObj {
			if lease.Scope == "write" || lease.Scope == "admin" || lease.Scope == "full" {
				return nil
			}
			return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeMCPScopeDenied, Message: "lease scope does not allow mutating tools"}
		}
		merge := func(extra map[string]any) map[string]any {
			for k, v := range extra {
				base[k] = v
			}
			return base
		}
		switch p.Method {
		case "tools/list", "oneagent.tools_list":
			base["tools"] = orchestrator.MCPToolDefinitions()
			return base, nil
		case "oneagent.subagent_spawn", "subagent_spawn", "oneagent.spawn_subagent":
			if rpcErr := requireWrite(); rpcErr != nil {
				return nil, rpcErr
			}
			var sp orchestrator.SpawnSubagentRequest
			if len(p.Params) > 0 {
				if err := json.Unmarshal(p.Params, &sp); err != nil {
					return nil, invalidParams(err.Error())
				}
			}
			sp.ParentThreadID = lease.ThreadID
			res, err := sessions.SpawnSubagent(ctx, sp)
			if err != nil {
				return nil, mapSessionError(err)
			}
			return merge(map[string]any{"result": res, "subagent": res.Subagent, "subagent_thread_id": res.ThreadID, "turn_id": res.TurnID}), nil
		case "oneagent.subagent_list", "subagent_list", "oneagent.list_subagents":
			res, err := sessions.ListSubagents(ctx, orchestrator.ListSubagentsRequest{ParentThreadID: lease.ThreadID})
			if err != nil {
				return nil, mapSessionError(err)
			}
			return merge(map[string]any{"result": res, "subagents": res.Subagents}), nil
		case "oneagent.subagent_cancel", "subagent_cancel", "oneagent.cancel_subagent":
			if rpcErr := requireWrite(); rpcErr != nil {
				return nil, rpcErr
			}
			var sp orchestrator.SubagentRequest
			if len(p.Params) > 0 {
				if err := json.Unmarshal(p.Params, &sp); err != nil {
					return nil, invalidParams(err.Error())
				}
			}
			sp.ParentThreadID = lease.ThreadID
			res, err := sessions.CancelSubagent(ctx, sp)
			if err != nil {
				return nil, mapSessionError(err)
			}
			return merge(map[string]any{"result": res, "subagent": res.Subagent, "cancelled": res.Cancelled}), nil
		case "oneagent.subagent_collect", "subagent_collect", "oneagent.collect_subagent":
			var sp orchestrator.SubagentRequest
			if len(p.Params) > 0 {
				if err := json.Unmarshal(p.Params, &sp); err != nil {
					return nil, invalidParams(err.Error())
				}
			}
			sp.ParentThreadID = lease.ThreadID
			res, err := sessions.CollectSubagent(ctx, sp)
			if err != nil {
				return nil, mapSessionError(err)
			}
			return merge(map[string]any{"result": res, "subagent": res.Subagent, "output": res.Output}), nil
		case "oneagent.handoff", "handoff":
			if rpcErr := requireWrite(); rpcErr != nil {
				return nil, rpcErr
			}
			var hp struct {
				ToDriverID string `json:"to_driver_id"`
				Breakpoint string `json:"breakpoint"`
			}
			if len(p.Params) > 0 {
				if err := json.Unmarshal(p.Params, &hp); err != nil {
					return nil, invalidParams(err.Error())
				}
			}
			res, err := sessions.HandoffThread(ctx, orchestrator.ThreadHandoffRequest{
				ThreadID: lease.ThreadID, ToDriverID: hp.ToDriverID, Breakpoint: hp.Breakpoint,
			})
			if err != nil {
				return nil, mapSessionError(err)
			}
			return merge(map[string]any{"result": res, "handoff": res, "turn_id": ""}), nil
		case "oneagent.checkpoint_list", "checkpoint_list":
			list, err := sessions.ListTurnCheckpoints(ctx, lease.ThreadID)
			if err != nil {
				return nil, mapSessionError(err)
			}
			if list == nil {
				list = []orchestrator.TurnCheckpoint{}
			}
			return merge(map[string]any{"checkpoints": list}), nil
		case "oneagent.checkpoint_diff", "checkpoint_diff":
			var cp struct {
				CheckpointID string `json:"checkpoint_id"`
				TurnID       string `json:"turn_id"`
			}
			if len(p.Params) > 0 {
				if err := json.Unmarshal(p.Params, &cp); err != nil {
					return nil, invalidParams(err.Error())
				}
			}
			diff, err := sessions.TurnCheckpointDiff(ctx, lease.ThreadID, cp.CheckpointID, cp.TurnID)
			if err != nil {
				return nil, mapSessionError(err)
			}
			return merge(map[string]any{"diff": diff, "checkpoint_id": cp.CheckpointID, "turn_id": cp.TurnID}), nil
		case "oneagent.checkpoint_restore", "checkpoint_restore":
			if rpcErr := requireWrite(); rpcErr != nil {
				return nil, rpcErr
			}
			var cp struct {
				CheckpointID string `json:"checkpoint_id"`
				TurnID       string `json:"turn_id"`
			}
			if len(p.Params) > 0 {
				if err := json.Unmarshal(p.Params, &cp); err != nil {
					return nil, invalidParams(err.Error())
				}
			}
			restored, err := sessions.RestoreTurnCheckpoint(ctx, lease.ThreadID, cp.CheckpointID, cp.TurnID)
			if err != nil {
				return nil, mapSessionError(err)
			}
			return merge(map[string]any{"checkpoint": restored, "restored": true}), nil
		default:
			return base, nil
		}
	})

	// ---- Path / settings / lifecycle ----

	srv.Handle("path.validate_open", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			RootDir    string `json:"root_dir"`
			TargetPath string `json:"target_path"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.RootDir == "" || p.TargetPath == "" {
			return nil, invalidParams("root_dir and target_path are required")
		}
		clean, err := orchestrator.ValidateSafePath(p.RootDir, p.TargetPath)
		if err != nil {
			errCode := transport.ErrCodePathEscape
			if errors.Is(err, orchestrator.ErrSymlinkBlocked) {
				errCode = transport.ErrCodeSymlinkBlocked
			}
			return nil, &transport.RPCErrorObj{
				Code:      transport.CodeInvalidRequest,
				ErrorCode: errCode,
				Message:   err.Error(),
			}
		}
		return map[string]any{"ok": true, "resolved_path": clean}, nil
	})

	srv.Handle("settings.get", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			Key string `json:"key"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.Key == "" {
			return nil, invalidParams("key is required")
		}
		rawVal, found, err := store.GetSetting(ctx, p.Key)
		if err != nil {
			return nil, internalError(err)
		}
		if !found {
			return map[string]any{"key": p.Key, "found": false, "value": nil}, nil
		}
		var decoded any
		_ = json.Unmarshal([]byte(rawVal), &decoded)
		return map[string]any{"key": p.Key, "found": true, "value": decoded}, nil
	})

	srv.Handle("settings.set", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p struct {
			Key   string          `json:"key"`
			Value json.RawMessage `json:"value"`
		}
		if err := json.Unmarshal(params, &p); err != nil || p.Key == "" || len(p.Value) == 0 {
			return nil, invalidParams("key and value are required")
		}
		if err := store.SetSetting(ctx, p.Key, string(p.Value)); err != nil {
			return nil, internalError(err)
		}
		return map[string]any{"ok": true, "key": p.Key}, nil
	})

	srv.Handle("update.status", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		return updateSvc.Status(), nil
	})
	srv.Handle("update.check", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		var p update.CheckParams
		if len(params) > 0 && strings.TrimSpace(string(params)) != "null" {
			if err := json.Unmarshal(params, &p); err != nil {
				return nil, invalidParams("invalid update.check params: " + err.Error())
			}
		}
		res, err := updateSvc.Check(ctx, p)
		if err != nil {
			return nil, mapUpdateError(err)
		}
		return res, nil
	})
	srv.Handle("update.download", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		st, err := updateSvc.StartDownload()
		if err != nil {
			return nil, mapUpdateError(err)
		}
		return st, nil
	})
	srv.Handle("update.cancel", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		st, err := updateSvc.Cancel()
		if err != nil {
			return nil, mapUpdateError(err)
		}
		return st, nil
	})
	srv.Handle("update.install", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		res, err := updateSvc.Install()
		if err != nil {
			return nil, mapUpdateError(err)
		}
		return res, nil
	})
	srv.Handle("daemon.shutdown", func(ctx context.Context, params json.RawMessage) (any, *transport.RPCErrorObj) {
		go func() {
			time.Sleep(50 * time.Millisecond)
			stop()
		}()
		return map[string]any{"stopping": true}, nil
	})

	ln, err := transport.ListenLocal(paths.SocketPath)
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

// probeExistingDaemon performs a non-destructive health check against the already-running
// daemon using the existing boot token. It never creates or removes files.
func probeExistingDaemon(paths platform.RuntimePaths) (healthy bool, pid int) {
	raw, err := os.ReadFile(paths.BootTokenPath)
	if err != nil {
		return false, 0
	}
	tok := strings.TrimSpace(string(raw))
	if tok == "" {
		return false, 0
	}
	client, err := transport.DialLocal(paths.SocketPath, tok)
	if err != nil {
		return false, 0
	}
	defer client.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 750*time.Millisecond)
	defer cancel()
	var st struct {
		PID int `json:"pid"`
	}
	if err := client.CallContext(ctx, "daemon.status", nil, &st); err != nil {
		return false, 0
	}
	return true, st.PID
}

func mapUpdateError(err error) *transport.RPCErrorObj {
	code := update.CodeOf(err)
	switch code {
	case update.ErrCodeBusy:
		return &transport.RPCErrorObj{Code: transport.CodeConflict, ErrorCode: code, Message: err.Error()}
	case update.ErrCodeCancelledExternal:
		return &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: transport.ErrCodeCancelled, Message: err.Error()}
	case update.ErrCodeNotChecked, update.ErrCodeNotAvailable, update.ErrCodeNoAsset, update.ErrCodeNoChecksum, update.ErrCodeNotStaged, update.ErrCodeChecksumMismatch, update.ErrCodeUnsupported:
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: code, Message: err.Error()}
	case update.ErrCodeCheckFailed, update.ErrCodeDownloadFailed, update.ErrCodeInstallFailed:
		return &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: code, Message: err.Error()}
	default:
		return internalError(err)
	}
}

func mapSessionError(err error) *transport.RPCErrorObj {
	switch {
	case errors.Is(err, orchestrator.ErrCheckpointNotFound):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeCheckpointNotFound, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrCheckpointUnavailable):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeCheckpointUnavailable, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrSubagentNotFound):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeSubagentNotFound, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrSubagentNotAllowed):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeSubagentNotAllowed, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrThreadNotFound), errors.Is(err, orchestrator.ErrWorkspaceNotFound), errors.Is(err, orchestrator.ErrTurnNotFound), errors.Is(err, orchestrator.ErrDiffCommentNotFound):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeNotFound, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrTurnRunning):
		return &transport.RPCErrorObj{Code: transport.CodeConflict, ErrorCode: transport.ErrCodeTurnRunning, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrConflict), errors.Is(err, orchestrator.ErrCompactionInProgress):
		return &transport.RPCErrorObj{Code: transport.CodeConflict, ErrorCode: transport.ErrCodeConflict, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrDriverUnavailable):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeDriverUnavailable, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrWorktreeConflict):
		return &transport.RPCErrorObj{Code: transport.CodeConflict, ErrorCode: transport.ErrCodeWorktreeConflict, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrWorktreeGit):
		return &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: transport.ErrCodeWorktreeGit, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrAdapterChecksumMismatch):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeAdapterChecksum, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrSkillHashMismatch):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeSkillHashMismatch, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrSkillLockInvalid):
		return invalidParams(err.Error())
	case errors.Is(err, orchestrator.ErrInvalidParams):
		return invalidParams(err.Error())
	default:
		return &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: transport.ErrCodeInternal, Message: err.Error()}
	}
}

func mapApprovalRPCError(err error) *transport.RPCErrorObj {
	switch {
	case errors.Is(err, orchestrator.ErrApprovalNotFound):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeApprovalNotFound, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrApprovalExpired):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeApprovalExpired, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrApprovalFinalized):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeApprovalFinalized, Message: err.Error()}
	default:
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeInvalidRequest, Message: err.Error()}
	}
}

func mapLeaseRPCError(err error) *transport.RPCErrorObj {
	switch {
	case errors.Is(err, orchestrator.ErrLeaseRevoked):
		return &transport.RPCErrorObj{Code: transport.CodeUnauthenticated, ErrorCode: transport.ErrCodeLeaseRevoked, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrLeaseExpired):
		return &transport.RPCErrorObj{Code: transport.CodeUnauthenticated, ErrorCode: transport.ErrCodeLeaseExpired, Message: err.Error()}
	default:
		return &transport.RPCErrorObj{Code: transport.CodeUnauthenticated, ErrorCode: transport.ErrCodeLeaseInvalid, Message: err.Error()}
	}
}

func mapSSHBridgeError(err error) *transport.RPCErrorObj {
	switch {
	case errors.Is(err, orchestrator.ErrSSHBridgeConfig), errors.Is(err, orchestrator.ErrInvalidParams):
		return invalidParams(err.Error())
	case errors.Is(err, orchestrator.ErrSSHRemoteDenied):
		return &transport.RPCErrorObj{Code: transport.CodeConflict, ErrorCode: transport.ErrCodeRemoteApprovalDenied, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrApprovalExpired):
		return &transport.RPCErrorObj{Code: transport.CodeInvalidRequest, ErrorCode: transport.ErrCodeApprovalExpired, Message: err.Error()}
	case errors.Is(err, orchestrator.ErrSSHRemoteUnavailable), errors.Is(err, orchestrator.ErrSSHRemoteFailed):
		return &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: transport.ErrCodeRemoteHostUnavailable, Message: err.Error()}
	case errors.Is(err, context.Canceled):
		return &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: transport.ErrCodeCancelled, Message: err.Error()}
	case errors.Is(err, context.DeadlineExceeded):
		return &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: transport.ErrCodeTimeout, Message: err.Error()}
	default:
		return &transport.RPCErrorObj{Code: transport.CodeInternalError, ErrorCode: transport.ErrCodeInternal, Message: err.Error()}
	}
}
