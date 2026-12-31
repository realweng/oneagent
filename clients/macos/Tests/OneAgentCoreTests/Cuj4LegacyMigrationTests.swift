import Foundation
import SQLite3
import XCTest
@testable import OneAgentCore

final class Cuj4LegacyMigrationTests: XCTestCase {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "ai.oneagent.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oa-mig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func querySingleString(dbURL: URL, sql: String) throws -> String? {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        guard let cstr = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: cstr)
    }

    private func queryInt(dbURL: URL, sql: String) throws -> Int {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        return Int(sqlite3_column_int64(stmt, 0))
    }

    func testMigrateLegacyStateAndVerifyIdempotency() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let dataDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dataDir) }

        let claudeID = UUID()
        let agyID = UUID()
        let convID = UUID()
        let orphanConvID = UUID()

        let legacy = LegacyLocalState(
            agents: [
                LegacyAgentProfile(id: claudeID, name: "Claude Code", command: "claude", arguments: [], enabled: true, isCustom: false),
                LegacyAgentProfile(id: agyID, name: "Antigravity", command: "agy", arguments: ["--acp"], enabled: false, isCustom: false),
            ],
            servers: [
                LegacyMCPServer(name: "filesystem", command: "npx", arguments: ["-y", "fs-mcp"], enabled: true),
            ],
            conversations: [
                LegacyConversation(
                    id: convID,
                    title: "Legacy JWT Audit",
                    agentID: claudeID,
                    acpSessionID: "old-claude-sess-1",
                    workspacePath: "",
                    messages: [
                        LegacyChatMessage(role: .user, text: "Check rotation.go"),
                        LegacyChatMessage(role: .assistant, text: ""), // empty placeholder must be filtered
                        LegacyChatMessage(role: .assistant, text: "Looks solid"),
                        LegacyChatMessage(role: .system, text: "Connected"),
                    ],
                    isArchived: true
                ),
                LegacyConversation(
                    id: orphanConvID,
                    title: "Orphan Agent Thread",
                    agentID: UUID(), // unknown UUID -> fallback to defaultDriverID ("claude")
                    acpSessionID: "sess-orphan",
                    workspacePath: "/tmp/custom-ws",
                    messages: [
                        LegacyChatMessage(role: .user, text: "Hello"),
                    ],
                    isArchived: false
                ),
            ],
            selectedAgentID: claudeID,
            workspacePath: "/Users/example/repo",
            appearance: "深色",
            permissionMode: "始终拒绝",
            showDetailedLogs: true,
            showHooks: true,
            showContextNotice: true,
            recommendNextPrompt: true,
            menuBarEnabled: true,
            keepAwake: true,
            autoTitle: false,
            searchEngine: "kagi",
            readingWidth: "宽屏"
        )

        let rawData = try JSONEncoder().encode(legacy)
        defaults.set(rawData, forKey: LegacyStateMigrator.legacyStateKey)

        let migrator = LegacyStateMigrator(defaults: defaults, dataDir: dataDir)
        let first = try migrator.migrateIfNeeded()

        guard case let .migrated(threads, mcpServers, settings, backupPath) = first else {
            XCTFail("expected .migrated, got \(first)")
            return
        }
        XCTAssertEqual(threads, 2)
        XCTAssertEqual(mcpServers, 1)
        XCTAssertGreaterThanOrEqual(settings, 13)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupPath))
        XCTAssertTrue(defaults.bool(forKey: LegacyStateMigrator.migratedFlagKey))
        // Original UserDefaults key must remain intact for rollback.
        XCTAssertEqual(defaults.data(forKey: LegacyStateMigrator.legacyStateKey), rawData)

        let dbURL = dataDir.appendingPathComponent("control.db")
        XCTAssertEqual(try queryInt(dbURL: dbURL, sql: "SELECT COUNT(*) FROM threads;"), 2)
        XCTAssertEqual(try queryInt(dbURL: dbURL, sql: "SELECT COUNT(*) FROM mcp_servers WHERE enabled = 0;"), 1)
        XCTAssertEqual(try querySingleString(dbURL: dbURL, sql: "SELECT value_json FROM settings WHERE key = 'appearance';"), #""dark""#)
        XCTAssertEqual(try querySingleString(dbURL: dbURL, sql: "SELECT value_json FROM settings WHERE key = 'permission_mode';"), #""deny_all""#)
        XCTAssertEqual(try querySingleString(dbURL: dbURL, sql: "SELECT value_json FROM settings WHERE key = 'reading_width';"), #""wide""#)
        XCTAssertEqual(try querySingleString(dbURL: dbURL, sql: "SELECT value_json FROM settings WHERE key = 'notify_on_turn_complete';"), "true")

        // Verify claude acpSessionID cleared, empty workspace fell back to global workspacePath, and 3 non-empty events written.
        let threadID = "thr_\(convID.uuidString.lowercased())"
        XCTAssertNil(try querySingleString(dbURL: dbURL, sql: "SELECT driver_session_id FROM threads WHERE id = '\(threadID)';"))
        XCTAssertEqual(try querySingleString(dbURL: dbURL, sql: "SELECT workspace_path FROM threads WHERE id = '\(threadID)';"), "/Users/example/repo")
        XCTAssertEqual(try queryInt(dbURL: dbURL, sql: "SELECT last_event_seq FROM threads WHERE id = '\(threadID)';"), 3)

        let ndjsonURL = dataDir.appendingPathComponent("events/\(threadID).ndjson")
        let ndjson = try String(contentsOf: ndjsonURL, encoding: .utf8)
        let lines = ndjson.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(ndjson.contains(#""kind":"system_notice""#))

        // Second run must be strictly idempotent.
        let second = try migrator.migrateIfNeeded()
        XCTAssertEqual(second, .alreadyMigrated)
        XCTAssertEqual(try queryInt(dbURL: dbURL, sql: "SELECT COUNT(*) FROM threads;"), 2)
    }

    func testCorruptLegacyStateRollsBackWithoutMarkingMigrated() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let dataDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dataDir) }

        // Pre-populate an existing control.db marker file to verify it is untouched on corrupt payload.
        let sentinelDB = dataDir.appendingPathComponent("control.db")
        let originalBytes = Data("original-db-sentinel".utf8)
        try originalBytes.write(to: sentinelDB)

        let corruptData = Data("{not-valid-legacy-json".utf8)
        defaults.set(corruptData, forKey: LegacyStateMigrator.legacyStateKey)

        let migrator = LegacyStateMigrator(defaults: defaults, dataDir: dataDir)
        XCTAssertThrowsError(try migrator.migrateIfNeeded()) { err in
            guard case MigrationError.corruptLegacyPayload = err else {
                XCTFail("expected corruptLegacyPayload, got \(err)")
                return
            }
        }

        XCTAssertFalse(defaults.bool(forKey: LegacyStateMigrator.migratedFlagKey))
        XCTAssertEqual(defaults.data(forKey: LegacyStateMigrator.legacyStateKey), corruptData)
        XCTAssertEqual(try Data(contentsOf: sentinelDB), originalBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataDir.appendingPathComponent("legacy_v1_corrupt.json").path))
    }
}
