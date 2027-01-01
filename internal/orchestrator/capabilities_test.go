package orchestrator_test

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"oneagent/internal/orchestrator"
)

func TestDriverCapabilitiesDefaultsAndScannedSlashCommands(t *testing.T) {
	sm, _, _, _ := newFakeDriverSM(t)
	ctx := context.Background()

	// Isolate HOME so user-level skill scanning is deterministic.
	home := t.TempDir()
	t.Setenv("HOME", home)
	ws := t.TempDir()
	mustWrite := func(rel, body string) {
		full := filepath.Join(ws, rel)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	mustWrite(".claude/commands/audit.md", "---\nname: audit\ndescription: Audit current diff\n---\nReview $ARGUMENTS now.\n")
	mustWrite(".claude/commands/frontend/component.md", "---\ndescription: Generate component\n---\nCreate a component.\n")
	mustWrite(".oneagent/skills/deploy/SKILL.md", "---\nname: deploy\ndescription: Deploy the app\n---\nDeploy steps.\n")
	userSkill := filepath.Join(home, ".claude", "skills", "fmt", "SKILL.md")
	if err := os.MkdirAll(filepath.Dir(userSkill), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(userSkill, []byte("---\nname: fmt\ndescription: Format code\n---\nFormat.\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	caps := sm.DriverCapabilities(ctx, "claude", ws)
	if !caps.Available {
		t.Fatal("fake-resolved claude driver should be available")
	}
	if len(caps.Models) < 4 || caps.DefaultModel == "" {
		t.Fatalf("missing claude models: %+v", caps.Models)
	}
	if caps.ContextWindow != 200000 {
		t.Fatalf("claude context window = %d, want 200000", caps.ContextWindow)
	}
	if len(caps.PermissionModes) != 4 {
		t.Fatalf("claude permission modes = %+v, want 4", caps.PermissionModes)
	}
	if len(caps.EffortLevels) == 0 || caps.DefaultEffort != "medium" {
		t.Fatalf("claude effort config unexpected: %+v default=%q", caps.EffortLevels, caps.DefaultEffort)
	}
	if !caps.SupportsNativeCompact {
		t.Fatal("claude should advertise native compact support")
	}
	byName := map[string]orchestrator.SlashCommandCapability{}
	for _, cmd := range caps.SlashCommands {
		byName[cmd.Name] = cmd
	}
	for _, want := range []struct {
		name   string
		source string
	}{
		{"/compact", orchestrator.SlashSourceCLIBuiltin},
		{"/audit", orchestrator.SlashSourceWorkspaceSkill},
		{"/frontend:component", orchestrator.SlashSourceWorkspaceSkill},
		{"/deploy", orchestrator.SlashSourceWorkspaceSkill},
		{"/fmt", orchestrator.SlashSourceUserSkill},
	} {
		got, ok := byName[want.name]
		if !ok {
			t.Fatalf("missing slash command %q in %+v", want.name, caps.SlashCommands)
		}
		if got.Source != want.source {
			t.Fatalf("slash %q source = %q, want %q", want.name, got.Source, want.source)
		}
	}
	if byName["/audit"].ArgsHint == "" {
		t.Fatalf("expected args hint for /audit, got %q", byName["/audit"].ArgsHint)
	}
	if byName["/compact"].Description == "" {
		t.Fatal("/compact should carry a description")
	}

	codex := sm.DriverCapabilities(ctx, "codex", ws)
	if codex.DriverID != "codex" || codex.SupportsNativeCompact {
		t.Fatalf("codex caps unexpected: %+v", codex)
	}
	if len(codex.PermissionModes) != 3 || codex.PermissionModes[1].ID != "auto-edit" {
		t.Fatalf("codex permission modes unexpected: %+v", codex.PermissionModes)
	}
	if codex.ContextWindow != 272000 {
		t.Fatalf("codex context window = %d, want 272000", codex.ContextWindow)
	}

	kimi := sm.DriverCapabilities(ctx, "kimi", ws)
	if kimi.DriverID != "kimi" || len(kimi.Models) == 0 || kimi.DefaultModel != "kimi-k2.5" {
		t.Fatalf("kimi caps unexpected: %+v", kimi)
	}
	if len(kimi.EffortLevels) != 0 {
		t.Fatalf("kimi should not default effort levels, got %+v", kimi.EffortLevels)
	}
}

func TestThreadConfigValidationUpdateAndTurnMetrics(t *testing.T) {
	sm, st, events, _ := newFakeDriverSM(t)
	ctx := context.Background()
	reqFile := filepath.Join(t.TempDir(), "acp-requests.jsonl")
	t.Setenv("FAKE_ACP_REQ_OUT", reqFile)

	ws, err := sm.AddWorkspace(ctx, "", t.TempDir())
	if err != nil {
		t.Fatal(err)
	}

	// Invalid model rejected at thread.create.
	if _, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{
		ProjectID: ws.ID, Title: "bad", DriverID: "claude", Model: "no-such-model",
	}); err == nil || !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("expected ErrInvalidParams for bad model, got %v", err)
	}
	// Effort on a model that does not support effort rejected.
	if _, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{
		ProjectID: ws.ID, Title: "bad-effort", DriverID: "claude", Model: "claude-haiku-5-5", ReasoningEffort: "high",
	}); err == nil || !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("expected ErrInvalidParams for effort on haiku, got %v", err)
	}

	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{
		ProjectID:       ws.ID,
		Title:           "config thread",
		DriverID:        "claude",
		Model:           "claude-opus-5-6",
		ReasoningEffort: "high",
		PermissionMode:  "plan",
	})
	if err != nil {
		t.Fatalf("CreateThread: %v", err)
	}
	if thr.Model != "claude-opus-5-6" || thr.ReasoningEffort != "high" || thr.PermissionMode != "plan" {
		t.Fatalf("thread config not persisted: %+v", thr)
	}

	newEffort := "max"
	newMode := "acceptEdits"
	updated, err := sm.UpdateThreadConfig(ctx, orchestrator.UpdateThreadConfigRequest{
		ThreadID: thr.ID, ReasoningEffort: &newEffort, PermissionMode: &newMode,
	})
	if err != nil {
		t.Fatalf("UpdateThreadConfig: %v", err)
	}
	if updated.ReasoningEffort != "max" || updated.PermissionMode != "acceptEdits" || updated.Model != "claude-opus-5-6" {
		t.Fatalf("updated config unexpected: %+v", updated)
	}
	badModel := "bogus"
	if _, err := sm.UpdateThreadConfig(ctx, orchestrator.UpdateThreadConfigRequest{ThreadID: thr.ID, Model: &badModel}); !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("expected ErrInvalidParams for bad update model, got %v", err)
	}

	// Per-turn override settings must be hot-applied to the adapter via session/set_config_option.
	res, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{
		ThreadID:        thr.ID,
		Prompt:          "no-approval please stream",
		Model:           "claude-sonnet-5-6",
		ReasoningEffort: "medium",
		PermissionMode:  "default",
	})
	if err != nil {
		t.Fatalf("StartTurn: %v", err)
	}
	var completed map[string]any
	var sawApprox bool
	deadline := time.After(10 * time.Second)
	for completed == nil {
		select {
		case ev := <-events:
			if ev.ThreadID != thr.ID {
				continue
			}
			data, _ := ev.Data.(map[string]any)
			if ev.Event == orchestrator.EventContextUsage {
				if approx, _ := data["approx"].(bool); approx {
					sawApprox = true
				}
			}
			if ev.Event == orchestrator.EventTurnCompleted {
				completed = data
			}
		case <-deadline:
			t.Fatal("timed out waiting for turn.completed")
		}
	}
	if !sawApprox {
		t.Fatal("expected at least one streaming approximate context.usage event")
	}
	if completed["state"] != "completed" {
		t.Fatalf("completed state = %v", completed["state"])
	}
	if completed["model"] != "claude-sonnet-5-6" || completed["reasoning_effort"] != "medium" || completed["permission_mode"] != "default" {
		t.Fatalf("per-turn override not reflected in turn.completed: %+v", completed)
	}
	if completed["input_tokens"] != float64(120) || completed["output_tokens"] != float64(40) ||
		completed["cache_read_input_tokens"] != float64(60) || completed["cache_creation_input_tokens"] != float64(10) {
		t.Fatalf("usage fields unexpected: %+v", completed)
	}
	if completed["context_used_tokens"] != float64(230) || completed["context_window"] != float64(200000) {
		t.Fatalf("context fields unexpected: %+v", completed)
	}
	if gen, _ := completed["gen_tps"].(float64); gen <= 0 {
		t.Fatalf("gen_tps should be > 0, got %v", completed["gen_tps"])
	}
	if approx, _ := completed["approx"].(bool); approx {
		t.Fatal("final turn.completed metrics should not be marked approx")
	}
	if needs, _ := completed["needs_compaction"].(bool); needs {
		t.Fatal("low context usage should not request compaction")
	}

	// Verify turns row carries config + metrics.
	var model, effort, mode string
	var inTok, outTok, cacheTok int
	var ttftMs int64
	var genTPS float64
	if err := st.Reader().QueryRowContext(ctx, `
		SELECT COALESCE(model,''), COALESCE(effort,''), COALESCE(permission_mode,''),
		       COALESCE(input_tokens,0), COALESCE(output_tokens,0), COALESCE(cache_read_tokens,0),
		       COALESCE(ttft_ms,0), COALESCE(gen_tps,0)
		FROM turns WHERE id = ?;`, res.TurnID).Scan(&model, &effort, &mode, &inTok, &outTok, &cacheTok, &ttftMs, &genTPS); err != nil {
		t.Fatalf("query turn metrics: %v", err)
	}
	if model != "claude-sonnet-5-6" || effort != "medium" || mode != "default" || inTok != 120 || outTok != 40 || cacheTok != 60 || genTPS <= 0 {
		t.Fatalf("persisted turn metrics unexpected: model=%q effort=%q mode=%q in=%d out=%d cache=%d ttft=%d tps=%f", model, effort, mode, inTok, outTok, cacheTok, ttftMs, genTPS)
	}

	// Request log must contain session/set_config_option for each overridden knob.
	raw, err := os.ReadFile(reqFile)
	if err != nil {
		t.Fatalf("read request log: %v", err)
	}
	seen := map[string]string{}
	for _, line := range strings.Split(strings.TrimSpace(string(raw)), "\n") {
		var rec struct {
			Method string         `json:"method"`
			Params map[string]any `json:"params"`
		}
		if json.Unmarshal([]byte(line), &rec) != nil {
			continue
		}
		if rec.Method == "session/set_config_option" {
			cid, _ := rec.Params["configId"].(string)
			val, _ := rec.Params["value"].(string)
			seen[cid] = val
		}
	}
	if seen["model"] != "claude-sonnet-5-6" || seen["reasoning_effort"] != "medium" || seen["permission_mode"] != "default" {
		t.Fatalf("set_config_option calls unexpected: %+v", seen)
	}

	// Second turn without overrides uses persisted thread config (opus/max/acceptEdits).
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "no-approval again"}); err != nil {
		t.Fatalf("StartTurn#2: %v", err)
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventTurnCompleted && ev.ThreadID == thr.ID
	}, 10*time.Second)
	raw, _ = os.ReadFile(reqFile)
	if !strings.Contains(string(raw), `"value":"claude-opus-5-6"`) || !strings.Contains(string(raw), `"value":"max"`) || !strings.Contains(string(raw), `"value":"acceptEdits"`) {
		t.Fatalf("second turn did not apply persisted thread config:\n%s", string(raw))
	}
	_ = st
}

func TestCompactThreadCoreSummaryClearsSessionAndInjectsNextPrompt(t *testing.T) {
	sm, st, events, dataDir := newFakeDriverSM(t)
	ctx := context.Background()
	reqFile := filepath.Join(t.TempDir(), "acp-requests.jsonl")
	t.Setenv("FAKE_ACP_REQ_OUT", reqFile)

	ws, err := sm.AddWorkspace(ctx, "", t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "compact me", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "Build feature X please"}); err != nil {
		t.Fatalf("StartTurn: %v", err)
	}
	// First prompt goes through approval flow; approve it.
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventApprovalCreated && ev.ThreadID == thr.ID
	}, 10*time.Second)
	pending := sm.Approvals().ListPending()
	if len(pending) == 0 {
		t.Fatal("expected pending approval")
	}
	if _, err := sm.Approvals().ResolveContext(ctx, pending[0].ID, true, "tester", "ok"); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventTurnCompleted && ev.ThreadID == thr.ID
	}, 10*time.Second)

	// session_fake ids skip native compact, exercising the Go core structured summary fallback.
	compacted, err := sm.CompactThread(ctx, orchestrator.CompactThreadRequest{
		ThreadID:  thr.ID,
		FocusNote: "Focus on failing tests in internal/orchestrator",
	})
	if err != nil {
		t.Fatalf("CompactThread: %v", err)
	}
	if compacted.Method != "core_summary" {
		t.Fatalf("compaction method = %q, want core_summary", compacted.Method)
	}
	for _, want := range []string{"# Compacted Conversation Summary", "Build feature X please", "Focus on failing tests in internal/orchestrator", "Hello from fake ACP"} {
		if !strings.Contains(compacted.Summary, want) {
			t.Fatalf("summary missing %q:\n%s", want, compacted.Summary)
		}
	}
	if compacted.TokensBefore < compacted.TokensAfter || compacted.TokensAfter <= 0 {
		t.Fatalf("token accounting unexpected: before=%d after=%d", compacted.TokensBefore, compacted.TokensAfter)
	}

	// Session id must be cleared so the next turn opens a fresh driver session with injected summary.
	after, err := sm.GetThread(ctx, thr.ID)
	if err != nil {
		t.Fatal(err)
	}
	if after.DriverSessionID != "" {
		t.Fatalf("driver_session_id = %q, want cleared after core summary compaction", after.DriverSessionID)
	}

	// Verify events: context.compacted + a reset context.usage with compacted=true.
	rawEvents, err := os.ReadFile(filepath.Join(dataDir, "events", thr.ID+".ndjson"))
	if err != nil {
		t.Fatalf("read events: %v", err)
	}
	text := string(rawEvents)
	if !strings.Contains(text, `"kind":"context.compacted"`) {
		t.Fatalf("events missing context.compacted:\n%s", text)
	}
	if !strings.Contains(text, `"kind":"context.usage"`) {
		t.Fatalf("events missing context.usage:\n%s", text)
	}
	foundCompactedUsage := false
	for _, line := range strings.Split(strings.TrimSpace(text), "\n") {
		var rec struct {
			Kind    string         `json:"kind"`
			Payload map[string]any `json:"payload"`
		}
		if json.Unmarshal([]byte(line), &rec) != nil || rec.Kind != "context.usage" {
			continue
		}
		if c, _ := rec.Payload["compacted"].(bool); c {
			foundCompactedUsage = true
		}
	}
	if !foundCompactedUsage {
		t.Fatalf("context.usage reset event missing compacted:true:\n%s", text)
	}

	// Next turn must inject the summary into the prompt sent to the driver.
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "no-approval continue"}); err != nil {
		t.Fatalf("StartTurn after compact: %v", err)
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventTurnCompleted && ev.ThreadID == thr.ID
	}, 10*time.Second)
	reqRaw, err := os.ReadFile(reqFile)
	if err != nil {
		t.Fatalf("read request log: %v", err)
	}
	foundInjected := false
	for _, line := range strings.Split(strings.TrimSpace(string(reqRaw)), "\n") {
		var rec struct {
			Method string `json:"method"`
			Params struct {
				Prompt []struct {
					Text string `json:"text"`
				} `json:"prompt"`
			} `json:"params"`
		}
		if json.Unmarshal([]byte(line), &rec) != nil || rec.Method != "session/prompt" {
			continue
		}
		if len(rec.Params.Prompt) > 0 && strings.Contains(rec.Params.Prompt[0].Text, "Compacted Conversation Summary") &&
			strings.Contains(rec.Params.Prompt[0].Text, "no-approval continue") {
			foundInjected = true
		}
	}
	if !foundInjected {
		t.Fatalf("next turn prompt did not include compaction summary:\n%s", string(reqRaw))
	}

	// BuildCompactionSummary also carries the prior compaction summary forward in its previousSummary return.
	evs, _, err := st.Events().ReadAfter(thr.ID, 0, 1000)
	if err != nil {
		t.Fatalf("ReadAfter: %v", err)
	}
	prev, _, _ := orchestrator.BuildCompactionSummary(after, evs, "", 8000)
	if !strings.Contains(prev, "# Compacted Conversation Summary") {
		t.Fatalf("previous summary not detected: %q", prev)
	}
	_ = st
}
