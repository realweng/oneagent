package orchestrator_test

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"oneagent/internal/drivererr"
	"oneagent/internal/orchestrator"
)

func gitTest(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
	cmd.Env = append(os.Environ(),
		"GIT_AUTHOR_NAME=Test", "GIT_AUTHOR_EMAIL=test@example.com",
		"GIT_COMMITTER_NAME=Test", "GIT_COMMITTER_EMAIL=test@example.com")
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v: %s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

func initGitWorkspace(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	gitTest(t, dir, "init", "-q")
	gitTest(t, dir, "config", "user.name", "Test")
	gitTest(t, dir, "config", "user.email", "test@example.com")
	if err := os.WriteFile(filepath.Join(dir, "a.txt"), []byte("one\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	gitTest(t, dir, "add", "a.txt")
	gitTest(t, dir, "commit", "-q", "-m", "initial")
	return dir
}

func waitTurnDone(t *testing.T, ch chan orchestrator.OutboundEvent, turnID, wantState string) map[string]any {
	t.Helper()
	ev := waitEvent(t, ch, func(ev orchestrator.OutboundEvent) bool {
		if ev.Event != orchestrator.EventTurnCompleted && ev.Event != orchestrator.EventTurnFailed {
			return false
		}
		m, ok := ev.Data.(map[string]any)
		if !ok {
			return false
		}
		return m["turn_id"] == turnID && m["state"] == wantState
	}, 8*time.Second)
	m, _ := ev.Data.(map[string]any)
	return m
}

func TestTurnQuotaErrorSurfacesHandoffSuggestions(t *testing.T) {
	sm, _, events, _ := newFakeDriverSM(t)
	ctx := context.Background()
	wsDir := t.TempDir()
	ws, err := sm.AddWorkspace(ctx, "", wsDir)
	if err != nil {
		t.Fatal(err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "quota", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}
	res, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "quota-error please"})
	if err != nil {
		t.Fatal(err)
	}
	payload := waitTurnDone(t, events, res.TurnID, "failed_limit_exceeded")
	if payload["error_code"] != drivererr.CodeQuotaExhausted {
		t.Fatalf("error_code = %v, want %s", payload["error_code"], drivererr.CodeQuotaExhausted)
	}
	sugg, ok := payload["suggested_handoff_drivers"].([]string)
	if !ok || len(sugg) < 2 || sugg[0] != "codex" {
		t.Fatalf("suggested_handoff_drivers = %#v", payload["suggested_handoff_drivers"])
	}
}

func TestBuildHandoffCapsuleAndSwitchDriver(t *testing.T) {
	reqOut := filepath.Join(t.TempDir(), "acp-requests.ndjson")
	t.Setenv("FAKE_ACP_REQ_OUT", reqOut)
	sm, st, events, _ := newFakeDriverSM(t)
	ctx := context.Background()
	wsDir := initGitWorkspace(t)
	if err := os.WriteFile(filepath.Join(wsDir, "a.txt"), []byte("one\ntwo\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	ws, err := sm.AddWorkspace(ctx, "", wsDir)
	if err != nil {
		t.Fatal(err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "handoff", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}
	res, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "original goal no-approval"})
	if err != nil {
		t.Fatal(err)
	}
	waitTurnDone(t, events, res.TurnID, "completed")
	if _, err := sm.AddDiffComment(ctx, thr.ID, "a.txt", 1, "reviewer", "please check this line"); err != nil {
		t.Fatal(err)
	}

	// Strict 10 KiB cap even with huge goal, comments, breakpoint and many comments.
	huge := strings.Repeat("x", 60000)
	thr2, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "huge", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}
	res2, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr2.ID, Prompt: "no-approval HUGE " + huge})
	if err != nil {
		t.Fatal(err)
	}
	waitTurnDone(t, events, res2.TurnID, "completed")
	for i := 0; i < 25; i++ {
		if _, err := sm.AddDiffComment(ctx, thr2.ID, "a.txt", 1, "reviewer", strings.Repeat("comment ", 500)); err != nil {
			t.Fatal(err)
		}
	}
	cap2, err := sm.BuildHandoffCapsule(ctx, thr2.ID, "codex", huge+strings.Repeat("b", 5000))
	if err != nil {
		t.Fatal(err)
	}
	b2, _ := json.Marshal(cap2)
	if len(b2) > orchestrator.HandoffCapsuleMaxBytes {
		t.Fatalf("capsule size %d exceeds %d", len(b2), orchestrator.HandoffCapsuleMaxBytes)
	}
	if cap2.ToDriverID != "codex" || cap2.FromDriverID != "claude" {
		t.Fatalf("capsule drivers = %s->%s", cap2.FromDriverID, cap2.ToDriverID)
	}

	cap1, err := sm.BuildHandoffCapsule(ctx, thr.ID, "codex", "continue from here")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(cap1.OriginalGoal, "original goal") {
		t.Fatalf("goal = %q", cap1.OriginalGoal)
	}
	if len(cap1.RecentDecisions) == 0 || !strings.Contains(cap1.RecentDecisions[0], "quick reply") {
		t.Fatalf("decisions = %#v", cap1.RecentDecisions)
	}
	if len(cap1.UnresolvedComments) != 1 || cap1.UnresolvedComments[0].Body != "please check this line" {
		t.Fatalf("comments = %#v", cap1.UnresolvedComments)
	}
	if cap1.BreakpointRequest != "continue from here" || len(cap1.Worktree.GitStatus) == 0 {
		t.Fatalf("capsule worktree/breakpoint = %#v / %q", cap1.Worktree, cap1.BreakpointRequest)
	}

	ho, err := sm.HandoffThread(ctx, orchestrator.ThreadHandoffRequest{ThreadID: thr.ID, ToDriverID: "codex", Breakpoint: "finish tests"})
	if err != nil {
		t.Fatal(err)
	}
	if ho.CapsuleBytes > orchestrator.HandoffCapsuleMaxBytes || ho.SegmentID == "" || !strings.Contains(ho.Prompt, "finish tests") {
		t.Fatalf("handoff result = %#v", ho)
	}
	updated, err := sm.GetThread(ctx, thr.ID)
	if err != nil {
		t.Fatal(err)
	}
	if updated.DriverID != "codex" || updated.DriverSessionID != "" {
		t.Fatalf("updated thread driver=%q session=%q", updated.DriverID, updated.DriverSessionID)
	}
	if _, err := sm.HandoffThread(ctx, orchestrator.ThreadHandoffRequest{ThreadID: thr.ID, ToDriverID: "codex"}); err == nil {
		t.Fatal("expected same-driver handoff to fail")
	}
	if _, err := sm.HandoffThread(ctx, orchestrator.ThreadHandoffRequest{ThreadID: "thr_missing", ToDriverID: "codex"}); err == nil {
		t.Fatal("expected missing-thread handoff to fail")
	}
	ev := waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventDriverHandoff && ev.ThreadID == thr.ID
	}, 3*time.Second)
	dm, _ := ev.Data.(map[string]any)
	if dm["to_driver_id"] != "codex" {
		t.Fatalf("driver.handoff payload = %#v", dm)
	}
	recs, _, err := st.Events().ReadAfter(thr.ID, 0, 500)
	if err != nil {
		t.Fatal(err)
	}
	foundHandoff := false
	for _, r := range recs {
		if r.Kind == orchestrator.EventDriverHandoff {
			foundHandoff = true
		}
	}
	if !foundHandoff {
		t.Fatal("driver.handoff event was not persisted")
	}
	// The next turn on the new driver starts a fresh session with the capsule injected.
	hoTurn, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "no-approval continue"})
	if err != nil {
		t.Fatal(err)
	}
	waitTurnDone(t, events, hoTurn.TurnID, "completed")
	raw, err := os.ReadFile(reqOut)
	if err != nil {
		t.Fatal(err)
	}
	foundCapsule := false
	for _, line := range strings.Split(string(raw), "\n") {
		var rec struct {
			Method string          `json:"method"`
			Params json.RawMessage `json:"params"`
		}
		if json.Unmarshal([]byte(line), &rec) != nil || rec.Method != "session/prompt" {
			continue
		}
		if strings.Contains(string(rec.Params), "cross-driver handoff capsule was prepared") && strings.Contains(string(rec.Params), "finish tests") {
			foundCapsule = true
		}
	}
	if !foundCapsule {
		t.Fatalf("next prompt did not include handoff capsule: %s", raw)
	}
}

func TestSubagentReadonlyWorktreeCollectAndCancel(t *testing.T) {
	sm, _, events, _ := newFakeDriverSM(t)
	ctx := context.Background()
	wsDir := initGitWorkspace(t)
	ws, err := sm.AddWorkspace(ctx, "", wsDir)
	if err != nil {
		t.Fatal(err)
	}
	parent, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "parent", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}
	spawnRes, err := sm.SpawnSubagent(ctx, orchestrator.SpawnSubagentRequest{
		ParentThreadID: parent.ID, Prompt: "no-approval inspect repo", IsolationMode: "readonly",
	})
	if err != nil {
		t.Fatal(err)
	}
	if spawnRes.ThreadID == "" || spawnRes.ThreadID == parent.ID || spawnRes.Subagent.IsolationMode != "readonly" {
		t.Fatalf("spawn = %#v", spawnRes)
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventSubagentSpawned && ev.ThreadID == parent.ID
	}, 3*time.Second)
	waitTurnDone(t, events, spawnRes.TurnID, "completed")
	col, err := sm.CollectSubagent(ctx, orchestrator.SubagentRequest{ParentThreadID: parent.ID, SubagentThreadID: spawnRes.ThreadID})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(col.Output, "quick reply") || col.Subagent.Status != "completed" {
		t.Fatalf("collect = %#v", col)
	}
	list, err := sm.ListSubagents(ctx, orchestrator.ListSubagentsRequest{ParentThreadID: parent.ID})
	if err != nil || len(list.Subagents) != 1 || list.Subagents[0].ThreadID != spawnRes.ThreadID {
		t.Fatalf("list = %#v err=%v", list, err)
	}

	// Worktree isolation creates a separate checkout.
	spawnWt, err := sm.SpawnSubagent(ctx, orchestrator.SpawnSubagentRequest{
		ParentThreadID: parent.ID, Prompt: "no-approval worktree task", IsolationMode: "worktree",
	})
	if err != nil {
		t.Fatal(err)
	}
	waitTurnDone(t, events, spawnWt.TurnID, "completed")
	if spawnWt.Subagent.WorktreePath == "" || spawnWt.Subagent.WorktreePath == wsDir {
		t.Fatalf("worktree subagent path = %q", spawnWt.Subagent.WorktreePath)
	}
	if _, err := os.Stat(spawnWt.Subagent.WorktreePath); err != nil {
		t.Fatalf("worktree path stat: %v", err)
	}

	// Cancel a running subagent.
	spawnSlow, err := sm.SpawnSubagent(ctx, orchestrator.SpawnSubagentRequest{
		ParentThreadID: parent.ID, Prompt: "slow task", IsolationMode: "readonly",
	})
	if err != nil {
		t.Fatal(err)
	}
	// Allow the turn to register as active, then cancel.
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if _, _, active := sm.ActiveTurn(spawnSlow.ThreadID); active {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	canc, err := sm.CancelSubagent(ctx, orchestrator.SubagentRequest{ParentThreadID: parent.ID, SubagentThreadID: spawnSlow.ThreadID})
	if err != nil || !canc.Cancelled {
		t.Fatalf("cancel = %#v err=%v", canc, err)
	}
	if _, err := sm.CancelSubagent(ctx, orchestrator.SubagentRequest{ParentThreadID: parent.ID, SubagentThreadID: parent.ID}); err == nil {
		t.Fatal("expected non-subagent cancel to fail")
	}
	if _, err := sm.SpawnSubagent(ctx, orchestrator.SpawnSubagentRequest{ParentThreadID: parent.ID, Prompt: "x", IsolationMode: "bogus"}); err == nil {
		t.Fatal("expected invalid isolation mode to fail")
	}
}

func TestTurnCheckpointsSnapshotDiffRestoreAndGuard(t *testing.T) {
	sm, _, events, _ := newFakeDriverSM(t)
	ctx := context.Background()
	wsDir := initGitWorkspace(t)
	ws, err := sm.AddWorkspace(ctx, "", wsDir)
	if err != nil {
		t.Fatal(err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "checkpoints", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}
	r1, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "no-approval first"})
	if err != nil {
		t.Fatal(err)
	}
	waitTurnDone(t, events, r1.TurnID, "completed")

	// Change the worktree after turn 1 so checkpoint 1 differs from current state.
	if err := os.WriteFile(filepath.Join(wsDir, "a.txt"), []byte("one\ntwo\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	r2, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "no-approval second"})
	if err != nil {
		t.Fatal(err)
	}
	waitTurnDone(t, events, r2.TurnID, "completed")
	if err := os.WriteFile(filepath.Join(wsDir, "a.txt"), []byte("one\ntwo\nthree\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	list, err := sm.ListTurnCheckpoints(ctx, thr.ID)
	if err != nil || len(list) != 2 {
		t.Fatalf("checkpoints = %#v err=%v", list, err)
	}
	cp1 := list[0]
	if cp1.TurnID != r1.TurnID || cp1.CommitSHA == "" || cp1.Ref != orchestrator.CheckpointRef(thr.ID, r1.TurnID) {
		t.Fatalf("checkpoint 1 = %#v", cp1)
	}
	diff, err := sm.TurnCheckpointDiff(ctx, thr.ID, "", r1.TurnID)
	if err != nil || !strings.Contains(diff, "+two") || !strings.Contains(diff, "+three") {
		t.Fatalf("diff = %q err=%v", diff, err)
	}
	if _, err := sm.TurnCheckpointDiff(ctx, thr.ID, "chk_missing", ""); err == nil {
		t.Fatal("expected missing checkpoint diff error")
	}

	// Restore to checkpoint 1; content must revert to "one" and a safety ref must exist.
	restored, err := sm.RestoreTurnCheckpoint(ctx, thr.ID, "", r1.TurnID)
	if err != nil {
		t.Fatal(err)
	}
	if restored.RestoredAtMs == 0 {
		t.Fatalf("restored checkpoint = %#v", restored)
	}
	got, _ := os.ReadFile(filepath.Join(wsDir, "a.txt"))
	if string(got) != "one\n" {
		t.Fatalf("restored content = %q", got)
	}
	refs := gitTest(t, wsDir, "for-each-ref", "--format=%(refname)", "refs/oneagent/checkpoints/"+thr.ID+"/pre_restore_*")
	if strings.TrimSpace(refs) == "" {
		t.Fatal("expected pre-restore safety ref")
	}

	// Restore while a turn is active must be rejected.
	slow, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "slow wait"})
	if err != nil {
		t.Fatal(err)
	}
	_ = slow
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if _, _, active := sm.ActiveTurn(thr.ID); active {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if _, err := sm.RestoreTurnCheckpoint(ctx, thr.ID, "", r1.TurnID); err == nil {
		t.Fatal("expected restore while turn running to fail")
	}
	if _, err := sm.CancelTurn(ctx, thr.ID, ""); err != nil {
		t.Fatalf("cancel slow turn: %v", err)
	}
}
