package diag

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"log/slog"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	// DefaultMaxFileBytes triggers log rotation once daemon-debug.jsonl exceeds 10 MiB.
	DefaultMaxFileBytes int64 = 10 * 1024 * 1024
	// DefaultMaxFiles caps total files on disk (active + rotated backups) at 3.
	DefaultMaxFiles = 3
)

// Config controls the global diagnostic tracer.
type Config struct {
	Enabled      bool
	DataDir      string
	FileName     string // defaults to "daemon-debug.jsonl"
	Stderr       io.Writer
	MaxFileBytes int64
	MaxFiles     int
}

type traceIDCtxKey struct{}

var (
	enabledFlag atomic.Bool
	stateMu     sync.RWMutex
	activeLog   *slog.Logger
	activeRot   *rotatingFileWriter
)

// noopEnd is returned by StartSpan when debug tracing is disabled (zero heap allocation).
func noopEnd(...slog.Attr) {}

func init() {
	if EnvEnabled() {
		Configure(Config{
			Enabled: true,
			Stderr:  os.Stderr,
		})
	}
}

// EnvEnabled reports whether ONEAGENT_DEBUG enables debug tracing.
func EnvEnabled() bool {
	v := strings.TrimSpace(strings.ToLower(os.Getenv("ONEAGENT_DEBUG")))
	return v == "1" || v == "true" || v == "yes" || v == "on"
}

// Enabled reports whether debug tracing is currently active.
// Uses a single atomic load so disabled Release paths incur virtually zero overhead.
func Enabled() bool {
	return enabledFlag.Load()
}

// Configure initializes or disables global debug tracing.
// When cfg.Enabled is false, no files or directories are created and all spans become no-ops.
func Configure(cfg Config) error {
	stateMu.Lock()
	defer stateMu.Unlock()

	if activeRot != nil {
		_ = activeRot.Close()
		activeRot = nil
	}
	activeLog = nil

	if !cfg.Enabled {
		enabledFlag.Store(false)
		return nil
	}

	var writers []io.Writer
	if cfg.Stderr != nil {
		writers = append(writers, cfg.Stderr)
	}

	if cfg.DataDir != "" {
		fileName := cfg.FileName
		if fileName == "" {
			fileName = "daemon-debug.jsonl"
		}
		maxBytes := cfg.MaxFileBytes
		if maxBytes <= 0 {
			maxBytes = DefaultMaxFileBytes
		}
		maxFiles := cfg.MaxFiles
		if maxFiles <= 0 {
			maxFiles = DefaultMaxFiles
		}
		logPath := filepath.Join(cfg.DataDir, "logs", fileName)
		rot, err := newRotatingFileWriter(logPath, maxBytes, maxFiles)
		if err != nil {
			enabledFlag.Store(false)
			return err
		}
		activeRot = rot
		writers = append(writers, rot)
	}

	var out io.Writer = io.Discard
	switch len(writers) {
	case 1:
		out = writers[0]
	case 2:
		out = io.MultiWriter(writers...)
	}

	handler := slog.NewJSONHandler(out, &slog.HandlerOptions{
		Level: slog.LevelDebug,
		ReplaceAttr: func(groups []string, a slog.Attr) slog.Attr {
			switch a.Key {
			case slog.TimeKey:
				if t, ok := a.Value.Any().(time.Time); ok {
					return slog.Int64("ts_ms", t.UnixMilli())
				}
				return slog.Int64("ts_ms", time.Now().UnixMilli())
			case slog.LevelKey, slog.MessageKey:
				// Keep output compact and aligned with macOS JSONL schema.
				return slog.Attr{}
			}
			return RedactAttr(a)
		},
	})
	activeLog = slog.New(handler)
	enabledFlag.Store(true)
	return nil
}

// Close flushes and closes any open diagnostic log file and disables tracing.
func Close() {
	stateMu.Lock()
	defer stateMu.Unlock()
	enabledFlag.Store(false)
	activeLog = nil
	if activeRot != nil {
		_ = activeRot.Close()
		activeRot = nil
	}
}

// NewTraceID creates a compact random trace identifier (`trc_<16hex>`).
func NewTraceID() string {
	var raw [8]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return fmt.Sprintf("trc_%016x", time.Now().UnixNano())
	}
	return "trc_" + hex.EncodeToString(raw[:])
}

// ContextWithTraceID attaches traceID to ctx.
func ContextWithTraceID(ctx context.Context, traceID string) context.Context {
	if traceID == "" {
		return ctx
	}
	return context.WithValue(ctx, traceIDCtxKey{}, traceID)
}

// TraceIDFromContext extracts a trace_id from ctx, or returns empty string if absent.
func TraceIDFromContext(ctx context.Context) string {
	if ctx == nil {
		return ""
	}
	if v, ok := ctx.Value(traceIDCtxKey{}).(string); ok {
		return v
	}
	return ""
}

// EnsureTraceID returns ctx carrying a non-empty trace_id when debug is enabled (or if already present).
func EnsureTraceID(ctx context.Context) (context.Context, string) {
	if id := TraceIDFromContext(ctx); id != "" {
		return ctx, id
	}
	if !Enabled() {
		return ctx, ""
	}
	id := NewTraceID()
	return ContextWithTraceID(ctx, id), id
}

// RoundMS converts d to milliseconds rounded to 0.01ms precision.
func RoundMS(d time.Duration) float64 {
	return math.Round(float64(d.Microseconds())/10.0) / 100.0
}

// StartSpan begins a timed span for (layer, op).
// When debug tracing is disabled, returns a static no-op closure with zero heap allocation.
func StartSpan(ctx context.Context, layer, op string) func(attrs ...slog.Attr) {
	if !enabledFlag.Load() {
		return noopEnd
	}
	start := time.Now()
	traceID := TraceIDFromContext(ctx)
	return func(attrs ...slog.Attr) {
		if !enabledFlag.Load() {
			return
		}
		durMs := RoundMS(time.Since(start))
		emit(layer, op, traceID, durMs, true, attrs...)
	}
}

// RecordEvent emits a point-in-time diagnostic event (no-op when disabled).
func RecordEvent(ctx context.Context, layer, op string, attrs ...slog.Attr) {
	if !enabledFlag.Load() {
		return
	}
	emit(layer, op, TraceIDFromContext(ctx), 0, false, attrs...)
}

func emit(layer, op, traceID string, durMs float64, includeDur bool, extra ...slog.Attr) {
	stateMu.RLock()
	logger := activeLog
	stateMu.RUnlock()
	if logger == nil {
		return
	}
	attrs := make([]slog.Attr, 0, len(extra)+5)
	attrs = append(attrs,
		slog.String("source", "go"),
		slog.String("layer", layer),
		slog.String("op", op),
	)
	if traceID != "" {
		attrs = append(attrs, slog.String("trace_id", traceID))
	}
	if includeDur {
		attrs = append(attrs, slog.Float64("dur_ms", durMs))
	}
	for _, a := range extra {
		if a.Key != "" {
			attrs = append(attrs, a)
		}
	}
	logger.LogAttrs(context.Background(), slog.LevelInfo, "span", attrs...)
}

// MaskSecret replaces secret text with a length-preserving redacted placeholder.
func MaskSecret(val string) string {
	return "[REDACTED len=" + strconv.Itoa(len(val)) + "]"
}

var sensitiveKeyFragments = []string{
	"ipc_boot_token",
	"boot_token",
	"mcp_lease_token",
	"lease_token",
	"access_token",
	"refresh_token",
	"session_token",
	"auth_token",
	"api_key",
	"apikey",
	"secret",
	"password",
	"passwd",
	"credential",
	"private_key",
	"authorization",
	"cookie",
	"docker_auth",
}

// IsSensitiveKey reports whether a log attribute key likely carries a secret value.
func IsSensitiveKey(key string) bool {
	lk := strings.ToLower(strings.TrimSpace(key))
	if lk == "" {
		return false
	}
	if lk == "token" || lk == "env" || lk == "raw_env" {
		return true
	}
	for _, frag := range sensitiveKeyFragments {
		if strings.Contains(lk, frag) {
			return true
		}
	}
	return false
}

// RedactAttr ensures no secret key/value (boot tokens, lease tokens, sensitive env vars) is ever logged verbatim.
func RedactAttr(a slog.Attr) slog.Attr {
	if IsSensitiveKey(a.Key) {
		valStr := a.Value.String()
		return slog.String(a.Key, MaskSecret(valStr))
	}
	if a.Value.Kind() == slog.KindString {
		s := a.Value.String()
		if containsSecretValue(s) {
			return slog.String(a.Key, MaskSecret(s))
		}
	}
	return a
}

func containsSecretValue(s string) bool {
	if len(s) < 12 {
		return false
	}
	if strings.Contains(s, "oal_") && len(s) >= 20 {
		return true
	}
	if strings.Contains(s, "ONEAGENT_SECRET_") ||
		strings.Contains(s, "ONEAGENT_IPC_BOOT_TOKEN=") ||
		strings.Contains(s, "ONEAGENT_MCP_LEASE_TOKEN=") ||
		strings.Contains(s, "AWS_SECRET_ACCESS_KEY=") ||
		strings.Contains(s, "GITHUB_TOKEN=") {
		return true
	}
	// Guard against raw 64-char hex 256-bit boot tokens accidentally placed in free-form strings.
	if len(s) == 64 && isAllHex(s) {
		return true
	}
	return false
}

func isAllHex(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

// rotatingFileWriter appends to path with 0600 permissions and rotates once size exceeds maxBytes,
// keeping at most maxFiles total files on disk (active + maxFiles-1 rotated backups).
type rotatingFileWriter struct {
	mu       sync.Mutex
	path     string
	maxBytes int64
	maxFiles int
	file     *os.File
	size     int64
}

func newRotatingFileWriter(path string, maxBytes int64, maxFiles int) (*rotatingFileWriter, error) {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("mkdir log dir: %w", err)
	}
	_ = os.Chmod(dir, 0o700)

	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return nil, fmt.Errorf("open debug log: %w", err)
	}
	_ = os.Chmod(path, 0o600)

	var curSize int64
	if fi, err := f.Stat(); err == nil {
		curSize = fi.Size()
	}
	if maxFiles < 1 {
		maxFiles = 1
	}
	return &rotatingFileWriter{
		path:     path,
		maxBytes: maxBytes,
		maxFiles: maxFiles,
		file:     f,
		size:     curSize,
	}, nil
}

func (w *rotatingFileWriter) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()

	if w.file == nil {
		return 0, os.ErrClosed
	}
	if w.maxBytes > 0 && w.size+int64(len(p)) > w.maxBytes && w.size > 0 {
		if err := w.rotateLocked(); err != nil {
			return 0, err
		}
	}
	n, err := w.file.Write(p)
	w.size += int64(n)
	return n, err
}

func (w *rotatingFileWriter) rotateLocked() error {
	if w.file != nil {
		_ = w.file.Close()
		w.file = nil
	}

	maxBackups := w.maxFiles - 1
	if maxBackups <= 0 {
		_ = os.Remove(w.path)
	} else {
		// Remove oldest backup exceeding maxBackups.
		oldest := fmt.Sprintf("%s.%d", w.path, maxBackups)
		_ = os.Remove(oldest)
		for i := maxBackups - 1; i >= 1; i-- {
			src := fmt.Sprintf("%s.%d", w.path, i)
			dst := fmt.Sprintf("%s.%d", w.path, i+1)
			if _, err := os.Stat(src); err == nil {
				_ = os.Rename(src, dst)
			}
		}
		if _, err := os.Stat(w.path); err == nil {
			_ = os.Rename(w.path, w.path+".1")
		}
	}

	f, err := os.OpenFile(w.path, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	_ = os.Chmod(w.path, 0o600)
	w.file = f
	w.size = 0
	return nil
}

func (w *rotatingFileWriter) Close() error {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.file == nil {
		return nil
	}
	err := w.file.Close()
	w.file = nil
	return err
}
