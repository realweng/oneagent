package diag_test

import (
	"bytes"
	"context"
	"encoding/json"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"oneagent/internal/diag"
)

func TestDisabledDebugWritesZeroFilesAndZeroAllocs(t *testing.T) {
	dir := t.TempDir()
	if err := diag.Configure(diag.Config{Enabled: false, DataDir: dir}); err != nil {
		t.Fatalf("Configure disabled: %v", err)
	}
	t.Cleanup(diag.Close)

	if diag.Enabled() {
		t.Fatal("expected diag.Enabled() == false")
	}

	ctx := diag.ContextWithTraceID(context.Background(), "trc_disabled_test")
	allocs := testing.AllocsPerRun(100, func() {
		end := diag.StartSpan(ctx, "ipc", "daemon.status")
		end()
	})
	if allocs != 0 {
		t.Fatalf("expected 0 allocs/op when disabled, got %.2f", allocs)
	}

	logsDir := filepath.Join(dir, "logs")
	if _, err := os.Stat(logsDir); !os.IsNotExist(err) {
		t.Fatalf("expected no logs directory created when disabled, stat err=%v", err)
	}
}

func TestTraceIDPropagationRedactionAndDualOutput(t *testing.T) {
	dir := t.TempDir()
	var stderrBuf bytes.Buffer
	if err := diag.Configure(diag.Config{
		Enabled: true,
		DataDir: dir,
		Stderr:  &stderrBuf,
	}); err != nil {
		t.Fatalf("Configure enabled: %v", err)
	}
	t.Cleanup(diag.Close)

	if !diag.Enabled() {
		t.Fatal("expected diag.Enabled() == true")
	}

	traceID := diag.NewTraceID()
	if !strings.HasPrefix(traceID, "trc_") || len(traceID) != 20 {
		t.Fatalf("unexpected trace_id format: %q", traceID)
	}
	ctx := diag.ContextWithTraceID(context.Background(), traceID)
	if got := diag.TraceIDFromContext(ctx); got != traceID {
		t.Fatalf("TraceIDFromContext = %q, want %q", got, traceID)
	}

	bootSecret := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	leaseSecret := "oal_deadbeef0123456789abcdef0123456789"
	envSecret := "AWS_SECRET_ACCESS_KEY=super_secret_aws_value"

	end := diag.StartSpan(ctx, "ipc", "token.issue")
	time.Sleep(2 * time.Millisecond)
	end(
		slog.Int("bytes_in", 128),
		slog.Int("bytes_out", 256),
		slog.String("ipc_boot_token", bootSecret),
		slog.String("mcp_lease_token", leaseSecret),
		slog.String("free_text_lease", "bearer "+leaseSecret),
		slog.String("free_text_boot", bootSecret),
		slog.String("raw_env", envSecret),
		slog.String("note_with_env", envSecret),
		slog.String("err_code", "ERR_UNAUTHENTICATED"),
	)

	// Verify both stderr and daemon-debug.jsonl received the line and redacted all secrets.
	logPath := filepath.Join(dir, "logs", "daemon-debug.jsonl")
	fi, err := os.Stat(logPath)
	if err != nil {
		t.Fatalf("stat daemon-debug.jsonl: %v", err)
	}
	// Windows has no Unix mode bits (privacy comes from the user-profile ACL).
	if runtime.GOOS != "windows" && fi.Mode().Perm() != 0o600 {
		t.Fatalf("daemon-debug.jsonl mode = %o, want 0600", fi.Mode().Perm())
	}

	fileBytes, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf("read daemon-debug.jsonl: %v", err)
	}

	for name, raw := range map[string]string{
		"stderr": stderrBuf.String(),
		"file":   string(fileBytes),
	} {
		if strings.Contains(raw, bootSecret) || strings.Contains(raw, leaseSecret) || strings.Contains(raw, "super_secret_aws_value") {
			t.Fatalf("%s leaked secret material: %s", name, raw)
		}
		var rec map[string]any
		if err := json.Unmarshal([]byte(strings.TrimSpace(raw)), &rec); err != nil {
			t.Fatalf("%s invalid jsonl (%q): %v", name, raw, err)
		}
		if rec["trace_id"] != traceID {
			t.Fatalf("%s trace_id = %v, want %q", name, rec["trace_id"], traceID)
		}
		if rec["layer"] != "ipc" || rec["op"] != "token.issue" {
			t.Fatalf("%s unexpected layer/op: %+v", name, rec)
		}
		if rec["err_code"] != "ERR_UNAUTHENTICATED" {
			t.Fatalf("%s err_code = %v", name, rec["err_code"])
		}
		dur, ok := rec["dur_ms"].(float64)
		if !ok || dur < 1.0 {
			t.Fatalf("%s dur_ms = %v, expected >= 1.0ms", name, rec["dur_ms"])
		}
		if ts, ok := rec["ts_ms"].(float64); !ok || ts <= 0 {
			t.Fatalf("%s missing valid ts_ms: %v", name, rec["ts_ms"])
		}
		if tok, _ := rec["ipc_boot_token"].(string); !strings.HasPrefix(tok, "[REDACTED len=") {
			t.Fatalf("%s ipc_boot_token not masked: %q", name, tok)
		}
	}
}

func TestRotatingLogCapsFileCountAtMaxFiles(t *testing.T) {
	dir := t.TempDir()
	if err := diag.Configure(diag.Config{
		Enabled:      true,
		DataDir:      dir,
		MaxFileBytes: 512,
		MaxFiles:     3,
	}); err != nil {
		t.Fatalf("Configure: %v", err)
	}
	t.Cleanup(diag.Close)

	ctx := diag.ContextWithTraceID(context.Background(), "trc_rotate_test")
	payload := strings.Repeat("x", 180)
	for i := 0; i < 40; i++ {
		end := diag.StartSpan(ctx, "storage", "sqlite.write_tx")
		end(slog.String("detail", payload), slog.Int("seq", i))
	}

	entries, err := os.ReadDir(filepath.Join(dir, "logs"))
	if err != nil {
		t.Fatalf("ReadDir logs: %v", err)
	}
	if len(entries) > 3 {
		t.Fatalf("expected at most 3 rotated log files, got %d", len(entries))
	}
	if len(entries) < 2 {
		t.Fatalf("expected rotation to produce >= 2 files, got %d", len(entries))
	}
}

func TestRoundMSPrecision(t *testing.T) {
	if got := diag.RoundMS(1234 * time.Microsecond); got != 1.23 {
		t.Fatalf("RoundMS(1234us) = %v, want 1.23", got)
	}
	if got := diag.RoundMS(1236 * time.Microsecond); got != 1.24 {
		t.Fatalf("RoundMS(1236us) = %v, want 1.24", got)
	}
}
