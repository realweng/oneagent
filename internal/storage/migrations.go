package storage

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"path/filepath"
)

const CurrentSchemaVersion = 5

const schemaV1DDL = `
CREATE TABLE IF NOT EXISTS projects (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    root_path TEXT NOT NULL UNIQUE,
    is_git_repo INTEGER NOT NULL DEFAULT 0,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS threads (
    id TEXT PRIMARY KEY,
    project_id TEXT REFERENCES projects(id) ON DELETE SET NULL,
    title TEXT NOT NULL,
    driver_id TEXT NOT NULL,
    driver_session_id TEXT,
    workspace_path TEXT NOT NULL,
    worktree_path TEXT,
    worktree_branch TEXT,
    base_commit_sha TEXT,
    is_archived INTEGER NOT NULL DEFAULT 0,
    last_event_seq INTEGER NOT NULL DEFAULT 0,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_threads_project_updated ON threads(project_id, is_archived, updated_at_ms DESC);

CREATE TABLE IF NOT EXISTS turns (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    trace_id TEXT NOT NULL,
    root_run_id TEXT,
    parent_lease_id TEXT,
    depth INTEGER NOT NULL DEFAULT 0,
    state TEXT NOT NULL CHECK (state IN (
        'running','approval_pending','approval_timed_out',
        'completed','cancelled_by_user','failed_adapter_crash',
        'failed_limit_exceeded','interrupted_daemon_restart'
    )),
    started_at_ms INTEGER NOT NULL,
    ended_at_ms INTEGER
);
CREATE INDEX IF NOT EXISTS idx_turns_thread_state ON turns(thread_id, state);

CREATE TABLE IF NOT EXISTS approval_requests (
    id TEXT PRIMARY KEY,
    turn_id TEXT NOT NULL REFERENCES turns(id) ON DELETE CASCADE,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    driver_id TEXT NOT NULL,
    tool_name TEXT NOT NULL,
    action_summary TEXT NOT NULL,
    target_path TEXT,
    raw_payload_json TEXT NOT NULL,
    state TEXT NOT NULL CHECK (state IN (
        'pending','approved','denied_by_user','denied_timeout',
        'cancelled_by_user','cancelled_adapter_eof','cancelled_daemon_restart'
    )),
    expires_at_ms INTEGER NOT NULL,
    resolved_by TEXT,
    created_at_ms INTEGER NOT NULL,
    resolved_at_ms INTEGER
);
CREATE INDEX IF NOT EXISTS idx_approvals_state_expires ON approval_requests(state, expires_at_ms);

CREATE TABLE IF NOT EXISTS runtime_leases (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('process_tree','worktree','mcp_server')),
    pid INTEGER,
    pgid INTEGER,
    process_start_ms INTEGER,
    resource_path TEXT,
    state TEXT NOT NULL CHECK (state IN ('active','released','dirty_retained')),
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_leases_state_kind ON runtime_leases(state, kind);

CREATE TABLE IF NOT EXISTS mcp_servers (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    transport TEXT NOT NULL CHECK (transport IN ('stdio')),
    command TEXT NOT NULL,
    args_json TEXT NOT NULL DEFAULT '[]',
    env_json TEXT NOT NULL DEFAULT '{}',
    enabled INTEGER NOT NULL DEFAULT 0,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS mcp_tokens (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    token_sha256 TEXT NOT NULL UNIQUE,
    allowed_repo_paths_json TEXT NOT NULL,
    max_depth INTEGER NOT NULL DEFAULT 2,
    max_turns INTEGER NOT NULL DEFAULT 50,
    run_ttl_sec INTEGER NOT NULL DEFAULT 1800,
    approval_ttl_sec INTEGER NOT NULL DEFAULT 45,
    read_only INTEGER NOT NULL DEFAULT 0,
    revoked_at_ms INTEGER,
    expires_at_ms INTEGER,
    created_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS doctor_snapshots (
    driver_id TEXT PRIMARY KEY,
    executable_path TEXT,
    cli_version TEXT,
    ready INTEGER NOT NULL DEFAULT 0,
    supports_permission_interception INTEGER NOT NULL DEFAULT 0,
    supports_mcp_injection INTEGER NOT NULL DEFAULT 0,
    diagnostic_message TEXT,
    checked_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS settings (
    key TEXT PRIMARY KEY,
    value_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);
`

// schemaV2DDL adds persisted inline git-diff review comments (one-click fix prompt assembly).
const schemaV2DDL = `
CREATE TABLE IF NOT EXISTS diff_comments (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    file_path TEXT NOT NULL,
    line_number INTEGER NOT NULL,
    author TEXT NOT NULL,
    body TEXT NOT NULL,
    state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open','sent','resolved')),
    created_at_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_diff_comments_thread ON diff_comments(thread_id, file_path, line_number, created_at_ms);
`

// schemaV3DDL persists the trace id on approval rows for audit/recovery correlation.
const schemaV3DDL = `
ALTER TABLE approval_requests ADD COLUMN trace_id TEXT;
`

// schemaV4DDL adds per-turn capability configuration and token/TPS metrics, thread-level
// hot-switch config defaults, and the preserved compaction summary for a fresh session segment.
const schemaV4DDL = `
ALTER TABLE turns ADD COLUMN model TEXT;
ALTER TABLE turns ADD COLUMN effort TEXT;
ALTER TABLE turns ADD COLUMN permission_mode TEXT;
ALTER TABLE turns ADD COLUMN input_tokens INTEGER;
ALTER TABLE turns ADD COLUMN output_tokens INTEGER;
ALTER TABLE turns ADD COLUMN cache_read_tokens INTEGER;
ALTER TABLE turns ADD COLUMN ttft_ms INTEGER;
ALTER TABLE turns ADD COLUMN gen_tps REAL;
ALTER TABLE threads ADD COLUMN model TEXT;
ALTER TABLE threads ADD COLUMN effort TEXT;
ALTER TABLE threads ADD COLUMN permission_mode TEXT;
ALTER TABLE threads ADD COLUMN context_summary TEXT;
`

// schemaV5DDL adds cross-driver handoff segments, subagent tree metadata on threads,
// and turn-level git checkpoint metadata.
const schemaV5DDL = `
ALTER TABLE threads ADD COLUMN parent_thread_id TEXT;
ALTER TABLE threads ADD COLUMN role TEXT NOT NULL DEFAULT 'primary';
ALTER TABLE threads ADD COLUMN isolation_mode TEXT;
CREATE INDEX IF NOT EXISTS idx_threads_parent ON threads(parent_thread_id, created_at_ms);

CREATE TABLE IF NOT EXISTS thread_driver_segments (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    from_driver_id TEXT NOT NULL,
    to_driver_id TEXT NOT NULL,
    capsule_json TEXT NOT NULL,
    capsule_bytes INTEGER NOT NULL,
    breakpoint TEXT,
    created_at_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_driver_segments_thread ON thread_driver_segments(thread_id, created_at_ms);

CREATE TABLE IF NOT EXISTS turn_checkpoints (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    turn_id TEXT NOT NULL,
    ref TEXT NOT NULL,
    commit_sha TEXT NOT NULL,
    tree_sha TEXT,
    parent_sha TEXT,
    label TEXT NOT NULL DEFAULT '',
    diff_stat TEXT NOT NULL DEFAULT '',
    created_at_ms INTEGER NOT NULL,
    restored_at_ms INTEGER
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_turn_checkpoints_thread_turn ON turn_checkpoints(thread_id, turn_id);
CREATE INDEX IF NOT EXISTS idx_turn_checkpoints_thread_created ON turn_checkpoints(thread_id, created_at_ms);
`

func migrate(ctx context.Context, db *sql.DB, dbPath string) error {
	var ver int
	if err := db.QueryRowContext(ctx, `PRAGMA user_version;`).Scan(&ver); err != nil {
		return fmt.Errorf("read user_version: %w", err)
	}
	if ver == CurrentSchemaVersion {
		return nil
	}
	if ver > CurrentSchemaVersion {
		return fmt.Errorf("database schema version %d is newer than supported %d", ver, CurrentSchemaVersion)
	}
	if ver > 0 {
		bakPath := fmt.Sprintf("%s.bak.%d", dbPath, ver)
		// VACUUM INTO fails when the target exists. Remove a stale backup from a prior
		// interrupted migration attempt so the upgrade remains retry-safe.
		if fi, lerr := os.Lstat(bakPath); lerr == nil {
			if fi.IsDir() {
				return fmt.Errorf("pre-migration backup target %s is a directory", bakPath)
			}
			if rerr := os.Remove(bakPath); rerr != nil {
				return fmt.Errorf("remove stale pre-migration backup: %w", rerr)
			}
		} else if !os.IsNotExist(lerr) {
			return fmt.Errorf("stat pre-migration backup target: %w", lerr)
		}
		if err := BackupOnline(ctx, db, bakPath); err != nil {
			return fmt.Errorf("pre-migration backup: %w", err)
		}
	}
	// Apply DDL and bump user_version atomically so a crash can never leave a half-migrated DB.
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin migration tx: %w", err)
	}
	rollback := func() { _ = tx.Rollback() }
	if ver < 1 {
		if _, err := tx.ExecContext(ctx, schemaV1DDL); err != nil {
			rollback()
			return fmt.Errorf("apply v1 schema: %w", err)
		}
		ver = 1
	}
	if ver < 2 {
		if _, err := tx.ExecContext(ctx, schemaV2DDL); err != nil {
			rollback()
			return fmt.Errorf("apply v2 schema: %w", err)
		}
		ver = 2
	}
	if ver < 3 {
		if _, err := tx.ExecContext(ctx, schemaV3DDL); err != nil {
			rollback()
			return fmt.Errorf("apply v3 schema: %w", err)
		}
		ver = 3
	}
	if ver < 4 {
		if _, err := tx.ExecContext(ctx, schemaV4DDL); err != nil {
			rollback()
			return fmt.Errorf("apply v4 schema: %w", err)
		}
		ver = 4
	}
	if ver < 5 {
		if _, err := tx.ExecContext(ctx, schemaV5DDL); err != nil {
			rollback()
			return fmt.Errorf("apply v5 schema: %w", err)
		}
		ver = 5
	}
	if _, err := tx.ExecContext(ctx, fmt.Sprintf(`PRAGMA user_version = %d;`, CurrentSchemaVersion)); err != nil {
		rollback()
		return fmt.Errorf("set user_version: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit migration tx: %w", err)
	}
	return nil
}

// BackupOnline creates a consistent SQLite snapshot using VACUUM INTO.
func BackupOnline(ctx context.Context, db *sql.DB, targetPath string) error {
	clean := filepath.Clean(targetPath)
	_, err := db.ExecContext(ctx, `VACUUM INTO ?;`, clean)
	return err
}
