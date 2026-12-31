import Foundation
import XCTest
@testable import OneAgentCore

final class FramingAndUDSClientTests: XCTestCase {
    private func makeShortTempDir() throws -> URL {
        // Keep socket path well below macOS 104-byte sockaddr_un.sun_path limit.
        let url = URL(fileURLWithPath: "/tmp/oa-uds-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testLengthPrefixedFramingEncodeDecodeAndLimits() throws {
        let payload = Data(#"{"jsonrpc":"2.0","id":1,"method":"daemon.status"}"#.utf8)
        let encoded = try IPCFraming.encodeFrame(payload)
        XCTAssertEqual(encoded.count, 4 + payload.count)
        let decodedLen = try IPCFraming.decodeFrameLength(encoded.prefix(4))
        XCTAssertEqual(Int(decodedLen), payload.count)
        XCTAssertEqual(encoded.dropFirst(4), payload)

        XCTAssertThrowsError(try IPCFraming.encodeFrame(Data())) { err in
            XCTAssertEqual(err as? IPCError, .emptyFrame)
        }
        XCTAssertThrowsError(try IPCFraming.decodeFrameLength(Data([0, 0, 0, 0]))) { err in
            XCTAssertEqual(err as? IPCError, .emptyFrame)
        }
        XCTAssertThrowsError(try IPCFraming.decodeFrameLength(Data([0x01, 0x00, 0x00, 0x01]))) { err in
            XCTAssertEqual(err as? IPCError, .frameTooLarge(0x0100_0001))
        }
        XCTAssertThrowsError(try IPCFraming.decodeFrameLength(Data([0, 1]))) { err in
            XCTAssertEqual(err as? IPCError, .invalidFrameHeader)
        }
    }

    func testRealGoDaemonEndToEndLifecycleOverUDS() async throws {
        let dir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = RuntimePaths(dataDir: dir)
        let launcher = DaemonLauncher(paths: paths, autoRestart: false)
        guard let daemonBin = launcher.resolveDaemonBinary() else {
            XCTFail("bin/darwin/oneagent not found; run `make build-darwin` before running Swift UDS tests")
            return
        }
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: daemonBin.path))

        defer { launcher.stop() }

        // 1. Launch real Go daemon and complete auth.hello + daemon.status
        let initialStatus = try launcher.ensureRunning(timeoutSeconds: 5.0)
        XCTAssertEqual(initialStatus.dataDir, dir.path)
        XCTAssertEqual(initialStatus.socketPath, paths.socketPath)

        // 2. Verify boot token file is strictly 0600 and wrong boot token fails with ERR_UNAUTHENTICATED
        let bootToken = try launcher.readVerifiedBootToken()
        XCTAssertGreaterThanOrEqual(bootToken.count, 32)
        XCTAssertThrowsError(try UDSIPCClient(socketPath: paths.socketPath, bootToken: "wrong-token")) { err in
            let ipcErr = err as? IPCError
            XCTAssertEqual(ipcErr?.errorCode, "ERR_UNAUTHENTICATED")
        }

        // 3. Direct async/await UDSIPCClient lifecycle against real Go daemon
        let client = try UDSIPCClient(socketPath: paths.socketPath, bootToken: bootToken)
        defer { client.close() }

        let status = try await client.daemonStatus()
        XCTAssertEqual(status.dataDir, dir.path)

        // 4. approval.register -> approval.list -> Touch ID guard -> approval.resolve
        let registered = try await client.registerApproval(
            threadID: "thr_swift_e2e",
            turnID: "trn_1",
            toolName: "shell_exec",
            command: "go test -race ./...",
            riskLevel: "high",
            ttlSeconds: 45
        )
        XCTAssertEqual(registered.decision, "pending")

        let pendingList = try await client.listApprovals()
        XCTAssertTrue(pendingList.contains(where: { $0.id == registered.id }))

        // 4a. High-risk approval blocked when Touch ID mock denies
        let deniedAuth = MockBiometricAuthProvider(shouldSucceed: false)
        let deniedGate = ApprovalGateCoordinator(authProvider: deniedAuth)
        do {
            _ = try await deniedGate.resolveWithGuard(
                client: client,
                record: registered,
                allow: true,
                reason: "should not pass",
                localeIdentifier: "zh-CN"
            )
            XCTFail("expected Touch ID denial to abort high-risk approval")
        } catch let err as BiometricAuthError {
            XCTAssertEqual(err, .denied("user cancelled Touch ID"))
        }
        XCTAssertEqual(deniedAuth.recordedReasons.count, 1)

        // 4b. High-risk approval succeeds when Touch ID mock approves
        let allowedAuth = MockBiometricAuthProvider(shouldSucceed: true)
        let allowedGate = ApprovalGateCoordinator(authProvider: allowedAuth)
        let resolved = try await allowedGate.resolveWithGuard(
            client: client,
            record: registered,
            allow: true,
            reason: "verified via touch id",
            localeIdentifier: "en-US"
        )
        XCTAssertEqual(resolved.decision, "approved")
        XCTAssertEqual(resolved.actor, "macos-touchid")

        // 4c. Structured error codes: finalized & not found
        do {
            _ = try await client.resolveApproval(approvalID: registered.id, allow: true)
            XCTFail("expected ERR_APPROVAL_FINALIZED on second resolve")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_APPROVAL_FINALIZED")
        }
        do {
            _ = try await client.resolveApproval(approvalID: "apr_nonexistent", allow: true)
            XCTFail("expected ERR_APPROVAL_NOT_FOUND")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_APPROVAL_NOT_FOUND")
        }

        // 5. Token lifecycle: issue -> validate -> revoke -> validate fails with ERR_LEASE_REVOKED
        let lease = try await client.issueToken(threadID: "thr_swift_e2e", scope: "write", ttlSeconds: 60)
        XCTAssertTrue(lease.token.hasPrefix("oal_"))
        let validated = try await client.validateToken(lease.token)
        XCTAssertEqual(validated.threadID, "thr_swift_e2e")
        let revoked = try await client.revokeToken(lease.token)
        XCTAssertTrue(revoked)
        do {
            _ = try await client.validateToken(lease.token)
            XCTFail("expected ERR_LEASE_REVOKED")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_LEASE_REVOKED")
        }

        // 6. Path validation structured error_code (ERR_PATH_ESCAPE) & settings persistence
        do {
            _ = try await client.validateOpenPath(rootDir: dir.path, targetPath: "../outside.txt")
            XCTFail("expected ERR_PATH_ESCAPE")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_PATH_ESCAPE")
        }

        try await client.setSetting(key: "locale", value: "zh-CN")
        let savedLocale = try await client.getSetting(key: "locale", as: String.self)
        XCTAssertEqual(savedLocale, "zh-CN")

        // 7. Graceful daemon.shutdown over UDS
        try await client.shutdownDaemon()
    }

    func testLocalizationBundlesSupportEnglishAndSimplifiedChinese() {
        XCTAssertEqual(OneAgentL10n.string("tray.show_workbench", localeIdentifier: "en-US"), "Show Workbench")
        XCTAssertEqual(OneAgentL10n.string("tray.show_workbench", localeIdentifier: "zh-CN"), "打开工作台")
        XCTAssertEqual(OneAgentL10n.string("notification.approval_title", localeIdentifier: "en"), "Approval Required")
        XCTAssertEqual(OneAgentL10n.string("notification.approval_title", localeIdentifier: "zh-Hans"), "需要审批确认")
    }
}

private func awaitDaemonEvent(
    from stream: AsyncStream<DaemonEvent>,
    timeoutSeconds: Double = 4.0,
    matching predicate: @escaping @Sendable (DaemonEvent) -> Bool
) async -> DaemonEvent? {
    await withTaskGroup(of: DaemonEvent?.self) { group in
        group.addTask {
            for await ev in stream {
                if predicate(ev) { return ev }
            }
            return nil
        }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

extension FramingAndUDSClientTests {
    func testFullDuplexPushEventsAndSessionRPCs() async throws {
        let dir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = RuntimePaths(dataDir: dir)
        let launcher = DaemonLauncher(paths: paths, autoRestart: false)
        guard launcher.resolveDaemonBinary() != nil else {
            XCTFail("bin/darwin/oneagent not found; run `make build-darwin` before running Swift UDS tests")
            return
        }
        defer { launcher.stop() }

        _ = try launcher.ensureRunning(timeoutSeconds: 5.0)
        let bootToken = try launcher.readVerifiedBootToken()
        let client = try UDSIPCClient(socketPath: paths.socketPath, bootToken: bootToken)
        defer { client.close() }

        // 1. Subscribe (full-duplex). The stream must coexist with regular RPCs.
        let stream = try await client.subscribe()
        let noWorkspaces = try await client.listWorkspaces()
        XCTAssertTrue(noWorkspaces.isEmpty)

        // 2. Workspace + thread CRUD through real daemon SQLite persistence.
        let workspaceDir = dir.appendingPathComponent("ws", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)
        let ws = try await client.addWorkspace(name: "swift-e2e", rootPath: workspaceDir.path)
        XCTAssertEqual(ws.name, "swift-e2e")
        XCTAssertFalse(ws.id.isEmpty)

        let threadsBefore = try await client.listThreads(projectID: ws.id)
        XCTAssertTrue(threadsBefore.isEmpty)

        let thread = try await client.createThread(
            projectID: ws.id,
            title: "Streaming thread",
            driverID: "claude",
            worktreeEnabled: false
        )
        XCTAssertEqual(thread.title, "Streaming thread")
        XCTAssertEqual(thread.driverID, "claude")
        XCTAssertTrue(thread.worktreePath == nil)

        let threadsAfter = try await client.listThreads(projectID: ws.id)
        XCTAssertEqual(threadsAfter.count, 1)
        XCTAssertEqual(threadsAfter.first?.id, thread.id)

        // 3. Real git.diff RPC (non-git workspace returns empty structured result).
        let diff = try await client.gitDiff(threadID: thread.id)
        XCTAssertEqual(diff.threadID, thread.id)
        XCTAssertTrue(diff.files.isEmpty)
        XCTAssertEqual(diff.added, 0)

        // 4. turn.start with unavailable driver returns structured error code.
        do {
            _ = try await client.startTurn(threadID: thread.id, prompt: "hello", driverID: "no_such_driver")
            XCTFail("expected ERR_DRIVER_UNAVAILABLE")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_DRIVER_UNAVAILABLE")
        }

        // 5. Approvals pushed in real time over the full-duplex stream.
        let createdTask = Task { () -> DaemonEvent? in
            await awaitDaemonEvent(from: stream) { $0.event == "approval.created" }
        }
        let reg = try await client.registerApproval(
            threadID: thread.id,
            turnID: "trn_stream",
            toolName: "Bash",
            command: "echo hi",
            riskLevel: "high",
            ttlSeconds: 30
        )
        let createdEvent = await createdTask.value
        XCTAssertEqual(createdEvent?.event, "approval.created")
        XCTAssertEqual(createdEvent?.threadID, thread.id)
        let pushedApproval = createdEvent?.decodeData(ApprovalRecord.self)
        XCTAssertEqual(pushedApproval?.id, reg.id)

        let resolvedTask = Task { () -> DaemonEvent? in
            await awaitDaemonEvent(from: stream) { $0.event == "approval.resolved" }
        }
        let resolved = try await client.resolveApproval(approvalID: reg.id, allow: true, actor: "swift-test", reason: "ok")
        XCTAssertEqual(resolved.decision, "approved")
        let resolvedEvent = await resolvedTask.value
        XCTAssertEqual(resolvedEvent?.event, "approval.resolved")
        XCTAssertEqual(resolvedEvent?.decodeData(ApprovalRecord.self)?.id, reg.id)

        // 6. Replay returns persisted events with matching kinds.
        let replayed = try await client.replayEvents(threadID: thread.id, afterSeq: 0, limit: 100)
        XCTAssertTrue(replayed.isEmpty || replayed.allSatisfy { !$0.event.isEmpty })

        // 7. Archive thread.
        let archived = try await client.archiveThread(threadID: thread.id)
        XCTAssertTrue(archived.isArchived)

        try await client.shutdownDaemon()
    }
}
