package orchestrator

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"os/exec"
	"strings"
	"sync"
	"time"

	"oneagent/internal/diag"
	"oneagent/internal/storage"
)

// ErrCompactionInProgress is returned when thread.compact races with another compaction.
var ErrCompactionInProgress = errors.New("context compaction already in progress")

// TokenUsage holds normalized per-turn token usage reported by a driver.
type TokenUsage struct {
	InputTokens              int `json:"input_tokens"`
	OutputTokens             int `json:"output_tokens"`
	CacheReadInputTokens     int `json:"cache_read_input_tokens"`
	CacheCreationInputTokens int `json:"cache_creation_input_tokens"`
}

func (u TokenUsage) isZero() bool {
	return u.InputTokens == 0 && u.OutputTokens == 0 && u.CacheReadInputTokens == 0 && u.CacheCreationInputTokens == 0
}

// TurnMetrics is emitted via context.usage and embedded in turn.completed payloads.
type TurnMetrics struct {
	ThreadID                 string  `json:"thread_id,omitempty"`
	TurnID                   string  `json:"turn_id,omitempty"`
	DriverID                 string  `json:"driver_id,omitempty"`
	Model                    string  `json:"model,omitempty"`
	InputTokens              int     `json:"input_tokens"`
	OutputTokens             int     `json:"output_tokens"`
	CacheReadInputTokens     int     `json:"cache_read_input_tokens"`
	CacheCreationInputTokens int     `json:"cache_creation_input_tokens"`
	ContextUsedTokens        int     `json:"context_used_tokens"`
	ContextWindow            int     `json:"context_window"`
	ContextPercent           float64 `json:"context_percent"`
	CacheHitPercent          float64 `json:"cache_hit_percent"`
	TTFTMs                   int64   `json:"ttft_ms"`
	GenTPS                   float64 `json:"gen_tps"`
	E2ETPS                   float64 `json:"e2e_tps"`
	TotalDurationMs          int64   `json:"total_duration_ms"`
	Approx                   bool    `json:"approx"`
	CompactionThreshold      float64 `json:"compaction_threshold"`
	NeedsCompaction          bool    `json:"needs_compaction"`
}

func round2(v float64) float64 {
	return math.Round(v*100) / 100
}

func parseTokenUsage(raw json.RawMessage) TokenUsage {
	if len(raw) == 0 || string(raw) == "null" {
		return TokenUsage{}
	}
	var v any
	if err := json.Unmarshal(raw, &v); err != nil {
		return TokenUsage{}
	}
	return usageFromAny(v)
}

func usageFromAny(v any) TokenUsage {
	m, ok := v.(map[string]any)
	if !ok {
		return TokenUsage{}
	}
	u := TokenUsage{
		InputTokens:              intField(m, "input_tokens", "inputTokens", "prompt_tokens", "promptTokens"),
		OutputTokens:             intField(m, "output_tokens", "outputTokens", "completion_tokens", "completionTokens"),
		CacheReadInputTokens:     intField(m, "cache_read_input_tokens", "cacheReadInputTokens", "cache_read_tokens", "cached_input_tokens", "cachedInputTokens"),
		CacheCreationInputTokens: intField(m, "cache_creation_input_tokens", "cacheCreationInputTokens", "cache_creation_tokens"),
	}
	if !u.isZero() {
		return u
	}
	for _, key := range []string{"usage", "tokenUsage", "token_usage", "total_token_usage", "last_token_usage", "info", "_meta", "meta"} {
		if inner, ok := m[key]; ok {
			if cand := usageFromAny(inner); !cand.isZero() {
				return cand
			}
		}
	}
	return u
}

func intField(m map[string]any, keys ...string) int {
	for _, k := range keys {
		v, ok := m[k]
		if !ok || v == nil {
			continue
		}
		switch n := v.(type) {
		case float64:
			if n > 0 {
				return int(n)
			}
		case int:
			if n > 0 {
				return n
			}
		case json.Number:
			if i, err := n.Int64(); err == nil && i > 0 {
				return int(i)
			}
		}
	}
	return 0
}

// computeTurnMetrics derives context usage, TTFT, generation TPS, and end-to-end TPS.
func computeTurnMetrics(threadID, turnID, driverID, model string, usage TokenUsage, window int, tSent, tFirstToken, tDone time.Time, threshold float64) TurnMetrics {
	if threshold <= 0 {
		threshold = DefaultCompactionThreshold
	}
	if window <= 0 {
		window = 200000
	}
	if tDone.IsZero() {
		tDone = time.Now()
	}
	if tSent.IsZero() {
		tSent = tDone
	}
	used := usage.InputTokens + usage.CacheReadInputTokens + usage.CacheCreationInputTokens + usage.OutputTokens
	percent := 0.0
	if window > 0 {
		percent = math.Min(100, float64(used)/float64(window)*100)
	}
	totalInput := usage.InputTokens + usage.CacheReadInputTokens + usage.CacheCreationInputTokens
	cacheHit := 0.0
	if totalInput > 0 {
		cacheHit = math.Min(100, float64(usage.CacheReadInputTokens)/float64(totalInput)*100)
	}
	totalDur := tDone.Sub(tSent)
	if totalDur < 0 {
		totalDur = 0
	}
	var ttftMs int64
	if !tFirstToken.IsZero() && tFirstToken.After(tSent) {
		ttftMs = tFirstToken.Sub(tSent).Milliseconds()
	} else if !tFirstToken.IsZero() {
		ttftMs = 0
	} else {
		ttftMs = totalDur.Milliseconds()
	}
	genDur := time.Duration(0)
	if !tFirstToken.IsZero() && tDone.After(tFirstToken) {
		genDur = tDone.Sub(tFirstToken)
	}
	e2eDur := totalDur
	if e2eDur < time.Millisecond {
		e2eDur = time.Millisecond
	}
	genTPS := 0.0
	e2eTPS := 0.0
	if usage.OutputTokens > 0 {
		e2eTPS = round2(float64(usage.OutputTokens) / e2eDur.Seconds())
		if genDur > 0 {
			if genDur < time.Millisecond {
				genDur = time.Millisecond
			}
			genTPS = round2(float64(usage.OutputTokens) / genDur.Seconds())
		} else {
			genTPS = e2eTPS
		}
	}
	return TurnMetrics{
		ThreadID:                 threadID,
		TurnID:                   turnID,
		DriverID:                 driverID,
		Model:                    model,
		InputTokens:              usage.InputTokens,
		OutputTokens:             usage.OutputTokens,
		CacheReadInputTokens:     usage.CacheReadInputTokens,
		CacheCreationInputTokens: usage.CacheCreationInputTokens,
		ContextUsedTokens:        used,
		ContextWindow:            window,
		ContextPercent:           round2(percent),
		CacheHitPercent:          round2(cacheHit),
		TTFTMs:                   ttftMs,
		GenTPS:                   genTPS,
		E2ETPS:                   e2eTPS,
		TotalDurationMs:          totalDur.Milliseconds(),
		Approx:                   false,
		CompactionThreshold:      threshold,
		NeedsCompaction:          (percent / 100.0) >= threshold,
	}
}

func estimateTokensForText(text string) int {
	if text == "" {
		return 0
	}
	ascii := 0
	nonASCII := 0
	for _, r := range text {
		if r < 128 {
			ascii++
		} else {
			nonASCII++
		}
	}
	est := ascii/4 + nonASCII
	if est < 1 {
		est = 1
	}
	return est
}

// turnTiming tracks per-turn sent/first-token/done timestamps for streaming and final TPS.
type turnTiming struct {
	mu             sync.Mutex
	tSent          time.Time
	tFirstToken    time.Time
	streamedTokens int
	lastApproxEmit time.Time
	turnID         string
	threadID       string
	driverID       string
	model          string
	window         int
	threshold      float64
	acpUsed        int
	acpWindow      int
}

func (tt *turnTiming) markSent(t time.Time) {
	tt.mu.Lock()
	tt.tSent = t
	tt.mu.Unlock()
}

// noteDelta records streamed text and returns true when an approximate metrics event should be emitted.
func (tt *turnTiming) noteDelta(text string) (TurnMetrics, bool) {
	if text == "" {
		return TurnMetrics{}, false
	}
	now := time.Now()
	tt.mu.Lock()
	defer tt.mu.Unlock()
	if tt.tFirstToken.IsZero() {
		tt.tFirstToken = now
	}
	tt.streamedTokens += estimateTokensForText(text)
	if tt.streamedTokens < 1 {
		tt.streamedTokens = 1
	}
	if !tt.lastApproxEmit.IsZero() && now.Sub(tt.lastApproxEmit) < 120*time.Millisecond {
		return TurnMetrics{}, false
	}
	tt.lastApproxEmit = now
	gen := now.Sub(tt.tFirstToken)
	if gen < time.Millisecond {
		gen = time.Millisecond
	}
	total := now.Sub(tt.tSent)
	if total < time.Millisecond {
		total = time.Millisecond
	}
	ttft := int64(0)
	if !tt.tSent.IsZero() && tt.tFirstToken.After(tt.tSent) {
		ttft = tt.tFirstToken.Sub(tt.tSent).Milliseconds()
	}
	return TurnMetrics{
		ThreadID:            tt.threadID,
		TurnID:              tt.turnID,
		DriverID:            tt.driverID,
		Model:               tt.model,
		OutputTokens:        tt.streamedTokens,
		TTFTMs:              ttft,
		GenTPS:              round2(float64(tt.streamedTokens) / gen.Seconds()),
		E2ETPS:              round2(float64(tt.streamedTokens) / total.Seconds()),
		TotalDurationMs:     total.Milliseconds(),
		Approx:              true,
		CompactionThreshold: tt.threshold,
	}, true
}

func (tt *turnTiming) timestamps() (tSent, tFirstToken, tDone time.Time) {
	tt.mu.Lock()
	tSent, tFirstToken = tt.tSent, tt.tFirstToken
	tt.mu.Unlock()
	return tSent, tFirstToken, time.Now()
}

func (tt *turnTiming) setACPContext(used, window int) {
	tt.mu.Lock()
	if used > 0 {
		tt.acpUsed = used
	}
	if window > 0 {
		tt.acpWindow = window
	}
	tt.mu.Unlock()
}

func (tt *turnTiming) acpContext() (used, window int) {
	tt.mu.Lock()
	defer tt.mu.Unlock()
	return tt.acpUsed, tt.acpWindow
}

func (m *SessionManager) emitContextUsage(ctx context.Context, thread Thread, turnID string, metrics TurnMetrics, persist bool) {
	metrics.ThreadID = thread.ID
	if turnID != "" {
		metrics.TurnID = turnID
	}
	payload := metricsToMap(metrics)
	if persist {
		seq, _ := m.appendEvent(ctx, thread.ID, storage.EventRecord{
			TurnID:  turnID,
			Kind:    EventContextUsage,
			Payload: mustJSON(payload),
		})
		m.emit(OutboundEvent{Event: EventContextUsage, ThreadID: thread.ID, TraceID: diag.TraceIDFromContext(ctx), Seq: seq, Data: payload})
	} else {
		m.emit(OutboundEvent{Event: EventContextUsage, ThreadID: thread.ID, TraceID: diag.TraceIDFromContext(ctx), Data: payload})
	}
	diag.RecordEvent(ctx, "orchestrator", "context.usage",
		slog.String("thread_id", thread.ID),
		slog.String("turn_id", turnID),
		slog.Int("input_tokens", metrics.InputTokens),
		slog.Int("output_tokens", metrics.OutputTokens),
		slog.Int("cache_read_tokens", metrics.CacheReadInputTokens),
		slog.Int("context_used_tokens", metrics.ContextUsedTokens),
		slog.Float64("context_percent", metrics.ContextPercent),
		slog.Float64("ttft_ms", float64(metrics.TTFTMs)),
		slog.Float64("gen_tps", metrics.GenTPS),
		slog.Float64("e2e_tps", metrics.E2ETPS),
		slog.Bool("approx", metrics.Approx),
		slog.Bool("needs_compaction", metrics.NeedsCompaction),
	)
}

func metricsToMap(tm TurnMetrics) map[string]any {
	b, _ := json.Marshal(tm)
	var out map[string]any
	_ = json.Unmarshal(b, &out)
	if out == nil {
		out = map[string]any{}
	}
	return out
}

func (m *SessionManager) rememberContextMetrics(threadID string, metrics TurnMetrics) {
	m.ctxMu.Lock()
	if m.lastContext == nil {
		m.lastContext = make(map[string]TurnMetrics)
	}
	m.lastContext[threadID] = metrics
	m.ctxMu.Unlock()
}

func (m *SessionManager) lastContextMetrics(threadID string) (TurnMetrics, bool) {
	m.ctxMu.Lock()
	defer m.ctxMu.Unlock()
	tm, ok := m.lastContext[threadID]
	return tm, ok
}

// UpdateThreadConfig persists hot-switched model/effort/permission mode for a thread.
func (m *SessionManager) UpdateThreadConfig(ctx context.Context, req UpdateThreadConfigRequest) (Thread, error) {
	end := diag.StartSpan(ctx, "orchestrator", "thread.update_config")
	if strings.TrimSpace(req.ThreadID) == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return Thread{}, fmt.Errorf("%w: thread_id is required", ErrInvalidParams)
	}
	thread, err := m.GetThread(ctx, req.ThreadID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return Thread{}, err
	}
	workDir := thread.WorktreePath
	if workDir == "" {
		workDir = thread.WorkspacePath
	}
	newModel := thread.Model
	newEffort := thread.ReasoningEffort
	newMode := thread.PermissionMode
	if req.Model != nil {
		newModel = strings.TrimSpace(*req.Model)
	}
	if req.ReasoningEffort != nil {
		newEffort = strings.TrimSpace(*req.ReasoningEffort)
	}
	if req.PermissionMode != nil {
		newMode = strings.TrimSpace(*req.PermissionMode)
	}
	caps := m.DriverCapabilities(ctx, thread.DriverID, workDir)
	validatedModel, validatedEffort, validatedMode, verr := normalizeDriverConfig(caps, thread.DriverID, newModel, newEffort, newMode)
	if verr != nil {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return Thread{}, verr
	}
	now := time.Now().UnixMilli()
	err = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		_, err := conn.ExecContext(ctx, `
			UPDATE threads SET model = NULLIF(?, ''), effort = NULLIF(?, ''), permission_mode = NULLIF(?, ''), updated_at_ms = ?
			WHERE id = ?;`, validatedModel, validatedEffort, validatedMode, now, thread.ID)
		return err
	})
	if err != nil {
		end(slog.String("err_code", "ERR_INTERNAL"))
		return Thread{}, err
	}
	updated, err := m.GetThread(ctx, thread.ID)
	if err == nil {
		m.emit(OutboundEvent{Event: EventThreadUpdated, ThreadID: thread.ID, Data: updated})
	}
	end(slog.String("thread_id", thread.ID), slog.String("model", validatedModel), slog.String("effort", validatedEffort), slog.String("permission_mode", validatedMode))
	return updated, err
}

// CompactThread implements manual `/compact [focus_note]` and threshold-driven compaction.
// It attempts the native CLI /compact path first when supported, otherwise it builds a structured
// summary in Go core, stores it as the new session segment's seed context, and clears the driver
// session id so the next turn starts from a fresh session.
func (m *SessionManager) CompactThread(ctx context.Context, req CompactThreadRequest) (CompactThreadResult, error) {
	end := diag.StartSpan(ctx, "orchestrator", "thread.compact")
	if strings.TrimSpace(req.ThreadID) == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return CompactThreadResult{}, fmt.Errorf("%w: thread_id is required", ErrInvalidParams)
	}
	thread, err := m.GetThread(ctx, req.ThreadID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return CompactThreadResult{}, err
	}
	if thread.IsArchived {
		end(slog.String("err_code", "ERR_CONFLICT"))
		return CompactThreadResult{}, fmt.Errorf("%w: thread %q is archived", ErrConflict, thread.ID)
	}
	m.mu.Lock()
	_, active := m.active[thread.ID]
	m.mu.Unlock()
	if active {
		end(slog.String("err_code", "ERR_TURN_RUNNING"))
		return CompactThreadResult{}, fmt.Errorf("%w: thread %q", ErrTurnRunning, thread.ID)
	}
	if !m.beginCompaction(thread.ID) {
		end(slog.String("err_code", "ERR_CONFLICT"))
		return CompactThreadResult{}, fmt.Errorf("%w: thread %q", ErrCompactionInProgress, thread.ID)
	}
	defer m.endCompaction(thread.ID)

	focusNote := strings.TrimSpace(req.FocusNote)
	workDir := thread.WorktreePath
	if workDir == "" {
		workDir = thread.WorkspacePath
	}
	caps := m.DriverCapabilities(ctx, thread.DriverID, workDir)
	window := modelContextWindow(caps, firstNonEmpty(thread.Model, caps.DefaultModel))
	events := m.loadThreadEvents(ctx, thread.ID)
	previousSummary, summary, messageCount := BuildCompactionSummary(thread, events, focusNote, 8000)

	prevMetrics, hadMetrics := m.lastContextMetrics(thread.ID)
	tokensBefore := 0
	if hadMetrics && prevMetrics.ContextUsedTokens > 0 {
		tokensBefore = prevMetrics.ContextUsedTokens
	} else if prev := findLastContextUsed(events); prev > 0 {
		tokensBefore = prev
	} else {
		tokensBefore = estimateTokensForText(summary)
	}
	previousSession := thread.DriverSessionID
	now := time.Now().UnixMilli()
	result := CompactThreadResult{
		ThreadID:        thread.ID,
		FocusNote:       focusNote,
		PreviousSession: previousSession,
		TokensBefore:    tokensBefore,
		CompactedAtMs:   now,
	}

	// Prefer the CLI's native compaction when supported and the driver session is real.
	if _, nativeSummary, nativeOK := m.tryNativeCompact(ctx, thread, caps, focusNote, workDir); nativeOK {
		result.Method = "native"
		if strings.TrimSpace(nativeSummary) != "" {
			result.Summary = nativeSummary
		} else {
			result.Summary = summary
		}
		result.TokensAfter = estimateTokensForText(result.Summary)
		if result.TokensAfter > tokensBefore && tokensBefore > 0 {
			result.TokensAfter = tokensBefore
		}
		if window > 0 {
			result.ContextPercent = round2(math.Min(100, float64(result.TokensAfter)/float64(window)*100))
		}
		_ = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
			_, uerr := conn.ExecContext(ctx, `UPDATE threads SET context_summary = ?, updated_at_ms = ? WHERE id = ?;`, result.Summary, now, thread.ID)
			return uerr
		})
		result.ContextPercent = m.emitCompactionEvents(ctx, thread, result, window, "native", messageCount, req.Automatic)
		end(slog.String("thread_id", thread.ID), slog.String("method", "native"), slog.Int("tokens_before", tokensBefore), slog.Int("tokens_after", result.TokensAfter))
		return result, nil
	}

	result.Method = "core_summary"
	result.Summary = summary
	result.TokensAfter = estimateTokensForText(summary)
	if result.TokensAfter > tokensBefore && tokensBefore > 0 {
		result.TokensAfter = tokensBefore
	}
	if window > 0 {
		result.ContextPercent = round2(math.Min(100, float64(result.TokensAfter)/float64(window)*100))
	}
	err = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		_, uerr := conn.ExecContext(ctx, `
			UPDATE threads SET context_summary = ?, driver_session_id = NULL, updated_at_ms = ? WHERE id = ?;`,
			result.Summary, now, thread.ID)
		return uerr
	})
	if err != nil {
		end(slog.String("err_code", "ERR_INTERNAL"))
		return CompactThreadResult{}, err
	}
	result.ContextPercent = m.emitCompactionEvents(ctx, thread, result, window, "core_summary", messageCount, req.Automatic)
	_ = previousSummary
	end(slog.String("thread_id", thread.ID), slog.String("method", "core_summary"), slog.Int("tokens_before", tokensBefore), slog.Int("tokens_after", result.TokensAfter))
	return result, nil
}

func (m *SessionManager) emitCompactionEvents(ctx context.Context, thread Thread, result CompactThreadResult, window int, method string, messageCount int, automatic bool) float64 {
	usagePayload := map[string]any{
		"thread_id":                   thread.ID,
		"driver_id":                   thread.DriverID,
		"model":                       thread.Model,
		"context_used_tokens":         result.TokensAfter,
		"context_window":              window,
		"context_percent":             result.ContextPercent,
		"approx":                      false,
		"compacted":                   true,
		"compaction_threshold":        DefaultCompactionThreshold,
		"needs_compaction":            false,
		"input_tokens":                0,
		"output_tokens":               0,
		"cache_read_input_tokens":     0,
		"cache_creation_input_tokens": 0,
		"ttft_ms":                     0,
		"gen_tps":                     0,
		"e2e_tps":                     0,
		"total_duration_ms":           0,
	}
	usage := TurnMetrics{
		ThreadID:            thread.ID,
		DriverID:            thread.DriverID,
		Model:               thread.Model,
		ContextUsedTokens:   result.TokensAfter,
		ContextWindow:       window,
		ContextPercent:      result.ContextPercent,
		CompactionThreshold: DefaultCompactionThreshold,
	}
	m.rememberContextMetrics(thread.ID, usage)
	compactPayload := map[string]any{
		"thread_id":           thread.ID,
		"compacted_at_ms":     result.CompactedAtMs,
		"method":              method,
		"focus_note":          result.FocusNote,
		"summary":             result.Summary,
		"previous_session_id": result.PreviousSession,
		"tokens_before":       result.TokensBefore,
		"tokens_after":        result.TokensAfter,
		"context_percent":     result.ContextPercent,
		"context_window":      window,
		"automatic":           automatic,
		"message_count":       messageCount,
	}
	seq, _ := m.appendEvent(ctx, thread.ID, storage.EventRecord{
		Kind:    EventContextCompacted,
		Payload: mustJSON(compactPayload),
	})
	m.emit(OutboundEvent{Event: EventContextCompacted, ThreadID: thread.ID, TraceID: diag.TraceIDFromContext(ctx), Seq: seq, Data: compactPayload})
	usageSeq, _ := m.appendEvent(ctx, thread.ID, storage.EventRecord{
		Kind:    EventContextUsage,
		Payload: mustJSON(usagePayload),
	})
	m.emit(OutboundEvent{Event: EventContextUsage, ThreadID: thread.ID, TraceID: diag.TraceIDFromContext(ctx), Seq: usageSeq, Data: usagePayload})
	diag.RecordEvent(ctx, "orchestrator", "thread.compact.done",
		slog.String("thread_id", thread.ID),
		slog.String("method", method),
		slog.Int("tokens_before", result.TokensBefore),
		slog.Int("tokens_after", result.TokensAfter),
		slog.Float64("context_percent", result.ContextPercent),
		slog.Bool("automatic", automatic),
	)
	return result.ContextPercent
}

func (m *SessionManager) beginCompaction(threadID string) bool {
	m.ctxMu.Lock()
	defer m.ctxMu.Unlock()
	if m.compacting == nil {
		m.compacting = make(map[string]bool)
	}
	if m.compacting[threadID] {
		return false
	}
	m.compacting[threadID] = true
	return true
}

func (m *SessionManager) endCompaction(threadID string) {
	m.ctxMu.Lock()
	delete(m.compacting, threadID)
	m.ctxMu.Unlock()
}

func (m *SessionManager) loadThreadEvents(ctx context.Context, threadID string) []storage.EventRecord {
	var out []storage.EventRecord
	var after uint64
	for len(out) < 5000 {
		recs, hasMore, err := m.store.Events().ReadAfter(threadID, after, 1000)
		if err != nil || len(recs) == 0 {
			break
		}
		out = append(out, recs...)
		after = recs[len(recs)-1].Seq
		if !hasMore {
			break
		}
	}
	return out
}

func findLastContextUsed(events []storage.EventRecord) int {
	for i := len(events) - 1; i >= 0; i-- {
		if events[i].Kind != EventContextUsage {
			continue
		}
		var p struct {
			Approx            bool `json:"approx"`
			ContextUsedTokens int  `json:"context_used_tokens"`
		}
		if json.Unmarshal(events[i].Payload, &p) == nil && !p.Approx && p.ContextUsedTokens > 0 {
			return p.ContextUsedTokens
		}
	}
	return 0
}

// BuildCompactionSummary generates a deterministic structured summary from persisted events.
func BuildCompactionSummary(thread Thread, events []storage.EventRecord, focusNote string, maxChars int) (previousSummary, summary string, messageCount int) {
	if maxChars <= 0 {
		maxChars = 8000
	}
	var userTexts []string
	turnOrder := make([]string, 0)
	turnAssistant := make(map[string]*strings.Builder)
	toolUpdates := 0
	var prevSummaries []string
	for _, rec := range events {
		switch rec.Kind {
		case EventUserMessage:
			var p struct {
				Text string `json:"text"`
			}
			if json.Unmarshal(rec.Payload, &p) == nil && strings.TrimSpace(p.Text) != "" {
				userTexts = append(userTexts, strings.TrimSpace(p.Text))
				messageCount++
			}
		case EventTurnDelta:
			var p struct {
				Text    string `json:"text"`
				Thought bool   `json:"thought"`
			}
			if json.Unmarshal(rec.Payload, &p) == nil && !p.Thought && p.Text != "" {
				if rec.TurnID != "" {
					b, ok := turnAssistant[rec.TurnID]
					if !ok {
						b = &strings.Builder{}
						turnAssistant[rec.TurnID] = b
						turnOrder = append(turnOrder, rec.TurnID)
					}
					b.WriteString(p.Text)
				}
			}
		case EventToolUpdate:
			toolUpdates++
		case EventContextCompacted:
			var p struct {
				Summary string `json:"summary"`
			}
			if json.Unmarshal(rec.Payload, &p) == nil && strings.TrimSpace(p.Summary) != "" {
				prevSummaries = append(prevSummaries, strings.TrimSpace(p.Summary))
			}
		}
	}
	if len(prevSummaries) > 0 {
		previousSummary = prevSummaries[len(prevSummaries)-1]
	}
	truncate := func(s string, n int) string {
		s = strings.TrimSpace(s)
		r := []rune(s)
		if len(r) <= n {
			return s
		}
		if n <= 1 {
			return string(r[:n])
		}
		return string(r[:n-1]) + "…"
	}

	goal := "(no user messages recorded)"
	if len(userTexts) > 0 {
		goal = truncate(userTexts[0], 1200)
	}
	var recentUsers []string
	start := 0
	if len(userTexts) > 6 {
		start = len(userTexts) - 6
	}
	for _, u := range userTexts[start:] {
		recentUsers = append(recentUsers, "- "+truncate(u, 500))
	}
	var assistantOutcomes []string
	asstStart := 0
	if len(turnOrder) > 4 {
		asstStart = len(turnOrder) - 4
	}
	for _, tid := range turnOrder[asstStart:] {
		if b := turnAssistant[tid]; b != nil && strings.TrimSpace(b.String()) != "" {
			assistantOutcomes = append(assistantOutcomes, "- "+truncate(b.String(), 700))
		}
	}

	render := func(prev string, outcomes []string, users []string) string {
		var b strings.Builder
		b.WriteString("# Compacted Conversation Summary\n")
		b.WriteString("Thread: " + thread.Title + "\n")
		b.WriteString("Driver: " + thread.DriverID + "\n\n")
		b.WriteString("## Original Goal\n" + goal + "\n\n")
		if prev != "" {
			b.WriteString("## Previous Compaction Summary\n" + truncate(prev, 1800) + "\n\n")
		}
		if len(users) > 0 {
			b.WriteString("## Recent User Requests\n")
			for _, u := range users {
				b.WriteString(u + "\n")
			}
			b.WriteString("\n")
		}
		if len(outcomes) > 0 {
			b.WriteString("## Recent Assistant Outcomes\n")
			for _, o := range outcomes {
				b.WriteString(o + "\n")
			}
			b.WriteString("\n")
		}
		b.WriteString(fmt.Sprintf("## Activity\n- %d user messages, %d assistant turns, %d tool updates\n\n", messageCount, len(turnOrder), toolUpdates))
		if focusNote != "" {
			b.WriteString("## Focus for Continuation\n" + truncate(focusNote, 1000) + "\n")
		}
		b.WriteString("\nContinue from this state without repeating completed work. Ask before redoing prior decisions.\n")
		return b.String()
	}
	out := render(previousSummary, assistantOutcomes, recentUsers)
	for len([]rune(out)) > maxChars && len(assistantOutcomes) > 0 {
		assistantOutcomes = assistantOutcomes[1:]
		out = render(previousSummary, assistantOutcomes, recentUsers)
	}
	for len([]rune(out)) > maxChars && len(recentUsers) > 1 {
		recentUsers = recentUsers[1:]
		out = render(previousSummary, assistantOutcomes, recentUsers)
	}
	if len([]rune(out)) > maxChars {
		r := []rune(out)
		out = string(r[:maxChars-1]) + "…"
	}
	return previousSummary, out, messageCount
}

func (m *SessionManager) tryNativeCompact(ctx context.Context, thread Thread, caps DriverCapabilities, focusNote, workDir string) (method, summary string, ok bool) {
	if !caps.SupportsNativeCompact || thread.DriverID != "claude" {
		return "", "", false
	}
	sid := thread.DriverSessionID
	if sid == "" || strings.HasPrefix(sid, "claude-pending-") || strings.HasPrefix(sid, "session_fake") {
		return "", "", false
	}
	spec, err := m.ResolveDriver(ctx, thread.DriverID, workDir)
	if err != nil || spec.Source != "builtin-adapter" {
		return "", "", false
	}
	claudePath := ""
	if m.envResolver != nil {
		if p, lerr := m.envResolver.LookPath("claude"); lerr == nil {
			claudePath = p
		}
	}
	if claudePath == "" {
		return "", "", false
	}
	prompt := "/compact"
	if focusNote != "" {
		prompt += " " + focusNote
	}
	runCtx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	args := []string{"-p", prompt, "--resume", sid, "--output-format", "json", "--strict-mcp-config"}
	cmd := exec.CommandContext(runCtx, claudePath, args...)
	if workDir != "" {
		cmd.Dir = workDir
	}
	cmd.Env = m.buildDriverEnv(nil)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	runErr := cmd.Run()
	if runErr != nil {
		diag.RecordEvent(ctx, "orchestrator", "compact.native",
			slog.String("thread_id", thread.ID), slog.String("err_code", "ERR_NATIVE_COMPACT_FALLBACK"))
		return "", "", false
	}
	var parsed struct {
		IsError  bool            `json:"is_error"`
		Subtype  string          `json:"subtype"`
		Result   string          `json:"result"`
		Usage    json.RawMessage `json:"usage"`
		Messages json.RawMessage `json:"messages"`
	}
	raw := bytes.TrimSpace(stdout.Bytes())
	if err := json.Unmarshal(raw, &parsed); err != nil {
		// Some Claude versions may emit a JSON array of events; take the last object.
		var arr []json.RawMessage
		if aerr := json.Unmarshal(raw, &arr); aerr == nil && len(arr) > 0 {
			if lerr := json.Unmarshal(arr[len(arr)-1], &parsed); lerr != nil {
				return "", "", false
			}
		} else {
			return "", "", false
		}
	}
	if parsed.IsError || (parsed.Subtype != "" && parsed.Subtype != "success") {
		diag.RecordEvent(ctx, "orchestrator", "compact.native",
			slog.String("thread_id", thread.ID), slog.String("err_code", "ERR_NATIVE_COMPACT_ERROR"))
		return "", "", false
	}
	summary = strings.TrimSpace(parsed.Result)
	if summary == "" {
		summary = "Native Claude /compact completed."
	}
	if len([]rune(summary)) > 4000 {
		summary = string([]rune(summary)[:4000]) + "…"
	}
	return "native", summary, true
}

// autoCompactIfNeeded launches threshold-driven compaction after a turn completes.
func (m *SessionManager) autoCompactIfNeeded(threadID string) {
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	if _, err := m.CompactThread(ctx, CompactThreadRequest{ThreadID: threadID, Automatic: true}); err != nil {
		diag.RecordEvent(ctx, "orchestrator", "thread.compact.auto",
			slog.String("thread_id", threadID),
			slog.String("err_code", "ERR_AUTO_COMPACT_SKIPPED"),
		)
	}
}
