package storage

import (
	"context"
	"database/sql"
	"fmt"
	"path/filepath"
)

const CurrentSchemaVersion = 1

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
		if err := BackupOnline(ctx, db, bakPath); err != nil {
			return fmt.Errorf("pre-migration backup: %w", err)
		}
	}
	if _, err := db.ExecContext(ctx, schemaV1DDL); err != nil {
		return fmt.Errorf("apply v1 schema: %w", err)
	}
	if _, err := db.ExecContext(ctx, fmt.Sprintf(`PRAGMA user_version = %d;`, CurrentSchemaVersion)); err != nil {
		return fmt.Errorf("set user_version: %w", err)
	}
	return nil
}

// BackupOnline creates a consistent SQLite snapshot using VACUUM INTO.
func BackupOnline(ctx context.Context, db *sql.DB, targetPath string) error {
	clean := filepath.Clean(targetPath)
	_, err := db.ExecContext(ctx, `VACUUM INTO ?;`, clean)
	return err
}
