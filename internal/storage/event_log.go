package storage

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"oneagent/internal/diag"
)

// MaxEventPayloadBytes enforces the 256 KiB per-EventItem ceiling.
const MaxEventPayloadBytes = 256 * 1024

// EventRecord is a single line in events/<thread_id>.ndjson.
type EventRecord struct {
	Seq     uint64          `json:"seq"`
	TurnID  string          `json:"turn_id"`
	Kind    string          `json:"kind"`
	TsMs    int64           `json:"ts_ms"`
	Payload json.RawMessage `json:"payload"`
}

// EventLogStore manages per-Thread append-only NDJSON event logs.
type EventLogStore struct {
	dir   string
	mu    sync.Mutex
	locks map[string]*sync.Mutex
}

func NewEventLogStore(dir string) *EventLogStore {
	return &EventLogStore{
		dir:   dir,
		locks: make(map[string]*sync.Mutex),
	}
}

func (e *EventLogStore) threadLock(threadID string) *sync.Mutex {
	e.mu.Lock()
	defer e.mu.Unlock()
	l, ok := e.locks[threadID]
	if !ok {
		l = &sync.Mutex{}
		e.locks[threadID] = l
	}
	return l
}

func (e *EventLogStore) filePath(threadID string) (string, error) {
	if threadID == "" || strings.ContainsAny(threadID, `/\`) || strings.Contains(threadID, "..") {
		return "", fmt.Errorf("invalid thread_id for event log: %q", threadID)
	}
	return filepath.Join(e.dir, threadID+".ndjson"), nil
}

// Append writes one event line to events/<thread_id>.ndjson, truncating oversized payloads cleanly.
func (e *EventLogStore) Append(threadID string, rec EventRecord) error {
	return e.AppendContext(context.Background(), threadID, rec)
}

// AppendContext writes one event line carrying ctx trace_id for diagnostic timing.
func (e *EventLogStore) AppendContext(ctx context.Context, threadID string, rec EventRecord) error {
	debugOn := diag.Enabled()
	var start time.Time
	if debugOn {
		start = time.Now()
	}

	p, err := e.filePath(threadID)
	if err != nil {
		return err
	}
	if len(rec.Payload) == 0 {
		rec.Payload = json.RawMessage(`{}`)
	}
	if len(rec.Payload) > MaxEventPayloadBytes {
		trunc, _ := json.Marshal(map[string]any{
			"truncated":      true,
			"original_bytes": len(rec.Payload),
			"preview":        string(rec.Payload[:1024]),
		})
		rec.Payload = trunc
	}
	line, err := json.Marshal(rec)
	if err != nil {
		return err
	}
	line = append(line, '\n')

	l := e.threadLock(threadID)
	l.Lock()
	defer l.Unlock()

	f, err := os.OpenFile(p, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		if debugOn {
			e.emitAppendDiag(ctx, start, len(line), err)
		}
		return err
	}
	defer f.Close()
	_, err = f.Write(line)
	if debugOn {
		e.emitAppendDiag(ctx, start, len(line), err)
	}
	return err
}

func (e *EventLogStore) emitAppendDiag(ctx context.Context, start time.Time, bytesOut int, err error) {
	durMs := diag.RoundMS(time.Since(start))
	attrs := []slog.Attr{
		slog.Float64("dur_ms", durMs),
		slog.Int("bytes_out", bytesOut),
	}
	if durMs > 20.0 {
		attrs = append(attrs, slog.Bool("slow", true))
	}
	if err != nil {
		attrs = append(attrs, slog.String("err_code", "ERR_EVENT_LOG_APPEND"))
	}
	diag.RecordEvent(ctx, "storage", "event_log.append", attrs...)
}

// LastSeq returns the highest event seq persisted in the thread's NDJSON log (0 if none).
func (e *EventLogStore) LastSeq(threadID string) (uint64, error) {
	p, err := e.filePath(threadID)
	if err != nil {
		return 0, err
	}
	l := e.threadLock(threadID)
	l.Lock()
	defer l.Unlock()
	f, err := os.Open(p)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return 0, nil
		}
		return 0, err
	}
	defer f.Close()
	var maxSeq uint64
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), MaxEventPayloadBytes+64*1024)
	for sc.Scan() {
		raw := sc.Bytes()
		if len(raw) == 0 {
			continue
		}
		var rec EventRecord
		if err := json.Unmarshal(raw, &rec); err != nil {
			continue
		}
		if rec.Seq > maxSeq {
			maxSeq = rec.Seq
		}
	}
	if err := sc.Err(); err != nil {
		return 0, err
	}
	return maxSeq, nil
}

// ReadAfter returns up to limit events with seq > afterSeq and whether more exist.
func (e *EventLogStore) ReadAfter(threadID string, afterSeq uint64, limit int) ([]EventRecord, bool, error) {
	p, err := e.filePath(threadID)
	if err != nil {
		return nil, false, err
	}
	if limit <= 0 {
		limit = 200
	}

	l := e.threadLock(threadID)
	l.Lock()
	defer l.Unlock()

	f, err := os.Open(p)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, false, nil
		}
		return nil, false, err
	}
	defer f.Close()

	var out []EventRecord
	hasMore := false
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), MaxEventPayloadBytes+64*1024)
	for sc.Scan() {
		raw := sc.Bytes()
		if len(raw) == 0 {
			continue
		}
		var rec EventRecord
		if err := json.Unmarshal(raw, &rec); err != nil {
			continue
		}
		if rec.Seq <= afterSeq {
			continue
		}
		if len(out) >= limit {
			hasMore = true
			break
		}
		out = append(out, rec)
	}
	if err := sc.Err(); err != nil {
		return nil, false, err
	}
	return out, hasMore, nil
}
