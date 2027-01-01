package orchestrator_test

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"oneagent/internal/orchestrator"
	"oneagent/internal/storage"
)

// TestFakeACPHelperProcess is re-executed as a fake ACP v1 driver subprocess by
// the SessionManager tests when ONEAGENT_FAKE_ACP=1.
func TestFakeACPHelperProcess(t *testing.T) {
	if os.Getenv("ONEAGENT_FAKE_ACP") != "1" {
		return
	}
	sc := bufio.NewScanner(os.Stdin)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	enc := json.NewEncoder(os.Stdout)
	write := func(v any) { _ = enc.Encode(v) }
	reqOut := os.Getenv("FAKE_ACP_REQ_OUT")

	for sc.Scan() {
		line := sc.Bytes()
		if len(line) == 0 {
			continue
		}
		var req struct {
			JSONRPC string          `json:"jsonrpc"`
			ID      json.RawMessage `json:"id,omitempty"`
			Method  string          `json:"method"`
			Params  json.RawMessage `json:"params,omitempty"`
			Result  json.RawMessage `json:"result,omitempty"`
		}
		if err := json.Unmarshal(line, &req); err != nil {
			continue
		}
		if reqOut != "" && req.Method != "" {
			if b, merr := json.Marshal(map[string]any{"method": req.Method, "params": json.RawMessage(req.Params)}); merr == nil {
				if f, ferr := os.OpenFile(reqOut, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); ferr == nil {
					_, _ = f.Write(append(b, '\n'))
					_ = f.Close()
				}
			}
		}
		switch req.Method {
		case "initialize":
			write(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result": map[string]any{
					"protocolVersion": 1,
					"authMethods":     []map[string]any{{"id": "login"}},
				},
			})
		case "session/new":
			write(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result":  map[string]any{"sessionId": "session_fake_001"},
			})
			if os.Getenv("FAKE_ACP_ADVERTISE_COMMANDS") == "1" {
				write(map[string]any{
					"jsonrpc": "2.0",
					"method":  "session/update",
					"params": map[string]any{
						"sessionId": "session_fake_001",
						"update": map[string]any{
							"sessionUpdate": "available_commands_update",
							"availableCommands": []map[string]any{
								{"name": "deploy-acp", "description": "Deploy via ACP", "args_hint": "[env]"},
							},
						},
					},
				})
			}
		case "session/set_config_option":
			write(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result":  map[string]any{"ok": true},
			})
		case "session/load":
			write(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"error":   map[string]any{"code": -32601, "message": "load unsupported in fake"},
			})
		case "session/prompt":
			var p struct {
				Prompt []struct {
					Text string `json:"text"`
				} `json:"prompt"`
			}
			_ = json.Unmarshal(req.Params, &p)
			text := ""
			if len(p.Prompt) > 0 {
				text = p.Prompt[0].Text
			}
			if strings.Contains(text, "capture-env") {
				if path := os.Getenv("CAPTURE_ENV_PATH"); path != "" {
					_ = os.WriteFile(path, []byte(os.Getenv("API_TOKEN")), 0o600)
				}
				write(map[string]any{
					"jsonrpc": "2.0",
					"method":  "session/update",
					"params": map[string]any{
						"sessionId": "session_fake_001",
						"update": map[string]any{
							"sessionUpdate": "agent_message_chunk",
							"content":       map[string]any{"type": "text", "text": "captured"},
						},
					},
				})
				write(map[string]any{
					"jsonrpc": "2.0",
					"id":      req.ID,
					"result":  map[string]any{"stopReason": "end_turn"},
				})
				continue
			}
			if strings.Contains(text, "quota-error") {
				write(map[string]any{
					"jsonrpc": "2.0",
					"id":      req.ID,
					"error": map[string]any{
						"code":    -32000,
						"message": "quota exceeded: usage limit reached",
						"data": map[string]any{
							"error_code":                "ERR_DRIVER_QUOTA_EXHAUSTED",
							"suggested_handoff_drivers": []string{"codex", "kimi"},
						},
					},
				})
				continue
			}
			if strings.Contains(text, "slow") {
				time.Sleep(30 * time.Second)
				continue
			}
			if strings.Contains(text, "no-approval") {
				write(map[string]any{
					"jsonrpc": "2.0",
					"method":  "session/update",
					"params": map[string]any{
						"sessionId": "session_fake_001",
						"update": map[string]any{
							"sessionUpdate": "agent_message_chunk",
							"content":       map[string]any{"type": "text", "text": "quick reply"},
						},
					},
				})
				write(map[string]any{
					"jsonrpc": "2.0",
					"id":      req.ID,
					"result": map[string]any{
						"stopReason": "end_turn",
						"usage": map[string]any{
							"input_tokens":                120,
							"output_tokens":               40,
							"cache_read_input_tokens":     60,
							"cache_creation_input_tokens": 10,
						},
					},
				})
				continue
			}
			write(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"sessionId": "session_fake_001",
					"update": map[string]any{
						"sessionUpdate": "agent_message_chunk",
						"content":       map[string]any{"type": "text", "text": "Hello from fake ACP"},
					},
				},
			})
			write(map[string]any{
				"jsonrpc": "2.0",
				"id":      "perm_fake_1",
				"method":  "session/request_permission",
				"params": map[string]any{
					"sessionId": "session_fake_001",
					"toolCall": map[string]any{
						"toolCallId": "tool_1",
						"title":      "Bash",
						"kind":       "execute",
						"rawInput":   map[string]any{"command": "go test ./..."},
					},
					"options": []map[string]any{
						{"optionId": "allow_once", "name": "Allow", "kind": "allow_once"},
						{"optionId": "reject_once", "name": "Reject", "kind": "reject_once"},
					},
				},
			})
			// Wait for the ACP response to our permission request.
			allowed := false
			for sc.Scan() {
				respLine := sc.Bytes()
				var resp struct {
					ID     json.RawMessage `json:"id"`
					Result json.RawMessage `json:"result"`
				}
				if err := json.Unmarshal(respLine, &resp); err != nil {
					continue
				}
				if len(resp.ID) == 0 {
					continue
				}
				if strings.Contains(string(resp.Result), `"selected"`) && strings.Contains(string(resp.Result), "allow") {
					allowed = true
				}
				break
			}
			write(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"sessionId": "session_fake_001",
					"update": map[string]any{
						"sessionUpdate": "tool_call",
						"toolCallId":    "tool_1",
						"title":         "Bash",
						"kind":          "execute",
						"status":        "completed",
					},
				},
			})
			delta := "ALLOWED"
			if !allowed {
				delta = "DENIED"
			}
			write(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"sessionId": "session_fake_001",
					"update": map[string]any{
						"sessionUpdate": "agent_message_chunk",
						"content":       map[string]any{"type": "text", "text": " " + delta},
					},
				},
			})
			write(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result":  map[string]any{"stopReason": "end_turn"},
			})
		}
	}
	os.Exit(0)
}

func newFakeDriverSM(t *testing.T) (*orchestrator.SessionManager, *storage.Store, chan orchestrator.OutboundEvent, string) {
	t.Helper()
	t.Setenv("ONEAGENT_FAKE_ACP", "1")
	dir := t.TempDir()
	st, err := storage.Open(context.Background(), dir)
	if err != nil {
		t.Fatalf("storage.Open: %v", err)
	}
	t.Cleanup(func() { _ = st.Close() })
	events := make(chan orchestrator.OutboundEvent, 128)
	sm := orchestrator.NewSessionManager(st, orchestrator.NewApprovalEngine(), orchestrator.SessionManagerOptions{
		DataDir: dir,
		DriverResolver: func(ctx context.Context, driverID, workspacePath string) (orchestrator.DriverSpec, error) {
			return orchestrator.DriverSpec{
				DriverID:                       driverID,
				Command:                        os.Args[0],
				Args:                           []string{"-test.run=^TestFakeACPHelperProcess$"},
				Source:                         "fake",
				SupportsPermissionInterception: true,
			}, nil
		},
		OnEvent: func(ev orchestrator.OutboundEvent) {
			select {
			case events <- ev:
			default:
			}
		},
	})
	return sm, st, events, dir
}

func waitEvent(t *testing.T, ch chan orchestrator.OutboundEvent, match func(orchestrator.OutboundEvent) bool, timeout time.Duration) orchestrator.OutboundEvent {
	t.Helper()
	deadline := time.After(timeout)
	for {
		select {
		case ev := <-ch:
			if match(ev) {
				return ev
			}
		case <-deadline:
			t.Fatalf("timed out waiting for matching event")
		}
	}
}

func TestSessionManagerFullTurnWithApprovalAndPersistence(t *testing.T) {
	sm, st, events, dataDir := newFakeDriverSM(t)
	ctx := context.Background()

	wsDir := t.TempDir()
	ws, err := sm.AddWorkspace(ctx, "", wsDir)
	if err != nil {
		t.Fatalf("AddWorkspace: %v", err)
	}
	if !ws.IsGitRepo {
		t.Logf("note: temp workspace is not a git repo (expected)")
	}
	list, err := sm.ListWorkspaces(ctx)
	if err != nil || len(list) != 1 {
		t.Fatalf("ListWorkspaces = %d, err=%v", len(list), err)
	}

	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{
		ProjectID: ws.ID,
		Title:     "Fake turn thread",
		DriverID:  "claude",
	})
	if err != nil {
		t.Fatalf("CreateThread: %v", err)
	}
	if thr.WorkspacePath != ws.RootPath {
		t.Fatalf("thread workspace = %q, want %q", thr.WorkspacePath, ws.RootPath)
	}

	res, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "hello fake"})
	if err != nil {
		t.Fatalf("StartTurn: %v", err)
	}
	if res.TurnID == "" || res.State != "running" {
		t.Fatalf("unexpected StartTurn result: %+v", res)
	}

	// Real-time approval.created must arrive over the event sink with the turn trace id.
	apvEv := waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventApprovalCreated && ev.ThreadID == thr.ID
	}, 10*time.Second)
	if apvEv.TraceID == "" {
		t.Fatal("approval.created event missing trace_id")
	}

	pending := sm.Approvals().ListPending()
	if len(pending) != 1 {
		t.Fatalf("expected 1 pending approval, got %d", len(pending))
	}
	if pending[0].RiskLevel != "high" || pending[0].ToolName != "Bash" {
		t.Fatalf("unexpected approval record: %+v", pending[0])
	}
	if pending[0].TraceID == "" || pending[0].TraceID != apvEv.TraceID {
		t.Fatalf("approval trace_id = %q, event trace_id = %q", pending[0].TraceID, apvEv.TraceID)
	}
	if _, err := sm.Approvals().ResolveContext(ctx, pending[0].ID, true, "tester", "ok"); err != nil {
		t.Fatalf("ResolveContext: %v", err)
	}

	doneEv := waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventTurnCompleted && ev.ThreadID == thr.ID
	}, 10*time.Second)
	doneData, _ := doneEv.Data.(map[string]any)
	if doneData["state"] != "completed" {
		t.Fatalf("turn completed state = %v, want completed", doneData["state"])
	}

	// Verify persisted events include delta, approval, tool update, turn.completed.
	rawEvents, err := os.ReadFile(filepath.Join(dataDir, "events", thr.ID+".ndjson"))
	if err != nil {
		t.Fatalf("read events ndjson: %v", err)
	}
	text := string(rawEvents)
	for _, want := range []string{"user_message", "turn.started", "turn.delta", "approval.created", "approval.resolved", "tool.update", "turn.completed", "ALLOWED"} {
		if !strings.Contains(text, want) {
			t.Fatalf("events ndjson missing %q:\n%s", want, text)
		}
	}
	// Ensure permission allow option was actually returned to the fake driver.
	if !strings.Contains(text, "ALLOWED") {
		t.Fatalf("fake driver did not observe allow outcome")
	}

	// Verify DB turn + approval state converged.
	var turnState, aprState string
	if err := st.Reader().QueryRowContext(ctx, `SELECT state FROM turns WHERE id = ?;`, res.TurnID).Scan(&turnState); err != nil {
		t.Fatalf("query turn state: %v", err)
	}
	if turnState != "completed" {
		t.Fatalf("turn state = %q, want completed", turnState)
	}
	var aprTraceID string
	if err := st.Reader().QueryRowContext(ctx, `SELECT state, COALESCE(trace_id, '') FROM approval_requests WHERE id = ?;`, pending[0].ID).Scan(&aprState, &aprTraceID); err != nil {
		t.Fatalf("query approval state: %v", err)
	}
	if aprState != "pending" && aprState != "approved" {
		// SyncApprovalResolution is called by daemon RPC handler; SessionManager direct resolve relies on approvals only.
		t.Logf("approval row state = %q (SyncApprovalResolution is invoked via daemon RPC)", aprState)
	}
	if aprTraceID == "" || aprTraceID != pending[0].TraceID {
		t.Fatalf("persisted approval trace_id = %q, want %q", aprTraceID, pending[0].TraceID)
	}

	// Verify thread list shows completed status and driver_session_id persisted.
	threads, err := sm.ListThreads(ctx, ws.ID, false)
	if err != nil || len(threads) != 1 {
		t.Fatalf("ListThreads = %d, err=%v", len(threads), err)
	}
	if threads[0].DriverSessionID != "session_fake_001" {
		t.Fatalf("driver_session_id = %q, want session_fake_001", threads[0].DriverSessionID)
	}
	if threads[0].Status != "completed" {
		t.Fatalf("thread status = %q, want completed", threads[0].Status)
	}

	// Deny path: fake driver returns DENIED.
	res2, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "deny this"})
	if err != nil {
		t.Fatalf("StartTurn#2: %v", err)
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventApprovalCreated && ev.ThreadID == thr.ID
	}, 10*time.Second)
	pending = sm.Approvals().ListPending()
	if len(pending) != 1 {
		t.Fatalf("expected pending approval in deny turn, got %d", len(pending))
	}
	if _, err := sm.Approvals().ResolveContext(ctx, pending[0].ID, false, "tester", "no"); err != nil {
		t.Fatalf("deny ResolveContext: %v", err)
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventTurnCompleted && ev.ThreadID == thr.ID
	}, 10*time.Second)
	rawEvents, _ = os.ReadFile(filepath.Join(dataDir, "events", thr.ID+".ndjson"))
	if !strings.Contains(string(rawEvents), "DENIED") {
		t.Fatalf("expected DENIED text in events after deny turn")
	}
	_ = res2

	// Archive thread.
	arch, err := sm.ArchiveThread(ctx, thr.ID)
	if err != nil || !arch.IsArchived {
		t.Fatalf("ArchiveThread: %+v err=%v", arch, err)
	}
}

func TestSessionManagerCancelTurnAndConcurrentGuard(t *testing.T) {
	sm, _, events, _ := newFakeDriverSM(t)
	ctx := context.Background()
	ws, err := sm.AddWorkspace(ctx, "", t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "cancel", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "slow task"}); err != nil {
		t.Fatalf("StartTurn slow: %v", err)
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventTurnStarted && ev.ThreadID == thr.ID
	}, 5*time.Second)

	// Second concurrent turn on the same thread must be rejected.
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "another"}); err == nil {
		t.Fatal("expected concurrent StartTurn on same thread to fail")
	}

	time.Sleep(150 * time.Millisecond)
	if _, err := sm.CancelTurn(ctx, thr.ID, ""); err != nil {
		t.Fatalf("CancelTurn: %v", err)
	}
	var lastState string
	deadline := time.After(10 * time.Second)
	for {
		select {
		case ev := <-events:
			if ev.Event == orchestrator.EventTurnCompleted && ev.ThreadID == thr.ID {
				if d, ok := ev.Data.(map[string]any); ok {
					lastState, _ = d["state"].(string)
				}
				goto done
			}
		case <-deadline:
			t.Fatal("timed out waiting for cancelled turn.completed")
		}
	}
done:
	if lastState != "cancelled_by_user" {
		t.Fatalf("cancelled turn state = %q, want cancelled_by_user", lastState)
	}
}

func TestGitDiffRPCAndWorktreeThread(t *testing.T) {
	sm, _, _, _ := newFakeDriverSM(t)
	ctx := context.Background()
	repo := initTestRepo(t)

	ws, err := sm.AddWorkspace(ctx, "repo", repo)
	if err != nil {
		t.Fatalf("AddWorkspace: %v", err)
	}
	if !ws.IsGitRepo {
		t.Fatal("expected temp repo to be detected as git repo")
	}

	// Modify a tracked file to produce a real diff.
	if err := os.WriteFile(filepath.Join(repo, "README.md"), []byte("# test\nadded line\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "diff", DriverID: "claude"})
	if err != nil {
		t.Fatalf("CreateThread: %v", err)
	}
	diff, err := sm.GetGitDiff(ctx, thr.ID)
	if err != nil {
		t.Fatalf("GetGitDiff: %v", err)
	}
	if len(diff.Files) != 1 || diff.Files[0].Path != "README.md" {
		t.Fatalf("unexpected diff files: %+v", diff.Files)
	}
	if diff.Added != 1 || diff.Removed != 0 {
		t.Fatalf("diff counts = +%d -%d, want +1 -0", diff.Added, diff.Removed)
	}
	if len(diff.Files[0].Hunks) == 0 || len(diff.Files[0].Hunks[0].Lines) == 0 {
		t.Fatalf("expected hunk lines, got %+v", diff.Files[0])
	}

	// Worktree-enabled thread creates a real git worktree.
	wt, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{
		ProjectID:       ws.ID,
		Title:           "worktree",
		DriverID:        "claude",
		WorktreeEnabled: true,
		Branch:          "wt/test-branch",
	})
	if err != nil {
		t.Fatalf("CreateThread worktree: %v", err)
	}
	if wt.WorktreePath == "" || wt.WorktreeBranch != "wt/test-branch" || wt.BaseCommitSHA == "" {
		t.Fatalf("worktree metadata incomplete: %+v", wt)
	}
	if _, err := os.Stat(wt.WorktreePath); err != nil {
		t.Fatalf("worktree dir missing: %v", err)
	}
	wts, err := sm.Worktrees().ListWorktrees(ctx, repo)
	if err != nil || len(wts) < 2 {
		t.Fatalf("expected main + linked worktrees, got %d err=%v", len(wts), err)
	}
	_ = fmt.Sprint()
}
