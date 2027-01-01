package storage

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"oneagent/internal/id"
)

func TestStoreOpenBackupAndRecovery(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	st, err := Open(ctx, dir)
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	defer st.Close()

	// Verify WAL mode and user_version = 1
	var mode string
	if err := st.Reader().QueryRowContext(ctx, `PRAGMA journal_mode;`).Scan(&mode); err != nil {
		t.Fatalf("PRAGMA journal_mode: %v", err)
	}
	if strings.ToLower(mode) != "wal" {
		t.Fatalf("expected wal mode, got %q", mode)
	}
	var uv int
	if err := st.Reader().QueryRowContext(ctx, `PRAGMA user_version;`).Scan(&uv); err != nil {
		t.Fatalf("PRAGMA user_version: %v", err)
	}
	if uv != CurrentSchemaVersion {
		t.Fatalf("expected user_version=%d, got %d", CurrentSchemaVersion, uv)
	}

	// Insert project, thread, running turn, and pending approval
	now := time.Now().UnixMilli()
	prjID := id.New(id.PrefixProject)
	thrID := id.New(id.PrefixThread)
	trnID := id.New(id.PrefixTurn)
	aprID := id.New(id.PrefixApproval)

	err = st.WithWriteTx(ctx, func(conn *sql.Conn) error {
		if _, err := conn.ExecContext(ctx,
			`INSERT INTO projects(id,name,root_path,is_git_repo,created_at_ms,updated_at_ms) VALUES(?,?,?,1,?,?)`,
			prjID, "oneagent", "/tmp/repo", now, now); err != nil {
			return err
		}
		if _, err := conn.ExecContext(ctx,
			`INSERT INTO threads(id,project_id,title,driver_id,workspace_path,created_at_ms,updated_at_ms) VALUES(?,?,?,?,?,?,?)`,
			thrID, prjID, "Test Thread", "claude", "/tmp/repo", now, now); err != nil {
			return err
		}
		if _, err := conn.ExecContext(ctx,
			`INSERT INTO turns(id,thread_id,trace_id,state,started_at_ms) VALUES(?,?,?,'approval_pending',?)`,
			trnID, thrID, "00-trace", now); err != nil {
			return err
		}
		if _, err := conn.ExecContext(ctx,
			`INSERT INTO approval_requests(id,turn_id,thread_id,driver_id,tool_name,action_summary,raw_payload_json,state,expires_at_ms,created_at_ms)
			 VALUES(?,?,?,?,?,?,?,'pending',?,?)`,
			aprID, trnID, thrID, "claude", "Bash", "go test", `{}`, now+45000, now); err != nil {
			return err
		}
		return nil
	})
	if err != nil {
		t.Fatalf("seed rows: %v", err)
	}

	// Test VACUUM INTO online backup
	bak := filepath.Join(dir, "control.db.bak.test")
	if err := BackupOnline(ctx, st.Writer(), bak); err != nil {
		t.Fatalf("BackupOnline: %v", err)
	}
	if fi, err := os.Stat(bak); err != nil || fi.Size() == 0 {
		t.Fatalf("expected non-empty backup file, err=%v", err)
	}

	// Test crash-restart recovery convergence
	sum, err := st.RecoverAfterRestart(ctx)
	if err != nil {
		t.Fatalf("RecoverAfterRestart: %v", err)
	}
	if sum.InterruptedTurns != 1 || sum.CancelledApproval != 1 {
		t.Fatalf("unexpected recovery summary: %+v", sum)
	}
}

func TestEventLogAppendTruncateAndPaginate(t *testing.T) {
	dir := t.TempDir()
	el := NewEventLogStore(dir)
	thrID := id.New(id.PrefixThread)
	trnID := id.New(id.PrefixTurn)

	for i := uint64(1); i <= 5; i++ {
		if err := el.Append(thrID, EventRecord{
			Seq:     i,
			TurnID:  trnID,
			Kind:    "text_delta",
			TsMs:    int64(1000 + i),
			Payload: json.RawMessage(`{"text":"chunk"}`),
		}); err != nil {
			t.Fatalf("Append %d: %v", i, err)
		}
	}
	// Oversized payload > 256 KiB should be truncated cleanly
	big := `"` + strings.Repeat("A", MaxEventPayloadBytes+512) + `"`
	if err := el.Append(thrID, EventRecord{
		Seq:     6,
		TurnID:  trnID,
		Kind:    "tool_output",
		TsMs:    2000,
		Payload: json.RawMessage(big),
	}); err != nil {
		t.Fatalf("Append oversized: %v", err)
	}

	recs, hasMore, err := el.ReadAfter(thrID, 2, 2)
	if err != nil {
		t.Fatalf("ReadAfter: %v", err)
	}
	if !hasMore || len(recs) != 2 || recs[0].Seq != 3 || recs[1].Seq != 4 {
		t.Fatalf("unexpected page: hasMore=%v len=%d recs=%+v", hasMore, len(recs), recs)
	}
	recs2, hasMore2, err := el.ReadAfter(thrID, 5, 10)
	if err != nil {
		t.Fatalf("ReadAfter tail: %v", err)
	}
	if hasMore2 || len(recs2) != 1 || !strings.Contains(string(recs2[0].Payload), `"truncated":true`) {
		t.Fatalf("expected truncated payload at seq 6, got %+v", recs2)
	}
}

func TestMigrationV1ToV2RetryWithStaleBackup(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "control.db")

	// Seed a v1 database with one project row.
	db, err := openPool(ctx, dbPath, 1)
	if err != nil {
		t.Fatalf("openPool: %v", err)
	}
	if _, err := db.ExecContext(ctx, schemaV1DDL); err != nil {
		t.Fatalf("schemaV1DDL: %v", err)
	}
	if _, err := db.ExecContext(ctx, `PRAGMA user_version = 1;`); err != nil {
		t.Fatalf("set user_version 1: %v", err)
	}
	now := time.Now().UnixMilli()
	if _, err := db.ExecContext(ctx,
		`INSERT INTO projects(id,name,root_path,is_git_repo,created_at_ms,updated_at_ms) VALUES(?,?,?,1,?,?)`,
		"prj_legacy", "legacy", "/tmp/repo", now, now); err != nil {
		t.Fatalf("insert project: %v", err)
	}
	if err := db.Close(); err != nil {
		t.Fatalf("close v1 db: %v", err)
	}
	// Simulate a leftover backup from an interrupted earlier migration attempt.
	stale := dbPath + ".bak.1"
	if err := os.WriteFile(stale, []byte("stale-backup"), 0o600); err != nil {
		t.Fatal(err)
	}

	st, err := Open(ctx, dir)
	if err != nil {
		t.Fatalf("Open over stale backup: %v", err)
	}
	defer st.Close()

	var uv int
	if err := st.Reader().QueryRowContext(ctx, `PRAGMA user_version;`).Scan(&uv); err != nil {
		t.Fatalf("user_version: %v", err)
	}
	if uv != CurrentSchemaVersion {
		t.Fatalf("user_version = %d, want %d", uv, CurrentSchemaVersion)
	}
	var count int
	if err := st.Reader().QueryRowContext(ctx, `SELECT COUNT(*) FROM projects WHERE id = 'prj_legacy';`).Scan(&count); err != nil || count != 1 {
		t.Fatalf("legacy project missing after migration: count=%d err=%v", count, err)
	}
	if _, err := st.Reader().ExecContext(ctx, `SELECT COUNT(*) FROM diff_comments;`); err != nil {
		t.Fatalf("diff_comments table missing: %v", err)
	}
	if fi, err := os.Stat(stale); err != nil || fi.Size() < 100 {
		t.Fatalf("fresh pre-migration backup missing/small: fi=%v err=%v", fi, err)
	}
}
