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

        // 6. Replay on a thread with no persisted turn events returns an empty page.
        let replayPage = try await client.replayEventsPage(threadID: thread.id, afterSeq: 0, limit: 100)
        XCTAssertTrue(replayPage.events.isEmpty)
        XCTAssertFalse(replayPage.hasMore)

        // 7. Archive thread.
        let archived = try await client.archiveThread(threadID: thread.id)
        XCTAssertTrue(archived.isArchived)

        try await client.shutdownDaemon()
    }

    func testWorktreeManagementAndDiffCommentRPCsEndToEnd() async throws {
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

        // Prepare a real git repository with an initial commit on `main`.
        let repo = dir.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        _ = try runGit(["init", "-b", "main"], cwd: repo)
        _ = try runGit(["config", "user.email", "test@oneagent.local"], cwd: repo)
        _ = try runGit(["config", "user.name", "OneAgent Test"], cwd: repo)
        let baseFile = repo.appendingPathComponent("base.txt")
        try "base\n".write(to: baseFile, atomically: true, encoding: .utf8)
        _ = try runGit(["add", "base.txt"], cwd: repo)
        _ = try runGit(["commit", "-m", "initial"], cwd: repo)

        let ws = try await client.addWorkspace(name: "git-ws", rootPath: repo.path)
        let diffThread = try await client.createThread(
            projectID: ws.id,
            title: "Diff and worktree thread",
            driverID: "claude",
            workspacePath: repo.path,
            worktreeEnabled: true,
            branch: "wt/swift-diff"
        )
        let wtPath = diffThread.worktreePath ?? ""
        XCTAssertFalse(wtPath.isEmpty)
        XCTAssertEqual(diffThread.worktreeBranch, "wt/swift-diff")

        // 1. worktree.list enriches main + linked thread worktree.
        let listed = try await client.listWorktrees(workspaceID: ws.id)
        XCTAssertEqual(listed.workspaceID, ws.id)
        XCTAssertGreaterThanOrEqual(listed.worktrees.count, 2)
        let mainRow = listed.worktrees.first(where: { $0.isMain })
        XCTAssertNotNil(mainRow)
        XCTAssertEqual(mainRow?.branch, "main")
        let linked = listed.worktrees.first(where: { $0.threadID == diffThread.id })
        XCTAssertNotNil(linked)
        XCTAssertEqual(linked?.branch, "wt/swift-diff")
        XCTAssertEqual(linked?.threadTitle, "Diff and worktree thread")
        XCTAssertFalse(linked?.isMain ?? true)

        // 2. Uncommitted change in the worktree surfaces through git.diff.
        let wtURL = URL(fileURLWithPath: wtPath)
        try "base\nchanged in worktree\n".write(
            to: wtURL.appendingPathComponent("base.txt"),
            atomically: true,
            encoding: .utf8
        )
        let diff = try await client.gitDiff(threadID: diffThread.id)
        XCTAssertEqual(diff.files.first?.path, "base.txt")
        XCTAssertGreaterThanOrEqual(diff.files.first?.added ?? 0, 1)
        let listedDirty = try await client.listWorktrees(workspaceID: ws.id)
        XCTAssertEqual(listedDirty.worktrees.first(where: { $0.threadID == diffThread.id })?.dirty, true)

        // 3. Diff comments persist and assemble into localized next-turn prompts.
        let record = try await client.addDiffComment(
            threadID: diffThread.id,
            filePath: "base.txt",
            lineNumber: 2,
            author: "Swift Test",
            body: "Keep the wording concise"
        )
        XCTAssertEqual(record.threadID, diffThread.id)
        XCTAssertEqual(record.filePath, "base.txt")
        XCTAssertEqual(record.lineNumber, 2)
        XCTAssertEqual(record.state, "open")
        let comments = try await client.listDiffComments(threadID: diffThread.id)
        XCTAssertEqual(comments.map(\.id), [record.id])

        let assembledEN = try await client.assembleFixPrompt(threadID: diffThread.id, locale: "en-US")
        XCTAssertEqual(assembledEN.commentCount, 1)
        XCTAssertTrue(assembledEN.prompt.contains("Please address"))
        XCTAssertTrue(assembledEN.prompt.contains("base.txt:2"))
        XCTAssertTrue(assembledEN.prompt.contains("Keep the wording concise"))

        let assembledZH = try await client.assembleFixPrompt(threadID: diffThread.id, locale: "zh-CN")
        XCTAssertEqual(assembledZH.commentCount, 1)
        XCTAssertTrue(assembledZH.prompt.contains("请根据"))
        let markedSent = try await client.listDiffComments(threadID: diffThread.id)
        XCTAssertEqual(markedSent.first?.state, "sent")

        let deleted = try await client.deleteDiffComment(commentID: record.id)
        XCTAssertTrue(deleted)
        let afterDelete = try await client.listDiffComments(threadID: diffThread.id)
        XCTAssertTrue(afterDelete.isEmpty)
        let assembledEmpty = try await client.assembleFixPrompt(threadID: diffThread.id, locale: "en-US")
        XCTAssertEqual(assembledEmpty.commentCount, 0)
        XCTAssertTrue(assembledEmpty.prompt.isEmpty)

        // 4. Commit the worktree change and merge it back into main.
        _ = try runGit(["config", "user.email", "test@oneagent.local"], cwd: wtURL)
        _ = try runGit(["config", "user.name", "OneAgent Test"], cwd: wtURL)
        _ = try runGit(["add", "base.txt"], cwd: wtURL)
        _ = try runGit(["commit", "-m", "worktree change"], cwd: wtURL)
        let merged = try await client.mergeWorktree(threadID: diffThread.id, targetBranch: "main")
        XCTAssertTrue(merged.merged)
        XCTAssertEqual(merged.targetBranch, "main")
        XCTAssertNotEqual(merged.commitSHA, "")
        XCTAssertTrue(try String(contentsOf: baseFile, encoding: .utf8).contains("changed in worktree"))

        // 5. Conflicting merge is aborted safely, leaving main clean.
        let conflictA = try await client.createThread(
            projectID: ws.id,
            title: "Conflict A",
            driverID: "claude",
            workspacePath: repo.path,
            worktreeEnabled: true,
            branch: "wt/conflict-a"
        )
        let conflictB = try await client.createThread(
            projectID: ws.id,
            title: "Conflict B",
            driverID: "claude",
            workspacePath: repo.path,
            worktreeEnabled: true,
            branch: "wt/conflict-b"
        )
        let pathA = URL(fileURLWithPath: conflictA.worktreePath ?? "")
        let pathB = URL(fileURLWithPath: conflictB.worktreePath ?? "")
        XCTAssertNotEqual(pathA.path, "")
        XCTAssertNotEqual(pathB.path, "")
        try "base\nconflict A\n".write(to: pathA.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
        try "base\nconflict B\n".write(to: pathB.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
        for worktreeURL in [pathA, pathB] {
            _ = try runGit(["config", "user.email", "test@oneagent.local"], cwd: worktreeURL)
            _ = try runGit(["config", "user.name", "OneAgent Test"], cwd: worktreeURL)
            _ = try runGit(["add", "base.txt"], cwd: worktreeURL)
            _ = try runGit(["commit", "-m", "conflict edit"], cwd: worktreeURL)
        }
        let mergedA = try await client.mergeWorktree(threadID: conflictA.id, targetBranch: "main")
        XCTAssertTrue(mergedA.merged)
        do {
            _ = try await client.mergeWorktree(threadID: conflictB.id, targetBranch: "main")
            XCTFail("expected ERR_WORKTREE_CONFLICT")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_WORKTREE_CONFLICT")
        }
        XCTAssertTrue(try String(contentsOf: baseFile, encoding: .utf8).contains("conflict A"))
        XCTAssertEqual(try runGit(["status", "--porcelain"], cwd: repo).trimmingCharacters(in: .whitespacesAndNewlines), "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.appendingPathComponent(".git/MERGE_HEAD").path))

        // 6. worktree.remove deletes the worktree and clears the thread binding.
        let removed = try await client.removeWorktree(threadID: conflictB.id, force: false)
        XCTAssertTrue(removed)
        let listedAfterRemove = try await client.listWorktrees(workspaceID: ws.id)
        XCTAssertNil(listedAfterRemove.worktrees.first(where: { $0.threadID == conflictB.id }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pathB.path))
        let threadsAfterRemove = try await client.listThreads(projectID: ws.id)
        XCTAssertTrue((threadsAfterRemove.first(where: { $0.id == conflictB.id })?.worktreePath ?? "").isEmpty)

        // 7. Dirty worktree refuses non-forced removal with ERR_WORKTREE_CONFLICT, then force succeeds.
        let dirtyThread = try await client.createThread(
            projectID: ws.id,
            title: "Dirty worktree",
            driverID: "claude",
            workspacePath: repo.path,
            worktreeEnabled: true,
            branch: "wt/dirty-swift"
        )
        let dirtyPath = dirtyThread.worktreePath ?? ""
        XCTAssertFalse(dirtyPath.isEmpty)
        try "uncommitted dirty edit\n".write(
            to: URL(fileURLWithPath: dirtyPath).appendingPathComponent("base.txt"),
            atomically: true,
            encoding: .utf8
        )
        do {
            _ = try await client.removeWorktree(threadID: dirtyThread.id, force: false)
            XCTFail("expected ERR_WORKTREE_CONFLICT for dirty worktree")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_WORKTREE_CONFLICT")
        }
        let forcedRemoved = try await client.removeWorktree(threadID: dirtyThread.id, force: true)
        XCTAssertTrue(forcedRemoved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirtyPath))

        try await client.shutdownDaemon()
    }

    private func runGit(_ args: [String], cwd: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = cwd
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_SYSTEM"] = "/dev/null"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        process.environment = env
        try process.run()
        // Drain both pipes fully before waiting so large stderr never deadlocks the child.
        let stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            throw NSError(
                domain: "git",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(stderr)"]
            )
        }
        return stdout
    }
}
