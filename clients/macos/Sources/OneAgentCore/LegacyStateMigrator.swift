import Foundation
import SQLite3

public enum MigrationError: Error, LocalizedError, Equatable {
    case corruptLegacyPayload(String)
    case sqliteFailure(String)
    case ioFailure(String)

    public var errorDescription: String? {
        switch self {
        case let .corruptLegacyPayload(msg): return "Corrupt legacy state payload: \(msg)"
        case let .sqliteFailure(msg): return "SQLite migration error: \(msg)"
        case let .ioFailure(msg): return "Migration I/O error: \(msg)"
        }
    }
}

public enum MigrationOutcome: Equatable, Sendable {
    case noLegacyState
    case alreadyMigrated
    case migrated(threads: Int, mcpServers: Int, settings: Int, backupPath: String)
}

/// Migrates legacy macOS prototype UserDefaults (`oneagent.local-state.v1`) into v3.0
/// `control.db` + `events/<thread_id>.ndjson` idempotently with pre-write backup & rollback safety.
public final class LegacyStateMigrator: @unchecked Sendable {
    public static let legacyStateKey = "oneagent.local-state.v1"
    public static let migratedFlagKey = "oneagent.migrated.v2"

    private let defaults: UserDefaults
    private let dataDir: URL

    public init(defaults: UserDefaults = .standard, dataDir: URL) {
        self.defaults = defaults
        self.dataDir = dataDir
    }

    public func migrateIfNeeded() throws -> MigrationOutcome {
        let dbURL = dataDir.appendingPathComponent("control.db")
        if defaults.bool(forKey: Self.migratedFlagKey), FileManager.default.fileExists(atPath: dbURL.path) {
            return .alreadyMigrated
        }

        guard let rawData = defaults.data(forKey: Self.legacyStateKey) else {
            return .noLegacyState
        }

        let legacy: LegacyLocalState
        do {
            legacy = try JSONDecoder().decode(LegacyLocalState.self, from: rawData)
        } catch {
            // Preserve corrupt payload diagnostic copy without marking migrated or touching control.db.
            try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
            let corruptURL = dataDir.appendingPathComponent("legacy_v1_corrupt.json")
            try? rawData.write(to: corruptURL, options: .atomic)
            throw MigrationError.corruptLegacyPayload(error.localizedDescription)
        }

        let fm = FileManager.default
        let eventsDir = dataDir.appendingPathComponent("events", isDirectory: true)
        do {
            try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: eventsDir, withIntermediateDirectories: true)
        } catch {
            throw MigrationError.ioFailure(error.localizedDescription)
        }

        // Write non-destructive raw JSON backup before modifying storage.
        let backupURL = dataDir.appendingPathComponent("legacy_v1_backup.json")
        do {
            try rawData.write(to: backupURL, options: .atomic)
        } catch {
            throw MigrationError.ioFailure("write backup: \(error.localizedDescription)")
        }

        // Backup pre-existing control.db if present so any failure can be restored cleanly.
        let dbBackupURL = dataDir.appendingPathComponent("control.db.pre_migrate.bak")
        let hadExistingDB = fm.fileExists(atPath: dbURL.path)
        if hadExistingDB {
            try? fm.removeItem(at: dbBackupURL)
            try? fm.copyItem(at: dbURL, to: dbBackupURL)
        }

        var db: OpaquePointer?
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK, let handle = db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unable to open sqlite"
            if let db { sqlite3_close(db) }
            throw MigrationError.sqliteFailure(msg)
        }
        defer { sqlite3_close(handle) }

        do {
            try execSQL(handle, "PRAGMA journal_mode = WAL;")
            try execSQL(handle, "PRAGMA foreign_keys = ON;")
            try execSQL(handle, Self.schemaV1DDL)
            try execSQL(handle, "PRAGMA user_version = 1;")
            try execSQL(handle, "BEGIN IMMEDIATE;")

            let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)

            // 1. Build UUID -> driver_id map from legacy agents
            var uuidToDriver: [UUID: String] = [:]
            var driverCatalog: [[String: Any]] = []
            for agent in legacy.agents {
                let driverID = Self.canonicalDriverID(command: agent.command, isCustom: agent.isCustom, fallbackName: agent.name)
                uuidToDriver[agent.id] = driverID
                driverCatalog.append([
                    "driver_id": driverID,
                    "name": agent.name,
                    "command": agent.command,
                    "arguments": agent.arguments,
                    "enabled": agent.enabled,
                    "is_custom": agent.isCustom,
                ])
            }
            if !driverCatalog.contains(where: { ($0["driver_id"] as? String) == "kimi" }) {
                driverCatalog.append([
                    "driver_id": "kimi",
                    "name": "Kimi CLI",
                    "command": "kimi",
                    "arguments": ["acp"],
                    "enabled": true,
                    "is_custom": false,
                ])
            }

            let defaultDriverID = legacy.selectedAgentID.flatMap { uuidToDriver[$0] } ?? "claude"

            // 2. Migrate MCP servers (transport='stdio', enabled=0 pending user review)
            var mcpCount = 0
            for srv in legacy.servers {
                let argsJSON = Self.encodeJSONString(srv.arguments)
                try runPrepared(
                    handle,
                    sql: """
                    INSERT OR IGNORE INTO mcp_servers
                    (id, name, transport, command, args_json, env_json, enabled, created_at_ms, updated_at_ms)
                    VALUES (?, ?, 'stdio', ?, ?, '{}', 0, ?, ?);
                    """,
                    bindings: [
                        .text("mcp_\(srv.id.uuidString.lowercased())"),
                        .text(srv.name),
                        .text(srv.command),
                        .text(argsJSON),
                        .int64(nowMs),
                        .int64(nowMs),
                    ]
                )
                mcpCount += 1
            }

            // 3. Migrate conversations -> threads + events/<thread_id>.ndjson
            var threadCount = 0
            for conv in legacy.conversations {
                let threadID = "thr_\(conv.id.uuidString.lowercased())"
                let driverID = conv.agentID.flatMap { uuidToDriver[$0] } ?? defaultDriverID
                let sessionID: String? = (driverID == "claude" || driverID == "codex") ? nil : conv.acpSessionID
                let wsPath: String
                if !conv.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    wsPath = conv.workspacePath
                } else if !legacy.workspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    wsPath = legacy.workspacePath
                } else {
                    wsPath = "<unassigned>"
                }
                let updatedMs = Int64(conv.updatedAt.timeIntervalSince1970 * 1000.0)

                // Write NDJSON event log filtering empty .assistant placeholders
                var seq: Int64 = 0
                var ndjsonLines: [String] = []
                for msg in conv.messages {
                    if msg.role == .assistant && msg.text.isEmpty {
                        continue
                    }
                    seq += 1
                    let kind: String
                    switch msg.role {
                    case .user: kind = "user_message"
                    case .assistant: kind = "assistant_message"
                    case .system: kind = "system_notice"
                    }
                    let msgMs = Int64(msg.createdAt.timeIntervalSince1970 * 1000.0)
                    let lineObj: [String: Any] = [
                        "seq": seq,
                        "turn_id": "trn_legacy_\(msg.id.uuidString.lowercased())",
                        "kind": kind,
                        "ts_ms": msgMs,
                        "payload": ["text": msg.text],
                    ]
                    if let lineData = try? JSONSerialization.data(withJSONObject: lineObj),
                       let lineStr = String(data: lineData, encoding: .utf8)
                    {
                        ndjsonLines.append(lineStr)
                    }
                }
                let ndjsonURL = eventsDir.appendingPathComponent("\(threadID).ndjson")
                let ndjsonContent = ndjsonLines.isEmpty ? "" : ndjsonLines.joined(separator: "\n") + "\n"
                try ndjsonContent.write(to: ndjsonURL, atomically: true, encoding: .utf8)

                try runPrepared(
                    handle,
                    sql: """
                    INSERT OR IGNORE INTO threads
                    (id, project_id, title, driver_id, driver_session_id, workspace_path,
                     is_archived, last_event_seq, created_at_ms, updated_at_ms)
                    VALUES (?, NULL, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(threadID),
                        .text(conv.title),
                        .text(driverID),
                        sessionID.map(SQLBind.text) ?? .null,
                        .text(wsPath),
                        .int64(conv.isArchived ? 1 : 0),
                        .int64(seq),
                        .int64(updatedMs),
                        .int64(updatedMs),
                    ]
                )
                threadCount += 1
            }

            // 4. Migrate settings (all remaining fields of the 16-field LocalState)
            let settingsPairs: [(String, String)] = [
                ("default_driver_id", Self.encodeJSONString(defaultDriverID)),
                ("last_workspace_path", Self.encodeJSONString(legacy.workspacePath)),
                ("appearance", Self.encodeJSONString(Self.mapAppearance(legacy.appearance))),
                ("permission_mode", Self.encodeJSONString(Self.mapPermissionMode(legacy.permissionMode))),
                ("reading_width", Self.encodeJSONString(Self.mapReadingWidth(legacy.readingWidth))),
                ("notify_on_turn_complete", Self.encodeJSONString(legacy.showContextNotice)),
                ("show_detailed_logs", Self.encodeJSONString(legacy.showDetailedLogs)),
                ("show_hooks", Self.encodeJSONString(legacy.showHooks)),
                ("menu_bar_enabled", Self.encodeJSONString(legacy.menuBarEnabled)),
                ("auto_title", Self.encodeJSONString(legacy.autoTitle)),
                ("legacy_keep_awake", Self.encodeJSONString(legacy.keepAwake)),
                ("legacy_recommend_next_prompt", Self.encodeJSONString(legacy.recommendNextPrompt)),
                ("legacy_search_engine", Self.encodeJSONString(legacy.searchEngine)),
                ("migrated_drivers", Self.encodeJSONObject(driverCatalog)),
            ]

            for (key, valueJSON) in settingsPairs {
                try runPrepared(
                    handle,
                    sql: """
                    INSERT OR REPLACE INTO settings (key, value_json, updated_at_ms)
                    VALUES (?, ?, ?);
                    """,
                    bindings: [.text(key), .text(valueJSON), .int64(nowMs)]
                )
            }

            try execSQL(handle, "COMMIT;")
            defaults.set(true, forKey: Self.migratedFlagKey)
            return .migrated(
                threads: threadCount,
                mcpServers: mcpCount,
                settings: settingsPairs.count,
                backupPath: backupURL.path
            )
        } catch {
            _ = try? execSQL(handle, "ROLLBACK;")
            if hadExistingDB, fm.fileExists(atPath: dbBackupURL.path) {
                try? fm.removeItem(at: dbURL)
                try? fm.copyItem(at: dbBackupURL, to: dbURL)
            }
            throw error
        }
    }

    // MARK: - Canonical Mapping Helpers

    private static func canonicalDriverID(command: String, isCustom: Bool, fallbackName: String) -> String {
        let base = URL(fileURLWithPath: command).lastPathComponent.lowercased()
        switch base {
        case "claude", "claude-code": return "claude"
        case "codex": return "codex"
        case "kimi": return "kimi"
        case "agy": return "agy"
        case "pi": return "pi"
        case "dsh": return "dsh"
        default:
            if isCustom {
                return "custom_\(base.isEmpty ? fallbackName.lowercased() : base)"
            }
            return base.isEmpty ? "claude" : base
        }
    }

    private static func mapAppearance(_ raw: String) -> String {
        switch raw {
        case "浅色", "light": return "light"
        case "深色", "dark": return "dark"
        default: return "system"
        }
    }

    private static func mapPermissionMode(_ raw: String) -> String {
        switch raw {
        case "始终拒绝", "deny_all": return "deny_all"
        default: return "ask"
        }
    }

    private static func mapReadingWidth(_ raw: String) -> String {
        switch raw {
        case "宽屏", "wide": return "wide"
        case "全宽", "full": return "full"
        default: return "standard"
        }
    }

    private static func encodeJSONString<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8)
        else {
            return "null"
        }
        return str
    }

    private static func encodeJSONObject(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return str
    }

    // MARK: - SQLite Helpers

    private enum SQLBind {
        case text(String)
        case int64(Int64)
        case null
    }

    private func execSQL(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "sqlite3_exec failed"
            sqlite3_free(errMsg)
            throw MigrationError.sqliteFailure(msg)
        }
    }

    private func runPrepared(_ db: OpaquePointer, sql: String, bindings: [SQLBind]) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw MigrationError.sqliteFailure(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, b) in bindings.enumerated() {
            let col = Int32(idx + 1)
            switch b {
            case let .text(str):
                sqlite3_bind_text(s, col, str, -1, transient)
            case let .int64(val):
                sqlite3_bind_int64(s, col, val)
            case .null:
                sqlite3_bind_null(s, col)
            }
        }
        let stepRes = sqlite3_step(s)
        guard stepRes == SQLITE_DONE || stepRes == SQLITE_ROW else {
            throw MigrationError.sqliteFailure(String(cString: sqlite3_errmsg(db)))
        }
    }

    private static let schemaV1DDL = """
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
    """
}
