import AppKit
import Foundation
import Observation
import OneAgentCore

enum CLIDriver: String, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case kimi

    var id: String { rawValue }

    var enforcedByOneAgent: Bool {
        self != .kimi
    }
}

enum ThreadState: String, Sendable {
    case running
    case approvalPending = "approval_pending"
    case idle
    case completed
}

struct WorkspaceProject: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var rootPath: String
}

struct AgentThread: Identifiable, Hashable, Sendable {
    let id: String
    var projectID: String
    var title: String
    var driver: CLIDriver
    var status: ThreadState
    var worktreeEnabled: Bool
    var worktreeBranch: String?
    var enforcedByOneAgent: Bool
}

struct ToolStepItem: Identifiable, Hashable, Sendable {
    let id = UUID()
    let name: String
    let detail: String
    let durationMs: Int
}

struct ConversationMessage: Identifiable, Sendable {
    enum Role: Sendable {
        case user
        case assistant
        case system
    }

    let id: String
    let role: Role
    let text: String
    let toolSteps: [ToolStepItem]
    let codeFilename: String?
    let codeLanguage: String?
    let codeBody: String?
    let timestamp: String
}

struct DiffLineItem: Identifiable, Sendable {
    enum Kind: Sendable {
        case context
        case addition
        case deletion
    }

    let id = UUID()
    let lineNumber: Int
    let kind: Kind
    let content: String
}

struct InlineReviewComment: Identifiable, Sendable {
    let id: String
    let author: String
    let lineNumber: Int
    let body: String
}

struct ThreadDiffSnapshot: Sendable {
    let filePath: String
    let added: Int
    let removed: Int
    let lines: [DiffLineItem]
    var comments: [InlineReviewComment]
}

@MainActor
@Observable
final class WorkbenchStore {
    enum DaemonConnectionState: String {
        case offline
        case connecting
        case connected
    }

    var projects: [WorkspaceProject]
    var activeProjectID: String
    var threads: [AgentThread]
    var activeThreadID: String
    var messagesByThread: [String: [ConversationMessage]]
    var diffsByThread: [String: ThreadDiffSnapshot]
    var approvals: [ApprovalRecord]
    var daemonStatus: DaemonStatus?
    var connectionState: DaemonConnectionState = .offline

    var themeMode: AppThemeMode = .system
    var localeMode: AppLocaleMode = .system
    var touchIDForHighRisk: Bool = true
    var showInspector: Bool = true
    var showTerminal: Bool = true
    var showNewThreadSheet: Bool = false
    var showSettingsSheet: Bool = false
    var inspectorTab: Int = 0 // 0 = Diff, 1 = Runtime Inspector
    var errorBanner: String?
    var draftPrompt: String = ""
    var draftComment: String = ""
    var nowTick: Date = Date()

    let isScreenshotMode: Bool
    private let launcher: DaemonLauncher
    private let gateCoordinator: ApprovalGateCoordinator
    private let notifier: MacOSNotificationDispatcher
    private var ttlTimer: Timer?
    private var memoryTimer: Timer?
    private var daemonClient: UDSIPCClient?

    var onAppearanceChanged: ((AppThemeMode) -> Void)?
    var onLocaleChanged: ((AppLocaleMode) -> Void)?

    init(
        launcher: DaemonLauncher,
        initialTheme: AppThemeMode = .system,
        initialLocale: AppLocaleMode = .system,
        isScreenshotMode: Bool = false
    ) {
        self.launcher = launcher
        self.isScreenshotMode = isScreenshotMode
        self.notifier = MacOSNotificationDispatcher()
        self.gateCoordinator = ApprovalGateCoordinator(
            authProvider: LocalAuthenticationProvider(),
            notifier: self.notifier
        )
        self.themeMode = initialTheme
        self.localeMode = initialLocale

        self.projects = [
            WorkspaceProject(
                id: "prj_oneagent",
                name: "oneagent",
                rootPath: FileManager.default.currentDirectoryPath
            ),
            WorkspaceProject(
                id: "prj_demo_app",
                name: "demo-app",
                rootPath: "/workspace/demo-app"
            ),
        ]
        self.activeProjectID = "prj_oneagent"

        self.threads = [
            AgentThread(
                id: "thr_01_auth",
                projectID: "prj_oneagent",
                title: "Refactor JWT token rotation",
                driver: .claude,
                status: .approvalPending,
                worktreeEnabled: true,
                worktreeBranch: "wt/auth-refactor",
                enforcedByOneAgent: true
            ),
            AgentThread(
                id: "thr_02_worktree",
                projectID: "prj_oneagent",
                title: "Audit orchestrator worktree locks",
                driver: .codex,
                status: .running,
                worktreeEnabled: true,
                worktreeBranch: "wt/worktree-audit",
                enforcedByOneAgent: true
            ),
            AgentThread(
                id: "thr_03_kimi",
                projectID: "prj_oneagent",
                title: "Verify Kimi ACP v1 stream framing",
                driver: .kimi,
                status: .idle,
                worktreeEnabled: false,
                worktreeBranch: nil,
                enforcedByOneAgent: false
            ),
        ]
        self.activeThreadID = "thr_01_auth"

        self.messagesByThread = [
            "thr_01_auth": [
                ConversationMessage(
                    id: "msg_1",
                    role: .user,
                    text: "Update internal/orchestrator/approval.go to enforce O_NOFOLLOW symlink checks and run go test -race ./internal/...",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: "22:18"
                ),
                ConversationMessage(
                    id: "msg_2",
                    role: .assistant,
                    text: "Validated canonical workspace boundaries and added component-wise os.Lstat symlink guards returning structured ERR_PATH_ESCAPE and ERR_SYMLINK_BLOCKED error codes.",
                    toolSteps: [
                        ToolStepItem(name: "fs.read", detail: "internal/orchestrator/approval.go", durationMs: 14),
                        ToolStepItem(name: "git.worktree", detail: "Mounted wt/auth-refactor (per-repo mutex)", durationMs: 39),
                        ToolStepItem(name: "fs.write", detail: "internal/orchestrator/approval.go (+28/-4)", durationMs: 18),
                    ],
                    codeFilename: "internal/orchestrator/approval.go",
                    codeLanguage: "Go",
                    codeBody: """
                    if fi.Mode()&os.ModeSymlink != 0 {
                        return "", fmt.Errorf("%w: %q", ErrSymlinkBlocked, cur)
                    }
                    """,
                    timestamp: "22:19"
                ),
            ],
            "thr_02_worktree": [
                ConversationMessage(
                    id: "msg_3",
                    role: .user,
                    text: "Verify concurrent CreateWorktree and RemoveWorktree against the same canonical repo root under -race.",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: "22:15"
                ),
                ConversationMessage(
                    id: "msg_4",
                    role: .assistant,
                    text: "All 4 parallel goroutines passed under go test -race with per-repo sync.Mutex serialization.",
                    toolSteps: [
                        ToolStepItem(name: "git.worktree", detail: "CreateWorktree x4 + RemoveWorktree x4", durationMs: 280),
                    ],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: "22:16"
                ),
            ],
            "thr_03_kimi": [
                ConversationMessage(
                    id: "msg_5",
                    role: .assistant,
                    text: "Live kimi 2.11.1 acp handshake verified with protocolVersion=1 and non-empty authMethods compatibility.",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: "22:12"
                ),
            ],
        ]

        self.diffsByThread = [
            "thr_01_auth": ThreadDiffSnapshot(
                filePath: "internal/orchestrator/approval.go",
                added: 6,
                removed: 2,
                lines: [
                    DiffLineItem(lineNumber: 194, kind: .context, content: "cleanTarget := filepath.Clean(candidate)"),
                    DiffLineItem(lineNumber: 195, kind: .deletion, content: "if !strings.HasPrefix(cleanTarget, canonRoot) {"),
                    DiffLineItem(lineNumber: 196, kind: .deletion, content: "    return \"\", ErrOutsideRoot"),
                    DiffLineItem(lineNumber: 195, kind: .addition, content: "rel, err := filepath.Rel(canonRoot, cleanTarget)"),
                    DiffLineItem(lineNumber: 196, kind: .addition, content: "if err != nil || rel == \"..\" || strings.HasPrefix(rel, \"..\"+sep) {"),
                    DiffLineItem(lineNumber: 197, kind: .addition, content: "    return \"\", fmt.Errorf(\"%w: %q\", ErrPathEscape, targetPath)"),
                    DiffLineItem(lineNumber: 198, kind: .addition, content: "}"),
                    DiffLineItem(lineNumber: 199, kind: .addition, content: "// Walk every existing component with os.Lstat (O_NOFOLLOW)"),
                ],
                comments: [
                    InlineReviewComment(
                        id: "cmt_1",
                        author: "Codex · Review",
                        lineNumber: 199,
                        body: "Component-wise Lstat eliminates symlink TOCTOU even when creating a new file."
                    ),
                ]
            ),
        ]

        let iso = ISO8601DateFormatter()
        let demoExp = iso.string(from: Date().addingTimeInterval(45))
        self.approvals = [
            ApprovalRecord(
                id: "apr_demo_01",
                threadID: "thr_01_auth",
                turnID: "trn_01",
                toolName: "shell_exec",
                targetPath: "internal/orchestrator/approval.go",
                command: "go test -race -count=1 ./internal/...",
                riskLevel: "high",
                decision: "pending",
                actor: nil,
                reason: nil,
                createdAt: iso.string(from: Date()),
                expiresAt: demoExp
            ),
        ]
    }

    // MARK: - Localization Helpers

    var effectiveLocale: String {
        OneAgentL10n.resolvedLocaleIdentifier(override: localeMode == .system ? nil : localeMode.rawValue)
    }

    func L(_ key: String) -> String {
        OneAgentL10n.string(key, localeIdentifier: localeMode == .system ? nil : localeMode.rawValue)
    }

    func Lf(_ key: String, _ args: CVarArg...) -> String {
        let tpl = L(key)
        return String(format: tpl, arguments: args)
    }

    // MARK: - Computed Selections

    var activeThread: AgentThread? {
        threads.first(where: { $0.id == activeThreadID }) ?? threads.first
    }

    var activeProjectThreads: [AgentThread] {
        threads.filter { $0.projectID == activeProjectID }
    }

    var pendingApprovals: [ApprovalRecord] {
        approvals.filter { $0.decision == "pending" }
    }

    // MARK: - Lifecycle & UDS Daemon Sync

    func start() {
        ttlTimer?.invalidate()
        ttlTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.nowTick = Date()
            }
        }
        memoryTimer?.invalidate()
        if Diagnostics.isEnabled {
            memoryTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    Diagnostics.recordMemorySample(daemonPID: self.launcher.daemonPID)
                }
            }
        }
        Task {
            await connectDaemon()
        }
    }

    func stop() {
        ttlTimer?.invalidate()
        ttlTimer = nil
        memoryTimer?.invalidate()
        memoryTimer = nil
        daemonClient?.close()
        daemonClient = nil
    }

    func connectDaemon() async {
        connectionState = .connecting
        let launcherRef = self.launcher
        do {
            let (status, client) = try await Task.detached(priority: .userInitiated) {
                let st = try launcherRef.ensureRunning(timeoutSeconds: 4.0)
                let cli = try launcherRef.client()
                return (st, cli)
            }.value
            self.daemonStatus = status
            self.daemonClient = client
            self.connectionState = .connected
            if Diagnostics.isEnabled {
                Diagnostics.recordMemorySample(daemonPID: self.launcher.daemonPID)
            }

            if !isScreenshotMode {
                _ = await notifier.requestAuthorizationIfNeeded()
                if let savedLocale = try? await client.getSetting(key: "locale", as: String.self) {
                    let mode = AppLocaleMode.fromDaemonValue(savedLocale)
                    if self.localeMode == .system && mode != .system {
                        self.localeMode = mode
                        self.onLocaleChanged?(mode)
                    }
                }
            }
            await refreshApprovals(preserveDemoIfEmpty: true)
        } catch {
            self.connectionState = .offline
            reportError(error)
        }
    }

    func refreshApprovals(preserveDemoIfEmpty: Bool = false) async {
        guard let client = daemonClient else { return }
        do {
            let list = try await client.listApprovals()
            if !list.isEmpty || !preserveDemoIfEmpty {
                self.approvals = list
            }
        } catch {
            reportError(error)
        }
    }

    func simulateApproval() {
        let iso = ISO8601DateFormatter()
        let tid = activeThread?.id ?? "thr_01_auth"
        if let client = daemonClient {
            Task {
                do {
                    let reg = try await client.registerApproval(
                        threadID: tid,
                        turnID: "trn_sim",
                        toolName: "shell_exec",
                        targetPath: "internal/cli/daemon.go",
                        command: "git push --force-with-lease origin wt/auth-refactor",
                        riskLevel: "high",
                        ttlSeconds: 45
                    )
                    self.approvals.insert(reg, at: 0)
                    try? await self.notifier.notifyApprovalArrival(reg, localeIdentifier: self.effectiveLocale)
                } catch {
                    self.reportError(error)
                }
            }
        } else {
            let rec = ApprovalRecord(
                id: "apr_\(UUID().uuidString.prefix(8).lowercased())",
                threadID: tid,
                turnID: "trn_sim",
                toolName: "shell_exec",
                targetPath: "internal/cli/daemon.go",
                command: "git push --force-with-lease origin wt/auth-refactor",
                riskLevel: "high",
                decision: "pending",
                actor: nil,
                reason: nil,
                createdAt: iso.string(from: Date()),
                expiresAt: iso.string(from: Date().addingTimeInterval(45))
            )
            approvals.insert(rec, at: 0)
        }
    }

    func resolveApproval(_ record: ApprovalRecord, allow: Bool) {
        Task {
            if let client = daemonClient, !record.id.hasPrefix("apr_demo_") {
                do {
                    let resolved: ApprovalRecord
                    if allow && touchIDForHighRisk && record.riskLevel.lowercased() == "high" {
                        resolved = try await gateCoordinator.resolveWithGuard(
                            client: client,
                            record: record,
                            allow: allow,
                            reason: allow ? "approved in macos native app" : "denied in macos native app",
                            localeIdentifier: effectiveLocale
                        )
                    } else {
                        resolved = try await client.resolveApproval(
                            approvalID: record.id,
                            allow: allow,
                            actor: "macos-native",
                            reason: allow ? "approved" : "denied"
                        )
                    }
                    applyResolvedApproval(resolved)
                } catch {
                    reportError(error)
                }
            } else {
                let updated = ApprovalRecord(
                    id: record.id,
                    threadID: record.threadID,
                    turnID: record.turnID,
                    toolName: record.toolName,
                    targetPath: record.targetPath,
                    command: record.command,
                    riskLevel: record.riskLevel,
                    decision: allow ? "approved" : "denied",
                    actor: "macos-native",
                    reason: nil,
                    createdAt: record.createdAt,
                    expiresAt: record.expiresAt
                )
                applyResolvedApproval(updated)
            }
        }
    }

    private func applyResolvedApproval(_ resolved: ApprovalRecord) {
        if let idx = approvals.firstIndex(where: { $0.id == resolved.id }) {
            approvals[idx] = resolved
        }
        if let tIdx = threads.firstIndex(where: { $0.id == resolved.threadID }),
           threads[tIdx].status == .approvalPending
        {
            threads[tIdx].status = resolved.decision == "approved" ? .running : .idle
        }
    }

    func remainingTTLSeconds(for record: ApprovalRecord) -> Int {
        guard let expStr = record.expiresAt else { return 0 }
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        let expDate = isoFrac.date(from: expStr) ?? isoPlain.date(from: expStr)
        guard let expDate else { return 0 }
        return max(0, Int(ceil(expDate.timeIntervalSince(nowTick))))
    }

    func createThread(title: String, driver: CLIDriver, worktreeEnabled: Bool, branch: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let tid = "thr_\(UUID().uuidString.prefix(8).lowercased())"
        let wtBranch = worktreeEnabled ? (branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "wt/\(tid)" : branch) : nil
        let thread = AgentThread(
            id: tid,
            projectID: activeProjectID,
            title: trimmed,
            driver: driver,
            status: .idle,
            worktreeEnabled: worktreeEnabled,
            worktreeBranch: wtBranch,
            enforcedByOneAgent: driver.enforcedByOneAgent
        )
        threads.insert(thread, at: 0)
        messagesByThread[tid] = [
            ConversationMessage(
                id: "msg_\(UUID().uuidString.prefix(6))",
                role: .system,
                text: "driver=\(driver.rawValue)\(wtBranch.map { " · worktree=\($0)" } ?? "")",
                toolSteps: [],
                codeFilename: nil,
                codeLanguage: nil,
                codeBody: nil,
                timestamp: currentTimeString()
            ),
        ]
        activeThreadID = tid
        showNewThreadSheet = false
    }

    func sendPrompt() {
        let text = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let tid = activeThread?.id else { return }
        flushMessagesBatch(threadID: tid, newMessages: [
            ConversationMessage(
                id: "msg_\(UUID().uuidString.prefix(6))",
                role: .user,
                text: text,
                toolSteps: [],
                codeFilename: nil,
                codeLanguage: nil,
                codeBody: nil,
                timestamp: currentTimeString()
            ),
        ])
        draftPrompt = ""
    }

    /// Applies a batch of streaming or user messages to the active thread while timing UI flush overhead in Debug mode.
    func flushMessagesBatch(threadID: String, newMessages: [ConversationMessage], traceID: String? = nil) {
        guard !newMessages.isEmpty else { return }
        let span = Diagnostics.beginSpan(layer: "macos.ui", op: "ui.message_flush", traceID: traceID)
        var list = messagesByThread[threadID] ?? []
        list.append(contentsOf: newMessages)
        messagesByThread[threadID] = list
        if span.active {
            let bytes = newMessages.reduce(0) { $0 + $1.text.utf8.count + ($1.codeBody?.utf8.count ?? 0) }
            span.end(bytesIn: bytes, extra: ["count": newMessages.count])
        }
    }

    func addInlineComment() {
        let body = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let tid = activeThread?.id, var diff = diffsByThread[tid] else { return }
        let lineNo = diff.lines.last?.lineNumber ?? 1
        diff.comments.append(
            InlineReviewComment(
                id: "cmt_\(UUID().uuidString.prefix(6))",
                author: L("inspector.comment_self"),
                lineNumber: lineNo,
                body: body
            )
        )
        diffsByThread[tid] = diff
        draftComment = ""
    }

    func setTheme(_ mode: AppThemeMode) {
        themeMode = mode
        onAppearanceChanged?(mode)
        if let client = daemonClient {
            Task {
                try? await client.setSetting(key: "appearance", value: mode.rawValue)
            }
        }
    }

    func setActiveThreadDriver(_ driver: CLIDriver) {
        guard let idx = threads.firstIndex(where: { $0.id == activeThreadID }) else { return }
        threads[idx].driver = driver
        threads[idx].enforcedByOneAgent = driver.enforcedByOneAgent
    }

    func setLocale(_ mode: AppLocaleMode) {
        localeMode = mode
        onLocaleChanged?(mode)
        if let client = daemonClient {
            Task {
                try? await client.setSetting(key: "locale", value: mode.daemonValue)
            }
        }
    }

    func revealPath(_ relativePath: String) {
        let basePath = projects.first(where: { $0.id == activeProjectID })?.rootPath ?? FileManager.default.currentDirectoryPath
        let fullURL = URL(fileURLWithPath: basePath).appendingPathComponent(relativePath)
        if let client = daemonClient {
            Task {
                do {
                    let safePath = try await client.validateOpenPath(rootDir: basePath, targetPath: fullURL.path)
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: safePath)])
                } catch {
                    reportError(error)
                }
            }
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([fullURL])
        }
    }

    func reportError(_ error: Error) {
        if let ipcErr = error as? IPCError {
            errorBanner = OneAgentL10n.formatDaemonError(
                errorCode: ipcErr.errorCode,
                fallbackMessage: ipcErr.localizedDescription,
                localeIdentifier: effectiveLocale
            )
        } else {
            errorBanner = OneAgentL10n.formatDaemonError(
                errorCode: nil,
                fallbackMessage: error.localizedDescription,
                localeIdentifier: effectiveLocale
            )
        }
    }

    private func currentTimeString() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: Date())
    }
}
