package orchestrator_test

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"oneagent/internal/orchestrator"
)

func TestParseUnifiedDiffHunkHeadersAndNoPhantomLine(t *testing.T) {
	patch := "diff --git a/q.sql b/q.sql\n" +
		"index 1111111..2222222 100644\n" +
		"--- a/q.sql\n" +
		"+++ b/q.sql\n" +
		"@@ -1,4 +1,4 @@\n" +
		" select 1;\n" +
		"--- old comment\n" +
		"+++ new comment\n" +
		" select 2;\n" +
		" select 3;\n"
	files := orchestrator.ParseUnifiedDiff(patch)
	if len(files) != 1 {
		t.Fatalf("files = %d, want 1", len(files))
	}
	f := files[0]
	if f.Path != "q.sql" || f.OldPath != "q.sql" {
		t.Fatalf("paths = %q/%q, want q.sql/q.sql", f.OldPath, f.Path)
	}
	if f.Added != 1 || f.Removed != 1 {
		t.Fatalf("added/removed = %d/%d, want 1/1", f.Added, f.Removed)
	}
	if len(f.Hunks) != 1 || len(f.Hunks[0].Lines) != 5 {
		t.Fatalf("hunk lines = %+v, want 5 lines", f.Hunks)
	}
	lines := f.Hunks[0].Lines
	if lines[1].Kind != "del" || lines[1].Content != "-- old comment" || lines[1].OldLine != 2 {
		t.Fatalf("line[1] = %+v, want del '-- old comment' at old 2", lines[1])
	}
	if lines[2].Kind != "add" || lines[2].Content != "++ new comment" || lines[2].NewLine != 2 {
		t.Fatalf("line[2] = %+v, want add '++ new comment' at new 2", lines[2])
	}
	last := lines[len(lines)-1]
	if last.Kind != "context" || last.Content != "select 3;" {
		t.Fatalf("last line = %+v, want context 'select 3;' (no phantom trailing line)", last)
	}

	// Multi-file diffs must reset hunk state and attribute headers to the right file.
	multi := "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-old\n+new\n" +
		"diff --git a/b.txt b/b.txt\n--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n--- not a header\n"
	files = orchestrator.ParseUnifiedDiff(multi)
	if len(files) != 2 {
		t.Fatalf("multi files = %d, want 2", len(files))
	}
	if files[1].Path != "b.txt" || files[1].Removed != 1 || files[1].Hunks[0].Lines[0].Content != "-- not a header" {
		t.Fatalf("second file parsed wrong: %+v", files[1])
	}
}

func TestSessionConcurrentRejectKeepsRunningStatusAndResolvedApprovalPayload(t *testing.T) {
	sm, _, events, dataDir := newFakeDriverSM(t)
	ctx := context.Background()
	wsDir := t.TempDir()
	ws, err := sm.AddWorkspace(ctx, "", wsDir)
	if err != nil {
		t.Fatalf("AddWorkspace: %v", err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "status guard", DriverID: "claude"})
	if err != nil {
		t.Fatalf("CreateThread: %v", err)
	}
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "hello"}); err != nil {
		t.Fatalf("StartTurn: %v", err)
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventApprovalCreated && ev.ThreadID == thr.ID
	}, 10*time.Second)

	// A rejected concurrent turn.start must not insert a synthetic turn row or flip status to idle.
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "dup"}); !errors.Is(err, orchestrator.ErrTurnRunning) {
		t.Fatalf("second StartTurn err = %v, want ErrTurnRunning", err)
	}
	got, err := sm.GetThread(ctx, thr.ID)
	if err != nil {
		t.Fatalf("GetThread: %v", err)
	}
	if got.Status != "approval_pending" {
		t.Fatalf("thread status after rejected turn = %q, want approval_pending", got.Status)
	}

	pending := sm.Approvals().ListPending()
	if len(pending) != 1 {
		t.Fatalf("pending approvals = %d, want 1", len(pending))
	}
	if _, err := sm.Approvals().ResolveContext(ctx, pending[0].ID, false, "tester", "deny"); err != nil {
		t.Fatalf("ResolveContext: %v", err)
	}
	resolved := waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventApprovalResolved && ev.ThreadID == thr.ID
	}, 10*time.Second)
	rec, ok := resolved.Data.(orchestrator.ApprovalRecord)
	if !ok {
		t.Fatalf("approval.resolved payload type = %T, want orchestrator.ApprovalRecord", resolved.Data)
	}
	if rec.ID != pending[0].ID || rec.ThreadID != thr.ID || rec.ToolName == "" || rec.RiskLevel == "" {
		t.Fatalf("approval.resolved record incomplete: %+v", rec)
	}
	if rec.Decision != "denied_by_user" {
		t.Fatalf("approval.resolved decision = %q, want denied_by_user", rec.Decision)
	}
	if resolved.Seq == 0 {
		t.Fatalf("approval.resolved push missing seq")
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventTurnCompleted && ev.ThreadID == thr.ID
	}, 10*time.Second)

	raw, err := os.ReadFile(filepath.Join(dataDir, "events", thr.ID+".ndjson"))
	if err != nil {
		t.Fatalf("read ndjson: %v", err)
	}
	text := string(raw)
	if !strings.Contains(text, `"kind":"approval.resolved"`) || !strings.Contains(text, `"risk_level":"high"`) {
		t.Fatalf("approval.resolved NDJSON payload is not a full ApprovalRecord:\n%s", text)
	}
}

func TestApprovalEngineEphemeralEntriesPrunedOnResolve(t *testing.T) {
	eng := orchestrator.NewApprovalEngine()
	rec := eng.RegisterEphemeralContext(context.Background(), orchestrator.ApprovalRecord{
		ThreadID: "thr_e", ToolName: "shell_exec",
	}, time.Minute)
	if got := len(eng.ListPending()); got != 1 {
		t.Fatalf("pending = %d, want 1", got)
	}
	if _, err := eng.ResolveContext(context.Background(), rec.ID, true, "tester", "ok"); err != nil {
		t.Fatalf("ResolveContext: %v", err)
	}
	if got := len(eng.ListPending()); got != 0 {
		t.Fatalf("pending after resolve = %d, want 0", got)
	}
	if _, err := eng.ResolveContext(context.Background(), rec.ID, true, "tester", "again"); err == nil {
		t.Fatalf("expected ephemeral resolved entry to be pruned")
	}
}
