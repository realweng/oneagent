import Darwin
import Foundation
import XCTest
@testable import OneAgentCore

final class DiagnosticsTests: XCTestCase {
    private func makeShortTempDir() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/oa-diag-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    override func tearDown() {
        Diagnostics.close()
        super.tearDown()
    }

    func testDisabledDiagnosticsCreatesNoFiles() throws {
        let dir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        Diagnostics.configure(enabled: false, dataDir: dir)
        XCTAssertFalse(Diagnostics.isEnabled)

        let span = Diagnostics.beginSpan(layer: "macos.ui", op: "noop.test")
        XCTAssertFalse(span.active)
        span.end(bytesIn: 64)
        Diagnostics.recordMemorySample(daemonPID: getpid())

        let logsDir = dir.appendingPathComponent("logs", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: logsDir.path))
    }

    func testRedactionRotationAndNativeMemorySampling() throws {
        let dir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        Diagnostics.configure(
            enabled: true,
            dataDir: dir,
            maxFileBytes: 600,
            maxFiles: 3
        )
        XCTAssertTrue(Diagnostics.isEnabled)

        let bootSecret = String(repeating: "a", count: 64)
        let leaseSecret = "oal_0123456789abcdef0123456789abcdef"

        let span = Diagnostics.beginSpan(layer: "macos.ui", op: "redaction.test", traceID: "trc_redact_01")
        span.end(
            bytesIn: 32,
            bytesOut: 64,
            rssMB: Diagnostics.currentProcessRSSMB(),
            extra: [
                "ipc_boot_token": bootSecret,
                "mcp_lease_token": leaseSecret,
                "free_boot": bootSecret,
                "free_lease": "Bearer \(leaseSecret)",
            ]
        )

        let logFile = dir.appendingPathComponent("logs/macos-debug.jsonl")
        let attrs = try FileManager.default.attributesOfItem(atPath: logFile.path)
        if let perm = (attrs[.posixPermissions] as? NSNumber)?.uint16Value {
            XCTAssertEqual(perm & 0o777, 0o600)
        }
        let raw = try String(contentsOf: logFile, encoding: .utf8)
        XCTAssertFalse(raw.contains(bootSecret))
        XCTAssertFalse(raw.contains(leaseSecret))
        XCTAssertTrue(raw.contains("\"trace_id\":\"trc_redact_01\""))
        XCTAssertTrue(raw.contains("[REDACTED len="))

        // Native Mach task_info and proc_pidinfo RSS checks
        XCTAssertGreaterThan(Diagnostics.currentProcessRSSMB(), 1.0)
        XCTAssertGreaterThan(Diagnostics.processRSSMB(pid: getpid()) ?? 0, 1.0)

        // Trigger rotation and verify maxFiles=3 cap
        let filler = String(repeating: "z", count: 160)
        for i in 0 ..< 25 {
            Diagnostics.recordEvent(
                layer: "macos.ui",
                op: "rotate.item",
                traceID: "trc_rot_\(i)",
                durMs: 1.25,
                extra: ["payload": filler]
            )
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("logs").path)
        XCTAssertLessThanOrEqual(files.count, 3)
        XCTAssertGreaterThanOrEqual(files.count, 2)
    }

    func testCrossLayerTracePropagationBetweenSwiftAndGoDaemon() async throws {
        let dir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        Diagnostics.configure(enabled: true, dataDir: dir)
        let paths = RuntimePaths(dataDir: dir)
        let launcher = DaemonLauncher(paths: paths, autoRestart: false, debugEnabled: true)
        guard launcher.resolveDaemonBinary() != nil else {
            XCTFail("bin/darwin/oneagent not found; run `make build-darwin` first")
            return
        }
        defer { launcher.stop() }

        _ = try launcher.ensureRunning(timeoutSeconds: 5.0)
        let daemonPID = launcher.daemonPID
        XCTAssertNotNil(daemonPID)
        Diagnostics.recordMemorySample(daemonPID: daemonPID, traceID: "trc_mem_sample")

        let bootToken = try launcher.readVerifiedBootToken()
        let client = try UDSIPCClient(socketPath: paths.socketPath, bootToken: bootToken)
        defer { client.close() }

        let fixedTrace = "trc_cross_mac_go01"
        struct SetResp: Decodable, Sendable { let ok: Bool }
        struct SetParams: Encodable {
            let key: String
            let value: String
        }
        let resp = try await client.call(
            method: "settings.set",
            params: SetParams(key: "diag_cross_check", value: "passed"),
            traceID: fixedTrace,
            as: SetResp.self
        )
        XCTAssertTrue(resp.ok)

        try await client.shutdownDaemon()
        // Wait briefly for Go daemon file flush on clean exit.
        try await Task.sleep(nanoseconds: 150_000_000)

        let macosLog = try String(contentsOf: dir.appendingPathComponent("logs/macos-debug.jsonl"), encoding: .utf8)
        let daemonLog = try String(contentsOf: dir.appendingPathComponent("logs/daemon-debug.jsonl"), encoding: .utf8)

        // Verify neither log leaks ipc_boot_token.
        XCTAssertFalse(macosLog.contains(bootToken))
        XCTAssertFalse(daemonLog.contains(bootToken))

        // Verify same trace_id appears in both macOS UDS log and Go IPC + SQLite storage logs.
        XCTAssertTrue(macosLog.contains("\"trace_id\":\"\(fixedTrace)\""))
        XCTAssertTrue(macosLog.contains("\"encode_ms\""))
        XCTAssertTrue(macosLog.contains("\"uds_rtt_ms\""))
        XCTAssertTrue(macosLog.contains("\"decode_ms\""))
        XCTAssertTrue(macosLog.contains("\"daemon_rss_mb\""))

        XCTAssertTrue(daemonLog.contains("\"trace_id\":\"\(fixedTrace)\""))
        XCTAssertTrue(daemonLog.contains("\"layer\":\"ipc\""))
        XCTAssertTrue(daemonLog.contains("\"layer\":\"storage\""))
    }
}
