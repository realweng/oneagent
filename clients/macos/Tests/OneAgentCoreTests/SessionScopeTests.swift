import XCTest
@testable import OneAgentCore

final class SessionScopeTests: XCTestCase {
    func testSessionScopeKeyOverride() {
        let key = RuntimePaths.sessionScopeKey(
            environment: ["ONEAGENT_SESSION_ID": "  a/b  "],
            auditSessionID: 100021
        )
        XCTAssertEqual(key, "custom-a-b")
    }

    func testSessionScopeKeyAuditSession() {
        let key = RuntimePaths.sessionScopeKey(environment: [:], auditSessionID: 100021)
        XCTAssertEqual(key, "asid-100021")
    }

    func testSessionScopeKeyFallbacks() {
        XCTAssertEqual(
            RuntimePaths.sessionScopeKey(
                environment: ["SECURITYSESSIONID": "c1"],
                auditSessionID: 0
            ),
            "sec-c1"
        )
        XCTAssertEqual(
            RuntimePaths.sessionScopeKey(environment: [:], auditSessionID: 0),
            ""
        )
    }

    func testDefaultPathsSessionScoped() {
        let paths = RuntimePaths.defaultMacOSPaths(
            environment: ["ONEAGENT_SESSION_ID": "alpha"],
            auditSessionID: 100021
        )
        XCTAssertEqual(paths.sessionScope, "custom-alpha")
        XCTAssertTrue(
            paths.dataDir.path.hasSuffix("/Library/Application Support/OneAgent/sessions/custom-alpha"),
            paths.dataDir.path
        )
        XCTAssertEqual(paths.runDir, paths.dataDir.appendingPathComponent("run", isDirectory: true))
        XCTAssertEqual(paths.lockPath, paths.runDir.appendingPathComponent("oneagentd.lock").path)
    }

    func testDefaultPathsAuditSessionScoped() {
        let paths = RuntimePaths.defaultMacOSPaths(environment: [:], auditSessionID: 100021)
        XCTAssertEqual(paths.sessionScope, "asid-100021")
        XCTAssertTrue(
            paths.dataDir.path.hasSuffix("/Library/Application Support/OneAgent/sessions/asid-100021"),
            paths.dataDir.path
        )
    }

    func testOverrideBypassesSessionNesting() {
        let paths = RuntimePaths.defaultMacOSPaths(
            environment: [
                "ONEAGENT_DATA_DIR": "/tmp/oa-override",
                "ONEAGENT_SESSION_ID": "alpha",
            ],
            auditSessionID: 100021
        )
        XCTAssertEqual(paths.dataDir.path, "/tmp/oa-override")
        XCTAssertEqual(paths.sessionScope, "")
        XCTAssertEqual(paths.runDir.path, "/tmp/oa-override/run")
        XCTAssertEqual(paths.lockPath, "/tmp/oa-override/run/oneagentd.lock")
        XCTAssertTrue(paths.explicitDataDirOverride)
    }

    func testLegacyDataDirIgnoresSessionScope() {
        let env = ["HOME": "/tmp/oa-home-test", "ONEAGENT_SESSION_ID": "alpha"]
        XCTAssertEqual(
            RuntimePaths.legacyDataDir(environment: env).path,
            "/tmp/oa-home-test/Library/Application Support/OneAgent"
        )
    }

    func testDefaultPathsHonorInjectedHomeAndDoNotForwardOverride() {
        let paths = RuntimePaths.defaultMacOSPaths(
            environment: [
                "HOME": "/tmp/oa-home-test",
                "ONEAGENT_SESSION_ID": "alpha",
            ],
            auditSessionID: 100021
        )
        XCTAssertEqual(
            paths.dataDir.path,
            "/tmp/oa-home-test/Library/Application Support/OneAgent/sessions/custom-alpha"
        )
        XCTAssertFalse(paths.explicitDataDirOverride)
    }

    func testGUIInstanceGuardsAreIsolatedPerSession() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("oa-session-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pathsA = RuntimePaths(dataDir: root.appendingPathComponent("alpha", isDirectory: true))
        let pathsB = RuntimePaths(dataDir: root.appendingPathComponent("beta", isDirectory: true))
        try FileManager.default.createDirectory(at: pathsA.runDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pathsB.runDir, withIntermediateDirectories: true)
        let lockA = pathsA.runDir.appendingPathComponent("oneagent-gui.lock")
        let lockB = pathsB.runDir.appendingPathComponent("oneagent-gui.lock")

        let first = SingleInstanceGuard(lockURL: lockA)
        let duplicate = SingleInstanceGuard(lockURL: lockA)
        let otherSession = SingleInstanceGuard(lockURL: lockB)
        XCTAssertNotNil(first)
        XCTAssertNil(duplicate)
        XCTAssertNotNil(otherSession)
        duplicate?.release()
        otherSession?.release()
        first?.release()
    }
}
