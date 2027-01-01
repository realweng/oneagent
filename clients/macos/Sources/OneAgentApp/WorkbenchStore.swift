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

    init(daemonStatus: String) {
        switch daemonStatus {
        case "running": self = .running
        case "approval_pending": self = .approvalPending
        case "completed": self = .completed
        default: self = .idle
        }
    }
}

struct WorkspaceProject: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var rootPath: String
    var isGitRepo: Bool = false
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
    var workspacePath: String = ""
    var worktreePath: String? = nil
    var model: String = ""
    var reasoningEffort: String = ""
    var permissionMode: String = ""
    var parentThreadID: String = ""
    var role: String = "primary"
    var isolationMode: String = ""

    init(
        id: String,
        projectID: String,
        title: String,
        driver: CLIDriver,
        status: ThreadState,
        worktreeEnabled: Bool,
        worktreeBranch: String?,
        enforcedByOneAgent: Bool,
        workspacePath: String = "",
        worktreePath: String? = nil,
        model: String = "",
        reasoningEffort: String = "",
        permissionMode: String = "",
        parentThreadID: String = "",
        role: String = "primary",
        isolationMode: String = ""
    ) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.driver = driver
        self.status = status
        self.worktreeEnabled = worktreeEnabled
        self.worktreeBranch = worktreeBranch
        self.enforcedByOneAgent = enforcedByOneAgent
        self.workspacePath = workspacePath
        self.worktreePath = worktreePath
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.permissionMode = permissionMode
        self.parentThreadID = parentThreadID
        self.role = role
        self.isolationMode = isolationMode
    }

    init(info: ThreadInfo, fallbackProjectID: String = "") {
        let driver = CLIDriver(rawValue: info.driverID) ?? .claude
        let resolvedProject = (info.projectID?.isEmpty == false) ? info.projectID! : fallbackProjectID
        let hasWorktree = !(info.worktreePath ?? "").isEmpty || !(info.worktreeBranch ?? "").isEmpty
        self.id = info.id
        self.projectID = resolvedProject
        self.title = info.title.isEmpty ? info.driverID : info.title
        self.driver = driver
        self.status = ThreadState(daemonStatus: info.status)
        self.worktreeEnabled = hasWorktree
        self.worktreeBranch = (info.worktreeBranch?.isEmpty == false) ? info.worktreeBranch : nil
        self.enforcedByOneAgent = driver.enforcedByOneAgent
        self.workspacePath = info.workspacePath
        self.worktreePath = (info.worktreePath?.isEmpty == false) ? info.worktreePath : nil
        self.model = (info.model?.isEmpty == false) ? info.model! : ""
        self.reasoningEffort = (info.reasoningEffort?.isEmpty == false) ? info.reasoningEffort! : ""
        self.permissionMode = (info.permissionMode?.isEmpty == false) ? info.permissionMode! : ""
        self.parentThreadID = info.parentThreadID ?? ""
        self.role = (info.role?.isEmpty == false) ? info.role! : "primary"
        self.isolationMode = info.isolationMode ?? ""
    }
}

struct ToolStepItem: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let detail: String
    let durationMs: Int

    init(id: String = UUID().uuidString, name: String, detail: String, durationMs: Int) {
        self.id = id
        self.name = name
        self.detail = detail
        self.durationMs = durationMs
    }
}

struct MessageMetrics: Equatable, Sendable {
    var inputTokens: Int
    var outputTokens: Int
    var cacheReadTokens: Int
    var cacheCreationTokens: Int
    var contextUsedTokens: Int
    var contextWindow: Int
    var contextPercent: Double
    var cacheHitPercent: Double
    var ttftMs: Int64
    var genTPS: Double
    var e2eTPS: Double
    var totalDurationMs: Int64
    var approx: Bool
}

struct ContextUsageState: Equatable, Sendable {
    var usedTokens: Int
    var window: Int
    var percent: Double
    var threshold: Double
    var compacted: Bool
    var needsCompaction: Bool

    var isWarning: Bool { percent >= 80.0 }
}

struct CompactionCardInfo: Equatable, Sendable {
    var method: String
    var focusNote: String
    var previousSession: String
    var tokensBefore: Int
    var tokensAfter: Int
    var contextPercent: Double
    var automatic: Bool
    var compactedAtMs: Int64
    var summary: String
}

struct HandoffCardInfo: Equatable, Sendable {
    var segmentID: String
    var fromDriver: String
    var toDriver: String
    var originalGoal: String
    var decisions: [String]
    var gitStatus: [String]
    var gitDiffStat: String
    var comments: [HandoffCommentRef]
    var breakpoint: String
    var capsuleBytes: Int
    var createdAtMs: Int64
}

struct QuotaHandoffState: Equatable, Sendable {
    var threadID: String
    var errorCode: String
    var message: String
    var suggestedDrivers: [String]
}

struct CheckpointDiffState: Identifiable, Equatable, Sendable {
    let id = UUID()
    var threadID: String
    var turnID: String
    var title: String
    var diff: String
}

struct ConversationMessage: Identifiable, Sendable {
    enum Role: Sendable {
        case user
        case assistant
        case system
        case compaction
        case handoff
    }

    let id: String
    let role: Role
    var text: String
    var toolSteps: [ToolStepItem]
    let codeFilename: String?
    let codeLanguage: String?
    let codeBody: String?
    let timestamp: String
    var metrics: MessageMetrics? = nil
    var compaction: CompactionCardInfo? = nil
    var handoff: HandoffCardInfo? = nil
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
    var hunkHeader: String = ""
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
    var worktrees: [WorktreeInfo] = []
    var worktreesRepoPath: String = ""
    var worktreesCurrentBranch: String = ""
    var worktreeActionInFlight: String?
    var worktreeErrorBanner: String?
    var worktreeNotice: String?
    var worktreesUnavailableMessage: String?
    var threadDiffComments: [String: [DiffCommentRecord]] = [:]
    var isAssemblingFixPrompt: Bool = false
    var daemonStatus: DaemonStatus?
    var connectionState: DaemonConnectionState = .offline

    // Wave 2: dynamic capabilities, per-thread context usage, and compaction progress.
    var capabilitiesByDriver: [String: DriverCapabilities] = [:]
    var contextByThread: [String: ContextUsageState] = [:]
    var compactingThreadIDs: Set<String> = []
    var configSavingThreadIDs: Set<String> = []
    var pendingConfigTask: Task<Void, Never>?

    // Wave 3: cross-driver handoff, subagent tree, and turn checkpoints.
    var checkpointsByThread: [String: [TurnCheckpointInfo]] = [:]
    var subagentsByParent: [String: [SubagentInfo]] = [:]
    var collapsedSubagentParents: Set<String> = []
    var quotaHandoff: QuotaHandoffState?
    var pendingDriverSwitch: CLIDriver?
    var pendingDriverSwitchThreadID: String = ""
    var handoffInFlightThreadID: String?
    var handoffNotice: String?
    var checkpointDiffState: CheckpointDiffState?
    var pendingRestoreCheckpoint: TurnCheckpointInfo?
    var checkpointNotice: String?
    var restoringCheckpointID: String?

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

    // Phase C Settings state: SSH remote MCP, Keychain driver secrets, skill lock.
    // Only non-secret values (host, port, identity path, env names) are persisted to UserDefaults.
    var sshRemoteHost: String = ""
    var sshRemotePort: String = "22"
    var sshRemoteIdentityFile: String = ""
    var sshRemoteBinary: String = "oneagent"
    var sshRemoteTokenEnv: String = "ONEAGENT_MCP_TOKEN"
    var sshLeaseTokenStored: Bool = false
    var sshTesting: Bool = false
    var sshTestMessage: String?
    var sshTestSucceeded: Bool = false
    var driverSecretEnvNames: [String] = []
    var settingsMessage: String?
    var settingsErrorMessage: String?
    var skillLockState: SkillLockStateResponse?
    var skillLockBusy: Bool = false

    // Settings > Update state. Only raw error codes / daemon messages / localization keys are
    // stored (never pre-localized text) so language switches retranslate at render time.
    var updateStatus: UpdateStatus?
    var updateCheckResult: UpdateCheckResult?
    var updateInstallResult: UpdateInstallResult?
    var updateBusy: Bool = false
    var updateErrorCode: String?
    var updateErrorFallback: String?
    var updateNoticeKey: String?

    // Phase E: SMAppService login item state.
    var launchAtLoginEnabled: Bool = false
    var launchAtLoginStatus: LoginItemStatus = .notRegistered

    let isScreenshotMode: Bool
    private let launcher: DaemonLauncher
    private let secretStore: SecretStore
    private let loginItemManager: LoginItemManaging
    private let gateCoordinator: ApprovalGateCoordinator
    private let notifier: MacOSNotificationDispatcher
    private var ttlTimer: Timer?
    private var memoryTimer: Timer?
    private var daemonClient: UDSIPCClient?
    private var eventTask: Task<Void, Never>?
    private var activeTurnIDs: [String: String] = [:]
    private var completedTurnIDs: Set<String> = []
    private var lastAppliedSeq: [String: UInt64] = [:]
    private var historyReplayInProgress = false
    private var bufferedLiveEvents: [DaemonEvent] = []
    private var pendingLocalUserMessageIDs: [String: String] = [:]
    private var expiryRefreshRequested: Set<String> = []
    private var reconnectScheduled = false
    private var isStopping = false
    private var assemblingFixPromptThreadID: String?
    private var failedCommentDrafts: [String: String] = [:]
    private var failedPromptDrafts: [String: String] = [:]
    private var updatePollTask: Task<Void, Never>?
    private var updateActionErrorGeneration = 0
    private var compactedCardKeys: Set<String> = []

    var onAppearanceChanged: ((AppThemeMode) -> Void)?
    var onLocaleChanged: ((AppLocaleMode) -> Void)?

    private static let sshHostDefaultsKey = "oneagent.settings.ssh.host"
    private static let sshPortDefaultsKey = "oneagent.settings.ssh.port"
    private static let sshIdentityDefaultsKey = "oneagent.settings.ssh.identity_file"
    private static let sshBinaryDefaultsKey = "oneagent.settings.ssh.remote_binary"
    private static let sshTokenEnvDefaultsKey = "oneagent.settings.ssh.token_env"
    private static let driverSecretNamesDefaultsKey = "oneagent.settings.secrets.env_names"

    init(
        launcher: DaemonLauncher,
        initialTheme: AppThemeMode = .system,
        initialLocale: AppLocaleMode = .system,
        isScreenshotMode: Bool = false,
        secretStore: SecretStore = SecretStore(),
        loginItemManager: LoginItemManaging = SystemLoginItemManager()
    ) {
        self.launcher = launcher
        self.secretStore = secretStore
        self.loginItemManager = loginItemManager
        self.isScreenshotMode = isScreenshotMode
        self.notifier = MacOSNotificationDispatcher()
        self.gateCoordinator = ApprovalGateCoordinator(
            authProvider: LocalAuthenticationProvider(),
            notifier: self.notifier
        )
        self.themeMode = initialTheme
        self.localeMode = initialLocale

        self.projects = []
        self.activeProjectID = ""
        self.threads = []
        self.activeThreadID = ""
        self.messagesByThread = [:]
        self.diffsByThread = [:]
        self.approvals = []

        if isScreenshotMode {
            loadDeterministicDemoData()
        } else {
            let defaults = UserDefaults.standard
            if let host = defaults.string(forKey: Self.sshHostDefaultsKey) {
                self.sshRemoteHost = host
            }
            if let port = defaults.string(forKey: Self.sshPortDefaultsKey), !port.isEmpty {
                self.sshRemotePort = port
            }
            if let identity = defaults.string(forKey: Self.sshIdentityDefaultsKey) {
                self.sshRemoteIdentityFile = identity
            }
            if let binary = defaults.string(forKey: Self.sshBinaryDefaultsKey), !binary.isEmpty {
                self.sshRemoteBinary = binary
            }
            if let tokenEnv = defaults.string(forKey: Self.sshTokenEnvDefaultsKey), !tokenEnv.isEmpty {
                self.sshRemoteTokenEnv = tokenEnv
            }
            if let names = defaults.stringArray(forKey: Self.driverSecretNamesDefaultsKey) {
                var unique: [String] = []
                for name in names where SecretStore.isValidEnvName(name) && !unique.contains(name) {
                    unique.append(name)
                }
                self.driverSecretEnvNames = unique.sorted()
            }
        }
    }

    /// Deterministic mock data used exclusively for `--screenshot` visual regression captures.
    private func loadDeterministicDemoData() {
        self.projects = [
            WorkspaceProject(
                id: "prj_oneagent",
                name: "oneagent",
                rootPath: FileManager.default.currentDirectoryPath,
                isGitRepo: true
            ),
            WorkspaceProject(
                id: "prj_demo_app",
                name: "demo-app",
                rootPath: FileManager.default.temporaryDirectory.appendingPathComponent("demo-app").path,
                isGitRepo: true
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
                enforcedByOneAgent: true,
                model: "claude-opus-5-6",
                reasoningEffort: "high",
                permissionMode: "plan"
            ),
            AgentThread(
                id: "thr_02_worktree",
                projectID: "prj_oneagent",
                title: "Audit orchestrator worktree locks",
                driver: .codex,
                status: .running,
                worktreeEnabled: true,
                worktreeBranch: "wt/worktree-audit",
                enforcedByOneAgent: true,
                model: "gpt-5.4-codex",
                reasoningEffort: "high",
                permissionMode: "full-auto"
            ),
            AgentThread(
                id: "thr_03_kimi",
                projectID: "prj_oneagent",
                title: "Verify Kimi ACP v1 stream framing",
                driver: .kimi,
                status: .idle,
                worktreeEnabled: false,
                worktreeBranch: nil,
                enforcedByOneAgent: false,
                model: "kimi-k2.5",
                reasoningEffort: "",
                permissionMode: "default"
            ),
        ]
        self.threads.append(
            AgentThread(
                id: "thr_sub_01",
                projectID: "prj_oneagent",
                title: "Audit approval path symlink guard",
                driver: .codex,
                status: .running,
                worktreeEnabled: false,
                worktreeBranch: nil,
                enforcedByOneAgent: true,
                model: "gpt-5.4-codex",
                reasoningEffort: "high",
                permissionMode: "full-auto",
                parentThreadID: "thr_01_auth",
                role: "subagent",
                isolationMode: "readonly"
            )
        )
        self.subagentsByParent["thr_01_auth"] = [
            SubagentInfo(
                threadID: "thr_sub_01",
                parentThreadID: "thr_01_auth",
                title: "Audit approval path symlink guard",
                driverID: "codex",
                isolationMode: "readonly",
                status: "running",
                lastTurnState: "running",
                activeTurnID: "trn_sub_demo",
                worktreePath: nil,
                worktreeBranch: nil,
                lastAssistantText: nil,
                createdAtMs: 1_769_000_100_000,
                updatedAtMs: 1_769_000_200_000
            )
        ]
        self.checkpointsByThread["thr_01_auth"] = [
            TurnCheckpointInfo(
                id: "chk_demo_01",
                threadID: "thr_01_auth",
                turnID: "trn_demo_01",
                ref: "refs/oneagent/checkpoints/thr_01_auth/trn_demo_01",
                commitSHA: "6a7d0d3",
                treeSHA: "demo-tree",
                parentSHA: "5a6c9c2",
                label: "Before turn",
                diffStat: "internal/orchestrator/approval.go | 8 +++++---",
                createdAtMs: 1_769_000_000_000,
                restoredAtMs: nil
            ),
        ]
        self.activeThreadID = "thr_01_auth"
        installDemoCapabilities()
        self.contextByThread = [
            "thr_01_auth": ContextUsageState(
                usedTokens: 174000,
                window: 200000,
                percent: 87.0,
                threshold: 0.85,
                compacted: false,
                needsCompaction: true
            ),
            "thr_02_worktree": ContextUsageState(
                usedTokens: 8400,
                window: 272000,
                percent: 3.1,
                threshold: 0.85,
                compacted: true,
                needsCompaction: false
            ),
            "thr_03_kimi": ContextUsageState(
                usedTokens: 81920,
                window: 256000,
                percent: 32.0,
                threshold: 0.85,
                compacted: false,
                needsCompaction: false
            ),
        ]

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
                    id: "stream_trn_demo_01",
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

        if var list = self.messagesByThread["thr_01_auth"], let idx = list.firstIndex(where: { $0.id == "stream_trn_demo_01" }) {
            list[idx].metrics = MessageMetrics(
                inputTokens: 18240,
                outputTokens: 812,
                cacheReadTokens: 12000,
                cacheCreationTokens: 640,
                contextUsedTokens: 32310,
                contextWindow: 200000,
                contextPercent: 16.2,
                cacheHitPercent: 65.8,
                ttftMs: 640,
                genTPS: 42.3,
                e2eTPS: 12.6,
                totalDurationMs: 8420,
                approx: false
            )
            self.messagesByThread["thr_01_auth"] = list
        }
        if var list = self.messagesByThread["thr_02_worktree"] {
            if let idx = list.firstIndex(where: { $0.id == "msg_4" }) {
                list[idx].metrics = MessageMetrics(
                    inputTokens: 9210,
                    outputTokens: 438,
                    cacheReadTokens: 5120,
                    cacheCreationTokens: 0,
                    contextUsedTokens: 14580,
                    contextWindow: 272000,
                    contextPercent: 5.4,
                    cacheHitPercent: 55.6,
                    ttftMs: 410,
                    genTPS: 38.9,
                    e2eTPS: 15.2,
                    totalDurationMs: 4320,
                    approx: false
                )
            }
            if !list.contains(where: { $0.id == "compact_demo_01" }) {
                list.append(
                    ConversationMessage(
                        id: "compact_demo_01",
                        role: .compaction,
                        text: "",
                        toolSteps: [],
                        codeFilename: nil,
                        codeLanguage: nil,
                        codeBody: nil,
                        timestamp: "22:16",
                        compaction: CompactionCardInfo(
                            method: "core_summary",
                            focusNote: "Keep worktree lock concurrency evidence",
                            previousSession: "session_demo_prev",
                            tokensBefore: 214000,
                            tokensAfter: 8400,
                            contextPercent: 3.1,
                            automatic: true,
                            compactedAtMs: 1_769_000_000_000,
                            summary: "# Compacted Conversation Summary\n\n## Original Goal\nVerify concurrent CreateWorktree and RemoveWorktree under -race.\n\n## Recent Assistant Outcomes\n- All 4 parallel goroutines passed under go test -race.\n\n## Focus for Continuation\nKeep worktree lock concurrency evidence"
                        )
                    )
                )
            }
            self.messagesByThread["thr_02_worktree"] = list
        }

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
                ],
                hunkHeader: "@@ -194,6 +194,10 @@"
            ),
        ]

        let iso = ISO8601DateFormatter()
        self.worktreesRepoPath = FileManager.default.currentDirectoryPath
        self.worktreesCurrentBranch = "main"
        self.worktrees = [
            WorktreeInfo(
                path: FileManager.default.currentDirectoryPath,
                head: "6a7d0d3",
                branch: "main",
                isMain: true,
                dirty: false,
                threadID: nil,
                threadTitle: nil,
                threadStatus: nil
            ),
            WorktreeInfo(
                path: "\(FileManager.default.currentDirectoryPath)/../oneagent-wt-auth-refactor",
                head: "c41e9b2",
                branch: "wt/auth-refactor",
                isMain: false,
                dirty: true,
                threadID: "thr_01_auth",
                threadTitle: "Refactor JWT token rotation",
                threadStatus: "running"
            ),
            WorktreeInfo(
                path: "\(FileManager.default.currentDirectoryPath)/../oneagent-wt-worktree-audit",
                head: "9f02ad8",
                branch: "wt/worktree-audit",
                isMain: false,
                dirty: false,
                threadID: "thr_02_worktree",
                threadTitle: "Audit orchestrator worktree locks",
                threadStatus: "idle"
            ),
        ]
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

        self.sshRemoteHost = "devbox.oneagent.local"
        self.sshRemotePort = "22"
        self.sshRemoteIdentityFile = "~/.ssh/id_ed25519"
        self.sshRemoteBinary = "oneagent"
        self.sshRemoteTokenEnv = "ONEAGENT_MCP_TOKEN"
        self.sshLeaseTokenStored = true
        self.driverSecretEnvNames = ["ANTHROPIC_API_KEY", "GITHUB_TOKEN"]
        self.skillLockState = SkillLockStateResponse(
            workspacePath: FileManager.default.currentDirectoryPath,
            locked: true,
            lockPath: "skills.lock.json",
            root: ".oneagent/skills",
            fileCount: 4,
            valid: true,
            driftFiles: [],
            message: nil
        )
    }

    private func installDemoCapabilities() {
        let claude = DriverCapabilities(
            driverID: "claude",
            label: L("driver.claude"),
            available: true,
            defaultModel: "claude-sonnet-5-6",
            models: [
                DriverModelCapability(id: "claude-opus-5-6", label: "Opus 5.6", contextWindow: 200000, supportsEffort: true, defaultEffort: "high"),
                DriverModelCapability(id: "claude-sonnet-5-6", label: "Sonnet 5.6", contextWindow: 200000, supportsEffort: true, defaultEffort: "medium"),
                DriverModelCapability(id: "claude-haiku-5-5", label: "Haiku 5.5", contextWindow: 200000, supportsEffort: false, defaultEffort: ""),
                DriverModelCapability(id: "claude-fable-5-2", label: "Fable 5.2", contextWindow: 200000, supportsEffort: true, defaultEffort: "high"),
            ],
            effortLevels: ["low", "medium", "high", "max"],
            defaultEffort: "medium",
            permissionModes: [
                PermissionModeCapability(id: "default", label: "Default"),
                PermissionModeCapability(id: "plan", label: "Plan"),
                PermissionModeCapability(id: "acceptEdits", label: "Accept Edits"),
                PermissionModeCapability(id: "bypassPermissions", label: "Bypass Permissions"),
            ],
            defaultPermissionMode: "default",
            slashCommands: [
                SlashCommandCapability(name: "/compact", description: "Compact conversation context", argsHint: "[focus_note]", source: "cli_builtin"),
                SlashCommandCapability(name: "/model", description: "Switch active model", argsHint: "<model_id>", source: "cli_builtin"),
                SlashCommandCapability(name: "/review", description: "Review current diff", argsHint: "", source: "workspace_skill"),
                SlashCommandCapability(name: "/deploy", description: "Deploy the app", argsHint: "[env]", source: "workspace_skill"),
                SlashCommandCapability(name: "/fmt", description: "Format code", argsHint: "", source: "user_skill"),
            ],
            contextWindow: 200000,
            compactionThreshold: 0.85,
            supportsNativeCompact: true
        )
        let codex = DriverCapabilities(
            driverID: "codex",
            label: L("driver.codex"),
            available: true,
            defaultModel: "gpt-5.4-codex",
            models: [
                DriverModelCapability(id: "gpt-5.4-codex", label: "GPT-5.4 Codex", contextWindow: 272000, supportsEffort: true, defaultEffort: "medium"),
                DriverModelCapability(id: "gpt-5.4", label: "GPT-5.4", contextWindow: 272000, supportsEffort: true, defaultEffort: "medium"),
                DriverModelCapability(id: "gpt-5.4-mini", label: "GPT-5.4 Mini", contextWindow: 272000, supportsEffort: false, defaultEffort: ""),
            ],
            effortLevels: ["low", "medium", "high"],
            defaultEffort: "medium",
            permissionModes: [
                PermissionModeCapability(id: "suggest", label: "Suggest"),
                PermissionModeCapability(id: "auto-edit", label: "Auto Edit"),
                PermissionModeCapability(id: "full-auto", label: "Full Auto"),
            ],
            defaultPermissionMode: "auto-edit",
            slashCommands: [
                SlashCommandCapability(name: "/compact", description: "Compact conversation context", argsHint: "[focus_note]", source: "cli_builtin"),
                SlashCommandCapability(name: "/approvals", description: "Inspect approval policy", argsHint: "", source: "cli_builtin"),
                SlashCommandCapability(name: "/review", description: "Review current diff", argsHint: "", source: "cli_builtin"),
            ],
            contextWindow: 272000,
            compactionThreshold: 0.85,
            supportsNativeCompact: false
        )
        let kimi = DriverCapabilities(
            driverID: "kimi",
            label: L("driver.kimi"),
            available: true,
            defaultModel: "kimi-k2.5",
            models: [
                DriverModelCapability(id: "kimi-k2.5", label: "Kimi K2.5", contextWindow: 256000, supportsEffort: false, defaultEffort: ""),
                DriverModelCapability(id: "kimi-k2-thinking", label: "Kimi K2 Thinking", contextWindow: 256000, supportsEffort: false, defaultEffort: ""),
                DriverModelCapability(id: "kimi-k2-turbo", label: "Kimi K2 Turbo", contextWindow: 256000, supportsEffort: false, defaultEffort: ""),
            ],
            effortLevels: [],
            defaultEffort: "",
            permissionModes: [
                PermissionModeCapability(id: "default", label: "Default"),
                PermissionModeCapability(id: "plan", label: "Plan"),
                PermissionModeCapability(id: "yolo", label: "YOLO"),
            ],
            defaultPermissionMode: "default",
            slashCommands: [
                SlashCommandCapability(name: "/compact", description: "Compact conversation context", argsHint: "[focus_note]", source: "cli_builtin"),
                SlashCommandCapability(name: "/help", description: "Show Kimi ACP help", argsHint: "", source: "acp_advertised"),
            ],
            contextWindow: 256000,
            compactionThreshold: 0.85,
            supportsNativeCompact: false
        )
        self.capabilitiesByDriver = ["claude": claude, "codex": codex, "kimi": kimi]
    }

    // MARK: - Wave 2: Capabilities, Config, Context & Slash Completion

    func capabilities(for driver: CLIDriver) -> DriverCapabilities? {
        capabilitiesByDriver[driver.rawValue]
    }

    var activeCapabilities: DriverCapabilities? {
        guard let thread = activeThread else { return nil }
        return capabilities(for: thread.driver)
    }

    func effectiveModel(for thread: AgentThread) -> String {
        if !thread.model.isEmpty { return thread.model }
        return capabilities(for: thread.driver)?.defaultModel ?? ""
    }

    func selectedModelCapability(for thread: AgentThread) -> DriverModelCapability? {
        let modelID = effectiveModel(for: thread)
        return capabilities(for: thread.driver)?.models.first(where: { $0.id == modelID })
    }

    func supportsEffort(for thread: AgentThread) -> Bool {
        guard let caps = capabilities(for: thread.driver), !caps.effortLevels.isEmpty else { return false }
        if let model = selectedModelCapability(for: thread) {
            return model.supportsEffort
        }
        return false
    }

    func effectiveEffort(for thread: AgentThread) -> String {
        if !thread.reasoningEffort.isEmpty { return thread.reasoningEffort }
        if let model = selectedModelCapability(for: thread), model.supportsEffort {
            return model.defaultEffort.isEmpty ? (capabilities(for: thread.driver)?.defaultEffort ?? "") : model.defaultEffort
        }
        return ""
    }

    func effectivePermissionMode(for thread: AgentThread) -> String {
        if !thread.permissionMode.isEmpty { return thread.permissionMode }
        return capabilities(for: thread.driver)?.defaultPermissionMode ?? ""
    }

    func permissionModeLabel(_ mode: PermissionModeCapability, locale: String) -> String {
        let key = "permission_mode.\(mode.id)"
        let localized = L(key)
        if localized != key { return localized }
        return mode.label.isEmpty ? mode.id : mode.label
    }

    func contextState(for threadID: String) -> ContextUsageState? {
        contextByThread[threadID]
    }

    func isCompacting(threadID: String) -> Bool {
        compactingThreadIDs.contains(threadID)
    }

    func slashSuggestions(for thread: AgentThread) -> [SlashCommandCapability] {
        let draft = draftPrompt
        guard draft.hasPrefix("/") else { return [] }
        let remainder = draft.dropFirst()
        if remainder.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" }) {
            return []
        }
        let query = remainder.lowercased()
        let commands = capabilities(for: thread.driver)?.slashCommands ?? []
        func score(_ name: String) -> Int? {
            let bare = name.hasPrefix("/") ? String(name.dropFirst()).lowercased() : name.lowercased()
            if query.isEmpty { return 0 }
            if bare.hasPrefix(query) { return 1 }
            if bare.contains(query) { return 2 }
            var qi = query.startIndex
            for ch in bare {
                if qi < query.endIndex, ch == query[qi] {
                    qi = query.index(after: qi)
                }
            }
            return qi == query.endIndex ? 3 : nil
        }
        let ranked = commands.compactMap { cmd -> (Int, Int, SlashCommandCapability)? in
            guard let sc = score(cmd.name) else { return nil }
            return (sc, commands.firstIndex(where: { $0.name == cmd.name }) ?? 0, cmd)
        }.sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.1 < rhs.1
        }.map(\.2)
        return Array(ranked.prefix(12))
    }

    func applySlashCommand(_ command: SlashCommandCapability) {
        draftPrompt = command.name + " "
    }

    private func activeThreadWorkspacePath() -> String {
        if let thread = activeThread {
            if let wt = thread.worktreePath, !wt.isEmpty { return wt }
            if !thread.workspacePath.isEmpty { return thread.workspacePath }
        }
        if let project = activeProject, !project.rootPath.isEmpty { return project.rootPath }
        return ""
    }

    func loadCapabilities(for driver: CLIDriver, workspacePath: String? = nil) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        let ws = workspacePath ?? activeThreadWorkspacePath()
        do {
            let caps = try await client.driverCapabilities(driverID: driver.rawValue, workspacePath: ws)
            capabilitiesByDriver[driver.rawValue] = caps
        } catch {
            if Diagnostics.isEnabled {
                Diagnostics.recordEvent(
                    layer: "macos.ui",
                    op: "driver.capabilities_error",
                    traceID: nil,
                    errCode: (error as? IPCError)?.errorCode,
                    extra: ["driver_id": driver.rawValue]
                )
            }
        }
    }

    func reloadCapabilitiesForActiveWorkspace() async {
        guard !isScreenshotMode else { return }
        let ws = activeThreadWorkspacePath()
        for driver in CLIDriver.allCases {
            await loadCapabilities(for: driver, workspacePath: ws)
        }
    }

    private func persistConfig(threadID: String, model: String, effort: String, mode: String) {
        guard !isScreenshotMode, let client = daemonClient else { return }
        configSavingThreadIDs.insert(threadID)
        let previous = pendingConfigTask
        let task = Task { @MainActor [weak self] in
            await previous?.value
            do {
                let updated = try await client.updateThreadConfig(
                    threadID: threadID,
                    model: model,
                    reasoningEffort: effort,
                    permissionMode: mode
                )
                guard let self else { return }
                if let idx = self.threads.firstIndex(where: { $0.id == threadID }) {
                    self.threads[idx].model = (updated.model?.isEmpty == false) ? updated.model! : ""
                    self.threads[idx].reasoningEffort = (updated.reasoningEffort?.isEmpty == false) ? updated.reasoningEffort! : ""
                    self.threads[idx].permissionMode = (updated.permissionMode?.isEmpty == false) ? updated.permissionMode! : ""
                }
            } catch {
                if let self {
                    self.reportError(error)
                    await self.reloadThreads()
                }
            }
            self?.configSavingThreadIDs.remove(threadID)
        }
        pendingConfigTask = task
    }

    func setActiveThreadModel(_ modelID: String) {
        guard let idx = threads.firstIndex(where: { $0.id == activeThreadID }) else { return }
        let thread = threads[idx]
        let caps = capabilities(for: thread.driver)
        let selected = caps?.models.first(where: { $0.id == modelID })
        let newModel = (modelID == caps?.defaultModel) ? (modelID) : modelID
        var newEffort = thread.reasoningEffort
        if let selected {
            if !selected.supportsEffort {
                newEffort = ""
            } else if newEffort.isEmpty {
                newEffort = ""
            } else if let levels = caps?.effortLevels, !levels.contains(newEffort) {
                newEffort = ""
            }
        }
        threads[idx].model = newModel
        threads[idx].reasoningEffort = newEffort
        persistConfig(threadID: thread.id, model: newModel, effort: newEffort, mode: thread.permissionMode)
    }

    func setActiveThreadEffort(_ effort: String) {
        guard let idx = threads.firstIndex(where: { $0.id == activeThreadID }) else { return }
        threads[idx].reasoningEffort = effort
        let t = threads[idx]
        persistConfig(threadID: t.id, model: t.model, effort: effort, mode: t.permissionMode)
    }

    func setActiveThreadPermissionMode(_ mode: String) {
        guard let idx = threads.firstIndex(where: { $0.id == activeThreadID }) else { return }
        threads[idx].permissionMode = mode
        let t = threads[idx]
        persistConfig(threadID: t.id, model: t.model, effort: t.reasoningEffort, mode: mode)
    }

    func compactActiveThread(focusNote: String = "") {
        guard let thread = activeThread else { return }
        let tid = thread.id
        let note = focusNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let caps = capabilities(for: thread.driver)
        let window = modelContextWindow(for: thread) ?? caps?.contextWindow ?? 200000
        let threshold = caps?.compactionThreshold ?? 0.85
        if isScreenshotMode {
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let after = max(1200, (contextByThread[tid]?.usedTokens ?? 0) / 12)
            let summary = "# Compacted Conversation Summary\n\n## Original Goal\n" + thread.title + "\n\n## Focus for Continuation\n" + (note.isEmpty ? "Continue current task" : note)
            let result = CompactThreadResult(
                threadID: tid,
                method: thread.driver == .claude ? "native" : "core_summary",
                summary: summary,
                focusNote: note,
                previousSession: nil,
                tokensBefore: contextByThread[tid]?.usedTokens ?? 0,
                tokensAfter: after,
                contextPercent: round((Double(after) / Double(max(window, 1))) * 1000) / 10,
                compactedAtMs: nowMs
            )
            applyCompactionResult(result, threadID: tid, window: window, threshold: threshold)
            return
        }
        guard let client = daemonClient else { reportError(IPCError.eof); return }
        compactingThreadIDs.insert(tid)
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pendingConfigTask?.value
            do {
                let result = try await client.compactThread(threadID: tid, focusNote: note)
                self.applyCompactionResult(result, threadID: tid, window: window, threshold: threshold)
            } catch {
                self.reportError(error)
            }
            self.compactingThreadIDs.remove(tid)
        }
    }

    private func modelContextWindow(for thread: AgentThread) -> Int? {
        if let model = selectedModelCapability(for: thread), model.contextWindow > 0 {
            return model.contextWindow
        }
        return capabilities(for: thread.driver)?.contextWindow
    }

    private func applyCompactionResult(_ result: CompactThreadResult, threadID: String, window: Int, threshold: Double) {
        let w = window > 0 ? window : (contextByThread[threadID]?.window ?? 200000)
        contextByThread[threadID] = ContextUsageState(
            usedTokens: result.tokensAfter,
            window: w,
            percent: result.contextPercent,
            threshold: threshold,
            compacted: true,
            needsCompaction: false
        )
        let key = "compacted_\(result.compactedAtMs)"
        if !compactedCardKeys.contains(key), result.compactedAtMs > 0 {
            compactedCardKeys.insert(key)
            let info = CompactionCardInfo(
                method: result.method,
                focusNote: result.focusNote ?? "",
                previousSession: result.previousSession ?? "",
                tokensBefore: result.tokensBefore,
                tokensAfter: result.tokensAfter,
                contextPercent: result.contextPercent,
                automatic: false,
                compactedAtMs: result.compactedAtMs,
                summary: result.summary
            )
            var list = messagesByThread[threadID] ?? []
            if !list.contains(where: { $0.id == key }) {
                list.append(
                    ConversationMessage(
                        id: key,
                        role: .compaction,
                        text: "",
                        toolSteps: [],
                        codeFilename: nil,
                        codeLanguage: nil,
                        codeBody: nil,
                        timestamp: currentTimeString(),
                        compaction: info
                    )
                )
                messagesByThread[threadID] = list
            }
        }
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
        threads.first(where: { $0.id == activeThreadID }) ?? primaryProjectThreads.first
    }

    /// Primary threads only; subagent children are rendered nested under their parent.
    var activeProjectThreads: [AgentThread] {
        primaryProjectThreads
    }

    var primaryProjectThreads: [AgentThread] {
        threads.filter { $0.projectID == activeProjectID && ($0.role != "subagent") && $0.parentThreadID.isEmpty }
    }

    func subagentThreads(for parentID: String) -> [AgentThread] {
        threads.filter { $0.parentThreadID == parentID }
    }

    func subagentInfos(for parentID: String) -> [SubagentInfo] {
        if let cached = subagentsByParent[parentID], !cached.isEmpty {
            return cached
        }
        return subagentThreads(for: parentID).map { t in
            let activeID = activeTurnIDs[t.id]
            let status: String
            switch t.status {
            case .running: status = "running"
            case .approvalPending: status = "approval_pending"
            case .completed: status = "completed"
            case .idle: status = activeID != nil ? "running" : "idle"
            }
            return SubagentInfo(
                threadID: t.id,
                parentThreadID: parentID,
                title: t.title,
                driverID: t.driver.rawValue,
                isolationMode: t.isolationMode,
                status: status,
                lastTurnState: status,
                activeTurnID: activeID,
                worktreePath: t.worktreePath,
                worktreeBranch: t.worktreeBranch,
                lastAssistantText: nil,
                createdAtMs: 0,
                updatedAtMs: 0
            )
        }
    }

    func toggleSubagentExpansion(_ parentID: String) {
        if collapsedSubagentParents.contains(parentID) {
            collapsedSubagentParents.remove(parentID)
        } else {
            collapsedSubagentParents.insert(parentID)
        }
    }

    func checkpoint(forTurn turnID: String, threadID: String) -> TurnCheckpointInfo? {
        checkpointsByThread[threadID]?.first(where: { $0.turnID == turnID })
    }

    var activeProject: WorkspaceProject? {
        projects.first(where: { $0.id == activeProjectID })
    }

    /// Workspace root used for skill lock status/lock/verify in Settings.
    var skillWorkspacePath: String {
        if let root = activeProject?.rootPath, !root.isEmpty {
            return root
        }
        if let ws = activeThread?.workspacePath, !ws.isEmpty {
            return ws
        }
        return ""
    }

    var pendingApprovals: [ApprovalRecord] {
        approvals.filter { record in
            guard record.decision == "pending" else { return false }
            guard record.expiresAt != nil else { return true }
            return remainingTTLSeconds(for: record) > 0
        }
    }

    /// Working directory used by the embedded native PTY terminal: active worktree first, then workspace.
    var activeTerminalDirectory: String {
        if let thread = activeThread {
            if let wt = thread.worktreePath, !wt.isEmpty {
                return wt
            }
            if !thread.workspacePath.isEmpty {
                return thread.workspacePath
            }
        }
        if let project = activeProject, !project.rootPath.isEmpty {
            return project.rootPath
        }
        return FileManager.default.homeDirectoryForCurrentUser.path
    }

    func isTurnRunning(threadID: String) -> Bool {
        activeTurnIDs[threadID] != nil
    }

    // MARK: - Lifecycle & UDS Daemon Sync

    func start() {
        isStopping = false
        ttlTimer?.invalidate()
        ttlTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.nowTick = Date()
                self.expireStaleApprovalsIfNeeded()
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
        isStopping = true
        ttlTimer?.invalidate()
        ttlTimer = nil
        memoryTimer?.invalidate()
        memoryTimer = nil
        eventTask?.cancel()
        eventTask = nil
        stopUpdatePolling()
        daemonClient?.close()
        daemonClient = nil
        connectionState = .offline
    }

    private func expireStaleApprovalsIfNeeded() {
        guard !isScreenshotMode else { return }
        for record in approvals where record.decision == "pending" && record.expiresAt != nil {
            if remainingTTLSeconds(for: record) == 0 && !expiryRefreshRequested.contains(record.id) {
                expiryRefreshRequested.insert(record.id)
                Task { await refreshApprovals() }
                break
            }
        }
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

            if isScreenshotMode {
                await refreshApprovals(preserveDemoIfEmpty: true)
                return
            }

            _ = await notifier.requestAuthorizationIfNeeded()
            if let savedLocale = try? await client.getSetting(key: "locale", as: String.self) {
                let mode = AppLocaleMode.fromDaemonValue(savedLocale)
                if self.localeMode == .system && mode != .system {
                    self.localeMode = mode
                    self.onLocaleChanged?(mode)
                }
            }

            // Buffer live pushes from the moment we subscribe until initial history replay has
            // been applied, so seq-ordered dedupe never drops pre-subscription history.
            historyReplayInProgress = true
            await subscribeToEvents(client)
            await reloadWorkspaces()
            await reloadThreads()
            await reloadCapabilitiesForActiveWorkspace()
            await reloadWorktrees(resetMessages: true)
            await refreshApprovals()
            if let tid = activeThread?.id {
                await loadThreadHistory(threadID: tid)
                await refreshDiff(threadID: tid)
                await loadCheckpoints(threadID: tid)
                await loadSubagents(parentThreadID: tid)
                if let parent = threads.first(where: { $0.id == tid })?.parentThreadID, !parent.isEmpty {
                    await loadSubagents(parentThreadID: parent)
                }
            }
            // Flush any live events received while initial history replay was in progress.
            let pending = bufferedLiveEvents
            bufferedLiveEvents.removeAll()
            historyReplayInProgress = false
            for ev in pending {
                applyEvent(ev, live: true)
            }
            if self.showSettingsSheet {
                await reloadSettingsState()
            }
        } catch {
            historyReplayInProgress = false
            bufferedLiveEvents.removeAll()
            self.connectionState = .offline
            reportError(error)
        }
    }

    private func subscribeToEvents(_ client: UDSIPCClient) async {
        do {
            let stream = try await client.subscribe()
            eventTask?.cancel()
            eventTask = Task { @MainActor [weak self] in
                for await ev in stream {
                    guard let self else { break }
                    if self.historyReplayInProgress {
                        self.bufferedLiveEvents.append(ev)
                    } else {
                        self.applyEvent(ev, live: true)
                    }
                }
                guard let self, !Task.isCancelled, !self.isStopping else { return }
                self.handleEventStreamTerminated()
            }
        } catch {
            reportError(error)
        }
    }

    private func handleEventStreamTerminated() {
        connectionState = .offline
        stopUpdatePolling()
        daemonClient?.close()
        daemonClient = nil
        // Disconnected: drop stale update state so Settings shows the offline
        // notice instead of data from the previous connection.
        updateStatus = nil
        updateCheckResult = nil
        updateInstallResult = nil
        updateNoticeKey = nil
        updateErrorCode = nil
        updateErrorFallback = nil
        guard !reconnectScheduled else { return }
        reconnectScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self else { return }
            self.reconnectScheduled = false
            if !self.isStopping && self.connectionState == .offline {
                await self.connectDaemon()
            }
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

    // MARK: - Workspaces & Threads (Real Daemon State)

    func reloadWorkspaces() async {
        guard let client = daemonClient, !isScreenshotMode else { return }
        do {
            let list = try await client.listWorkspaces()
            self.projects = list.map {
                WorkspaceProject(id: $0.id, name: $0.name, rootPath: $0.rootPath, isGitRepo: $0.isGitRepo)
            }
            if !projects.contains(where: { $0.id == activeProjectID }) {
                activeProjectID = projects.first?.id ?? ""
            }
        } catch {
            reportError(error)
        }
    }

    func reloadThreads() async {
        guard let client = daemonClient, !isScreenshotMode else { return }
        do {
            let list = try await client.listThreads()
            let mapped = list.map { AgentThread(info: $0) }
            self.threads = mapped
            if !threads.contains(where: { $0.id == activeThreadID }) {
                activeThreadID = activeProjectThreads.first?.id ?? threads.first?.id ?? ""
            }
            if let active = threads.first(where: { $0.id == activeThreadID }),
               !projects.contains(where: { $0.id == active.projectID })
            {
                activeProjectID = active.projectID
            }
            if activeProjectID.isEmpty {
                activeProjectID = projects.first?.id ?? ""
            }
        } catch {
            reportError(error)
        }
    }

    func chooseWorkspaceDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("sidebar.add_workspace")
        if panel.runModal() == .OK, let url = panel.url {
            addWorkspace(rootPath: url.path)
        }
    }

    func addWorkspace(rootPath: String, name: String = "") {
        guard let client = daemonClient, !isScreenshotMode else { return }
        let trimmedPath = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return }
        let resolvedName = name.isEmpty ? URL(fileURLWithPath: trimmedPath).lastPathComponent : name
        Task {
            do {
                let ws = try await client.addWorkspace(name: resolvedName, rootPath: trimmedPath)
                let proj = WorkspaceProject(
                    id: ws.id,
                    name: ws.name,
                    rootPath: ws.rootPath,
                    isGitRepo: ws.isGitRepo
                )
                if let idx = projects.firstIndex(where: { $0.id == proj.id }) {
                    projects[idx] = proj
                } else {
                    projects.append(proj)
                }
                activeProjectID = proj.id
                await reloadThreads()
                if let first = activeProjectThreads.first {
                    selectThread(first.id)
                }
            } catch {
                reportError(error)
            }
        }
    }

    func selectProject(_ projectID: String) {
        if projectID != activeProjectID {
            skillLockState = nil
        }
        activeProjectID = projectID
        if let first = activeProjectThreads.first {
            selectThread(first.id)
        } else {
            activeThreadID = ""
            refreshSkillSettingsIfNeeded()
        }
    }

    func selectThread(_ threadID: String) {
        activeThreadID = threadID
        if let thread = threads.first(where: { $0.id == threadID }) {
            if thread.projectID != activeProjectID {
                skillLockState = nil
            }
            activeProjectID = thread.projectID
        }
        if let pending = failedCommentDrafts.removeValue(forKey: threadID), draftComment.isEmpty {
            draftComment = pending
        }
        if let pendingPrompt = failedPromptDrafts.removeValue(forKey: threadID), draftPrompt.isEmpty {
            draftPrompt = pendingPrompt
        }
        refreshSkillSettingsIfNeeded()
        guard !isScreenshotMode else { return }
        Task {
            await reloadCapabilitiesForActiveWorkspace()
            if (messagesByThread[threadID]?.isEmpty ?? true) {
                await loadThreadHistory(threadID: threadID)
            }
            await refreshDiff(threadID: threadID)
            await loadCheckpoints(threadID: threadID)
            await loadSubagents(parentThreadID: threadID)
            if let parent = threads.first(where: { $0.id == threadID })?.parentThreadID, !parent.isEmpty {
                await loadSubagents(parentThreadID: parent)
            }
        }
    }

    private func refreshSkillSettingsIfNeeded() {
        guard showSettingsSheet, !isScreenshotMode else { return }
        Task { await refreshSkillLockStatus(silent: true) }
    }

    func loadThreadHistory(threadID: String) async {
        guard let client = daemonClient, !isScreenshotMode else { return }
        let alreadyBuffering = historyReplayInProgress
        if !alreadyBuffering {
            historyReplayInProgress = true
        }
        defer {
            if !alreadyBuffering {
                historyReplayInProgress = false
                let pending = bufferedLiveEvents
                bufferedLiveEvents.removeAll()
                for ev in pending {
                    applyEvent(ev, live: true)
                }
            }
        }
        do {
            var afterSeq: UInt64 = 0
            var pageCount = 0
            while pageCount < 200 {
                let page = try await client.replayEventsPage(threadID: threadID, afterSeq: afterSeq, limit: 2000)
                for ev in page.events {
                    applyEvent(ev, live: false)
                }
                pageCount += 1
                let maxSeq = page.events.compactMap { $0.seq }.max() ?? afterSeq
                if !page.hasMore || page.events.isEmpty || maxSeq <= afterSeq {
                    break
                }
                afterSeq = maxSeq
            }
        } catch {
            // History replay is best-effort; live session continues to work without it.
            if Diagnostics.isEnabled {
                Diagnostics.recordEvent(
                    layer: "macos.ui",
                    op: "thread.history_error",
                    traceID: nil,
                    errCode: (error as? IPCError)?.errorCode,
                    extra: ["message": error.localizedDescription]
                )
            }
        }
    }

    // MARK: - Git Diff (Real Daemon Data)

    func refreshDiff(threadID: String) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        do {
            let result = try await client.gitDiff(threadID: threadID)
            applyGitDiff(result, threadID: threadID)
            if diffsByThread[threadID] != nil {
                await loadDiffComments(threadID: threadID)
            }
        } catch {
            reportError(error)
        }
    }

    // MARK: - Worktree Management (Real Daemon RPCs)

    func reloadWorktrees(resetMessages: Bool = false) async {
        guard !isScreenshotMode else { return }
        if resetMessages {
            worktreeErrorBanner = nil
            worktreeNotice = nil
            worktreesUnavailableMessage = nil
        }
        let requestedProjectID = activeProjectID
        let project = projects.first(where: { $0.id == requestedProjectID })
        let repoPath = project?.rootPath ?? ""
        guard let client = daemonClient else { return }
        if requestedProjectID.isEmpty || repoPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard activeProjectID == requestedProjectID else { return }
            worktrees = []
            worktreesRepoPath = ""
            worktreesCurrentBranch = ""
            worktreeErrorBanner = nil
            worktreesUnavailableMessage = nil
            return
        }
        if let project, !project.isGitRepo {
            guard activeProjectID == requestedProjectID else { return }
            worktrees = []
            worktreesRepoPath = repoPath
            worktreesCurrentBranch = ""
            worktreeErrorBanner = nil
            worktreesUnavailableMessage = L("worktrees.not_git_repo")
            return
        }
        if worktreesRepoPath != repoPath {
            worktrees = []
            worktreesCurrentBranch = ""
        }
        do {
            let result = try await client.listWorktrees(workspaceID: requestedProjectID, repoPath: repoPath)
            guard activeProjectID == requestedProjectID, daemonClient === client, !Task.isCancelled else { return }
            worktrees = result.worktrees
            worktreesRepoPath = result.repoPath
            worktreesCurrentBranch = result.currentBranch ?? ""
            worktreesUnavailableMessage = nil
            worktreeErrorBanner = nil
        } catch {
            guard activeProjectID == requestedProjectID, !Task.isCancelled else { return }
            worktrees = []
            worktreesRepoPath = repoPath
            worktreesCurrentBranch = ""
            worktreeNotice = nil
            if (error as? IPCError)?.errorCode == "ERR_WORKTREE_GIT" {
                worktreeErrorBanner = nil
                worktreesUnavailableMessage = L("worktrees.not_git_repo")
            } else {
                worktreesUnavailableMessage = nil
                worktreeErrorBanner = formattedError(error)
            }
        }
    }

    func mergeWorktree(threadID: String) async {
        guard !isScreenshotMode else {
            if let idx = worktrees.firstIndex(where: { $0.threadID == threadID }) {
                worktreeNotice = Lf("worktrees.merged_notice", worktrees[idx].branch, worktreesCurrentBranch)
            }
            return
        }
        guard let client = daemonClient, worktreeActionInFlight == nil else { return }
        let requestedProjectID = activeProjectID
        let key = "merge:\(threadID)"
        worktreeActionInFlight = key
        defer { if worktreeActionInFlight == key { worktreeActionInFlight = nil } }
        do {
            let result = try await client.mergeWorktree(threadID: threadID)
            guard activeProjectID == requestedProjectID, daemonClient === client else { return }
            worktreeErrorBanner = nil
            worktreesUnavailableMessage = nil
            worktreeNotice = Lf("worktrees.merged_notice", result.branch, result.targetBranch)
            await reloadWorktrees()
            await reloadThreads()
            if activeThread?.id == threadID {
                await refreshDiff(threadID: threadID)
            }
        } catch {
            guard activeProjectID == requestedProjectID else { return }
            worktreeNotice = nil
            let errText = formattedError(error)
            if (error as? IPCError)?.errorCode == "ERR_WORKTREE_CONFLICT" {
                // Refresh the list first so the banner survives the reload.
                await reloadWorktrees()
                worktreeErrorBanner = errText
            } else {
                worktreeErrorBanner = errText
            }
        }
    }

    /// Removes a thread worktree. Returns true when the daemon rejected the removal because the
    /// worktree is dirty, so the caller can present an explicit force-removal confirmation.
    @discardableResult
    func removeWorktree(threadID: String, force: Bool = false) async -> Bool {
        guard !isScreenshotMode else {
            worktrees.removeAll { $0.threadID == threadID }
            worktreeNotice = L("worktrees.removed_notice")
            return false
        }
        guard let client = daemonClient, worktreeActionInFlight == nil else { return false }
        let requestedProjectID = activeProjectID
        let key = "remove:\(threadID)"
        worktreeActionInFlight = key
        defer { if worktreeActionInFlight == key { worktreeActionInFlight = nil } }
        do {
            _ = try await client.removeWorktree(threadID: threadID, force: force)
            guard activeProjectID == requestedProjectID, daemonClient === client else { return false }
            worktreeErrorBanner = nil
            worktreesUnavailableMessage = nil
            worktreeNotice = L("worktrees.removed_notice")
            if activeThread?.id == threadID {
                diffsByThread.removeValue(forKey: threadID)
                threadDiffComments.removeValue(forKey: threadID)
            }
            await reloadWorktrees()
            await reloadThreads()
            return false
        } catch {
            guard activeProjectID == requestedProjectID else { return false }
            worktreeNotice = nil
            let code = (error as? IPCError)?.errorCode
            if code == "ERR_CONFLICT" || code == "ERR_WORKTREE_CONFLICT" {
                await reloadWorktrees()
                worktreeErrorBanner = L("worktrees.remove_dirty_error")
                return !force
            }
            worktreeErrorBanner = formattedError(error)
            return false
        }
    }

    // MARK: - Diff Review Comments (Persisted in control.db)

    func loadDiffComments(threadID: String) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        do {
            let records = try await client.listDiffComments(threadID: threadID)
            threadDiffComments[threadID] = records
            guard var diff = diffsByThread[threadID] else { return }
            diff.comments = records
                .filter { $0.filePath == diff.filePath }
                .map {
                    InlineReviewComment(
                        id: $0.id,
                        author: $0.author,
                        lineNumber: $0.lineNumber,
                        body: $0.body
                    )
                }
            diffsByThread[threadID] = diff
        } catch {
            reportError(error)
        }
    }

    func hasCommentsForActiveThread(fallback: Bool) -> Bool {
        if isScreenshotMode { return fallback }
        guard let tid = activeThread?.id else { return fallback }
        if let records = threadDiffComments[tid] { return !records.isEmpty }
        return fallback
    }

    func otherFileComments(for threadID: String, excluding filePath: String) -> [DiffCommentRecord] {
        guard !isScreenshotMode else { return [] }
        return (threadDiffComments[threadID] ?? []).filter { $0.filePath != filePath }
    }

    func deleteInlineComment(commentID: String) {
        guard let tid = activeThread?.id else { return }
        let removeLocally = {
            if var diff = self.diffsByThread[tid] {
                diff.comments.removeAll { $0.id == commentID }
                self.diffsByThread[tid] = diff
            }
            self.threadDiffComments[tid]?.removeAll { $0.id == commentID }
        }
        if isScreenshotMode {
            removeLocally()
            return
        }
        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        Task {
            do {
                _ = try await client.deleteDiffComment(commentID: commentID)
                removeLocally()
            } catch {
                self.reportError(error)
            }
        }
    }

    private func applyAssembledPrompt(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existing = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if existing.isEmpty {
            draftPrompt = trimmed
        } else if !draftPrompt.contains(trimmed) {
            draftPrompt = existing + "\n\n" + trimmed
        }
    }

    func assembleFixPrompt() {
        guard let tid = activeThread?.id else { return }
        let locale = effectiveLocale
        if isScreenshotMode {
            guard let diff = diffsByThread[tid], !diff.comments.isEmpty else {
                errorBanner = L("inspector.assemble_empty")
                return
            }
            let header = L("inspector.assemble_fix_prompt")
            let lines = diff.comments.map { "`\(diff.filePath):\($0.lineNumber)` — \($0.body)" }
            applyAssembledPrompt(([header] + lines.map { "- \($0)" }).joined(separator: "\n"))
            errorBanner = nil
            return
        }
        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        guard !isAssemblingFixPrompt else { return }
        isAssemblingFixPrompt = true
        assemblingFixPromptThreadID = tid
        Task {
            defer {
                if self.assemblingFixPromptThreadID == tid {
                    self.isAssemblingFixPrompt = false
                    self.assemblingFixPromptThreadID = nil
                }
            }
            do {
                let result = try await client.assembleFixPrompt(threadID: tid, locale: locale)
                guard self.activeThread?.id == tid else { return }
                if result.commentCount == 0 {
                    self.errorBanner = self.L("inspector.assemble_empty")
                    return
                }
                self.applyAssembledPrompt(result.prompt)
                self.errorBanner = nil
                await self.loadDiffComments(threadID: tid)
            } catch {
                guard self.activeThread?.id == tid else { return }
                self.reportError(error)
            }
        }
    }

    private func applyGitDiff(_ result: GitDiffResult, threadID: String) {
        let existingSnapshot = diffsByThread[threadID]
        let cachedRecords = threadDiffComments[threadID]
        let traceID = Diagnostics.isEnabled ? Diagnostics.newTraceID() : nil
        let span = Diagnostics.beginSpan(layer: "macos.ui", op: "ui.diff_apply", traceID: traceID)
        guard let file = result.files.first else {
            diffsByThread.removeValue(forKey: threadID)
            span.end(bytesIn: 0, extra: ["files": 0])
            return
        }
        var lines: [DiffLineItem] = []
        for hunk in file.hunks {
            for line in hunk.lines {
                let kind: DiffLineItem.Kind
                switch line.kind {
                case "add": kind = .addition
                case "del": kind = .deletion
                default: kind = .context
                }
                let number = kind == .deletion ? (line.oldLine ?? 0) : (line.newLine ?? line.oldLine ?? 0)
                lines.append(DiffLineItem(lineNumber: number, kind: kind, content: line.content))
            }
        }
        let comments: [InlineReviewComment]
        if let cachedRecords {
            comments = cachedRecords.filter { $0.filePath == file.path }.map {
                InlineReviewComment(id: $0.id, author: $0.author, lineNumber: $0.lineNumber, body: $0.body)
            }
        } else if existingSnapshot?.filePath == file.path {
            comments = existingSnapshot?.comments ?? []
        } else {
            comments = []
        }
        // The inspector currently renders one file at a time; display that file's own totals so
        // they stay consistent with the rendered hunks (multi-file selector lands with Worktrees).
        let snapshot = ThreadDiffSnapshot(
            filePath: file.path,
            added: file.added,
            removed: file.removed,
            lines: lines,
            comments: comments,
            hunkHeader: file.hunks.first?.header ?? ""
        )
        diffsByThread[threadID] = snapshot
        if span.active {
            span.end(bytesIn: result.patch.utf8.count, extra: ["files": result.files.count, "lines": lines.count])
        }
    }

    // MARK: - Server Push Event Handling

    private struct TurnStartedPayload: Decodable, Sendable {
        let turnID: String?
        let threadID: String?
        let driverID: String?
        let state: String?
        let model: String?
        let reasoningEffort: String?
        let permissionMode: String?

        enum CodingKeys: String, CodingKey {
            case turnID = "turn_id"
            case threadID = "thread_id"
            case driverID = "driver_id"
            case state
            case model
            case reasoningEffort = "reasoning_effort"
            case permissionMode = "permission_mode"
        }
    }

    private struct TurnDeltaPayload: Decodable, Sendable {
        let threadID: String?
        let turnID: String?
        let text: String?
        let thought: Bool?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case turnID = "turn_id"
            case text
            case thought
        }
    }

    private struct ToolUpdatePayload: Decodable, Sendable {
        let threadID: String?
        let turnID: String?
        let toolCallID: String?
        let title: String?
        let kind: String?
        let status: String?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case turnID = "turn_id"
            case toolCallID = "tool_call_id"
            case title
            case kind
            case status
        }
    }

    private struct TurnCompletedPayload: Decodable, Sendable {
        let turnID: String?
        let threadID: String?
        let state: String?
        let stopReason: String?
        let errorCode: String?
        let error: String?
        let model: String?
        let reasoningEffort: String?
        let permissionMode: String?
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheReadInputTokens: Int?
        let cacheCreationInputTokens: Int?
        let contextUsedTokens: Int?
        let contextWindow: Int?
        let contextPercent: Double?
        let cacheHitPercent: Double?
        let ttftMs: Int64?
        let genTPS: Double?
        let e2eTPS: Double?
        let totalDurationMs: Int64?
        let approx: Bool?
        let suggestedHandoffDrivers: [String]?

        enum CodingKeys: String, CodingKey {
            case turnID = "turn_id"
            case threadID = "thread_id"
            case state
            case stopReason = "stop_reason"
            case errorCode = "error_code"
            case error
            case model
            case reasoningEffort = "reasoning_effort"
            case permissionMode = "permission_mode"
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
            case contextUsedTokens = "context_used_tokens"
            case contextWindow = "context_window"
            case contextPercent = "context_percent"
            case cacheHitPercent = "cache_hit_percent"
            case ttftMs = "ttft_ms"
            case genTPS = "gen_tps"
            case e2eTPS = "e2e_tps"
            case totalDurationMs = "total_duration_ms"
            case approx
            case suggestedHandoffDrivers = "suggested_handoff_drivers"
        }
    }

    private struct DriverHandoffPayload: Decodable, Sendable {
        let threadID: String?
        let segmentID: String?
        let fromDriverID: String?
        let toDriverID: String?
        let capsule: HandoffCapsuleInfo?
        let capsuleBytes: Int?
        let breakpoint: String?
        let createdAtMs: Int64?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case segmentID = "segment_id"
            case fromDriverID = "from_driver_id"
            case toDriverID = "to_driver_id"
            case capsule
            case capsuleBytes = "capsule_bytes"
            case breakpoint
            case createdAtMs = "created_at_ms"
        }
    }

    private struct SubagentSpawnedPayload: Decodable, Sendable {
        let parentThreadID: String?
        let threadID: String?
        let subagent: SubagentInfo?
        let turnID: String?

        enum CodingKeys: String, CodingKey {
            case parentThreadID = "parent_thread_id"
            case threadID = "thread_id"
            case subagent
            case turnID = "turn_id"
        }
    }

    private struct ContextUsagePayload: Decodable, Sendable {
        let threadID: String?
        let turnID: String?
        let driverID: String?
        let model: String?
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheReadInputTokens: Int?
        let cacheCreationInputTokens: Int?
        let contextUsedTokens: Int?
        let contextWindow: Int?
        let contextPercent: Double?
        let cacheHitPercent: Double?
        let ttftMs: Int64?
        let genTPS: Double?
        let e2eTPS: Double?
        let totalDurationMs: Int64?
        let approx: Bool?
        let compactionThreshold: Double?
        let needsCompaction: Bool?
        let compacted: Bool?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case turnID = "turn_id"
            case driverID = "driver_id"
            case model
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
            case contextUsedTokens = "context_used_tokens"
            case contextWindow = "context_window"
            case contextPercent = "context_percent"
            case cacheHitPercent = "cache_hit_percent"
            case ttftMs = "ttft_ms"
            case genTPS = "gen_tps"
            case e2eTPS = "e2e_tps"
            case totalDurationMs = "total_duration_ms"
            case approx
            case compactionThreshold = "compaction_threshold"
            case needsCompaction = "needs_compaction"
            case compacted
        }

        var messageMetrics: MessageMetrics {
            MessageMetrics(
                inputTokens: inputTokens ?? 0,
                outputTokens: outputTokens ?? 0,
                cacheReadTokens: cacheReadInputTokens ?? 0,
                cacheCreationTokens: cacheCreationInputTokens ?? 0,
                contextUsedTokens: contextUsedTokens ?? 0,
                contextWindow: contextWindow ?? 0,
                contextPercent: contextPercent ?? 0,
                cacheHitPercent: cacheHitPercent ?? 0,
                ttftMs: ttftMs ?? 0,
                genTPS: genTPS ?? 0,
                e2eTPS: e2eTPS ?? 0,
                totalDurationMs: totalDurationMs ?? 0,
                approx: approx ?? false
            )
        }
    }

    private struct ContextCompactedPayload: Decodable, Sendable {
        let threadID: String?
        let compactedAtMs: Int64?
        let method: String?
        let focusNote: String?
        let summary: String?
        let previousSessionID: String?
        let tokensBefore: Int?
        let tokensAfter: Int?
        let contextPercent: Double?
        let contextWindow: Int?
        let automatic: Bool?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case compactedAtMs = "compacted_at_ms"
            case method
            case focusNote = "focus_note"
            case summary
            case previousSessionID = "previous_session_id"
            case tokensBefore = "tokens_before"
            case tokensAfter = "tokens_after"
            case contextPercent = "context_percent"
            case contextWindow = "context_window"
            case automatic
        }
    }

    private struct UserMessagePayload: Decodable, Sendable {
        let threadID: String?
        let turnID: String?
        let text: String?
        let role: String?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case turnID = "turn_id"
            case text
            case role
        }
    }

    private struct ApprovalResolvedPayload: Decodable, Sendable {
        let approvalID: String?
        let id: String?
        let state: String?
        let decision: String?
        let actor: String?
        let reason: String?

        enum CodingKeys: String, CodingKey {
            case approvalID = "approval_id"
            case id
            case state
            case decision
            case actor
            case reason
        }
    }

    func applyEvent(_ ev: DaemonEvent, live: Bool) {
        guard !isScreenshotMode else { return }
        if let seq = ev.seq, seq > 0, let tid = ev.threadID, !tid.isEmpty {
            if let last = lastAppliedSeq[tid], seq <= last {
                return
            }
            lastAppliedSeq[tid] = seq
        }
        switch ev.event {
        case "user_message":
            guard let d = ev.decodeData(UserMessagePayload.self), let text = d.text, !text.isEmpty else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            let msgID = "user_\(d.turnID ?? UUID().uuidString)"
            var list = messagesByThread[tid] ?? []
            if let localID = pendingLocalUserMessageIDs[tid] {
                list.removeAll { $0.id == localID }
                pendingLocalUserMessageIDs.removeValue(forKey: tid)
            }
            if !list.contains(where: { $0.id == msgID }) {
                list.append(
                    ConversationMessage(
                        id: msgID,
                        role: .user,
                        text: text,
                        toolSteps: [],
                        codeFilename: nil,
                        codeLanguage: nil,
                        codeBody: nil,
                        timestamp: currentTimeString()
                    )
                )
            }
            messagesByThread[tid] = list

        case "turn.started":
            guard let d = ev.decodeData(TurnStartedPayload.self) else { return }
            guard live else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            if let turnID = d.turnID { activeTurnIDs[tid] = turnID }
            if let idx = threads.firstIndex(where: { $0.id == tid }) {
                threads[idx].status = .running
                if let model = d.model, !model.isEmpty { threads[idx].model = model }
                if let effort = d.reasoningEffort, !effort.isEmpty { threads[idx].reasoningEffort = effort }
                if let mode = d.permissionMode, !mode.isEmpty { threads[idx].permissionMode = mode }
            }

        case "context.usage":
            guard let d = ev.decodeData(ContextUsagePayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            applyContextUsage(d, threadID: tid)
            if let turnID = d.turnID, !turnID.isEmpty {
                attachMetrics(d.messageMetrics, threadID: tid, turnID: turnID, live: live, preferExistingFinal: true)
            }

        case "context.compacted":
            guard let d = ev.decodeData(ContextCompactedPayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            applyContextCompacted(d, threadID: tid)

        case "turn.delta":
            guard let d = ev.decodeData(TurnDeltaPayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            let turnID = d.turnID ?? activeTurnIDs[tid] ?? "turn"
            appendDelta(threadID: tid, turnID: turnID, text: d.text ?? "", thought: d.thought ?? false, traceID: ev.traceID, live: live)

        case "tool.update":
            guard let d = ev.decodeData(ToolUpdatePayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            let turnID = d.turnID ?? activeTurnIDs[tid] ?? "turn"
            applyToolUpdate(
                threadID: tid,
                turnID: turnID,
                toolCallID: d.toolCallID ?? UUID().uuidString,
                title: d.title ?? "",
                kind: d.kind ?? "",
                status: d.status ?? ""
            )
            if live {
                Task { await refreshDiff(threadID: tid) }
            }

        case "approval.created":
            // approval.list is authoritative on connect/reconnect; never resurrect historical
            // approval gates from NDJSON replay.
            guard live else { return }
            guard let rec = ev.decodeData(ApprovalRecord.self) else { return }
            if let idx = approvals.firstIndex(where: { $0.id == rec.id }) {
                approvals[idx] = rec
            } else {
                approvals.insert(rec, at: 0)
            }
            if let tIdx = threads.firstIndex(where: { $0.id == rec.threadID }) {
                threads[tIdx].status = .approvalPending
            }
            let locale = effectiveLocale
            Task { try? await notifier.notifyApprovalArrival(rec, localeIdentifier: locale) }

        case "approval.resolved":
            guard live else { return }
            if let rec = ev.decodeData(ApprovalRecord.self) {
                applyResolvedApproval(rec)
            } else if let p = ev.decodeData(ApprovalResolvedPayload.self) {
                let id = p.approvalID ?? p.id ?? ""
                guard !id.isEmpty else { return }
                applyResolvedApprovalFields(
                    id: id,
                    state: p.state,
                    decision: p.decision,
                    actor: p.actor,
                    reason: p.reason
                )
            }

        case "turn.completed", "turn.failed":
            guard let d = ev.decodeData(TurnCompletedPayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            if live, let activeTurn = activeTurnIDs[tid], let completedTurn = d.turnID, !completedTurn.isEmpty, activeTurn != completedTurn {
                return
            }
            let hasMetrics = (d.inputTokens ?? 0) > 0 || (d.outputTokens ?? 0) > 0 || (d.genTPS ?? 0) > 0 || (d.contextUsedTokens ?? 0) > 0
            if hasMetrics, let turnID = d.turnID, !turnID.isEmpty {
                let metrics = MessageMetrics(
                    inputTokens: d.inputTokens ?? 0,
                    outputTokens: d.outputTokens ?? 0,
                    cacheReadTokens: d.cacheReadInputTokens ?? 0,
                    cacheCreationTokens: d.cacheCreationInputTokens ?? 0,
                    contextUsedTokens: d.contextUsedTokens ?? 0,
                    contextWindow: d.contextWindow ?? 0,
                    contextPercent: d.contextPercent ?? 0,
                    cacheHitPercent: d.cacheHitPercent ?? 0,
                    ttftMs: d.ttftMs ?? 0,
                    genTPS: d.genTPS ?? 0,
                    e2eTPS: d.e2eTPS ?? 0,
                    totalDurationMs: d.totalDurationMs ?? 0,
                    approx: d.approx ?? false
                )
                attachMetrics(metrics, threadID: tid, turnID: turnID, live: live, preferExistingFinal: false)
                if (d.contextWindow ?? 0) > 0 {
                    let threshold = contextByThread[tid]?.threshold ?? (capabilities(for: threads.first(where: { $0.id == tid })?.driver ?? .claude)?.compactionThreshold ?? 0.85)
                    let pct = d.contextPercent ?? 0
                    contextByThread[tid] = ContextUsageState(
                        usedTokens: d.contextUsedTokens ?? 0,
                        window: d.contextWindow ?? 200000,
                        percent: pct,
                        threshold: threshold,
                        compacted: false,
                        needsCompaction: pct >= threshold * 100
                    )
                }
            }
            guard live else { return }
            if let completedTurn = d.turnID, !completedTurn.isEmpty {
                completedTurnIDs.insert(completedTurn)
            }
            activeTurnIDs.removeValue(forKey: tid)
            if let idx = threads.firstIndex(where: { $0.id == tid }) {
                threads[idx].status = d.state == "completed" ? .completed : .idle
            }
            let isLimitFailure = d.state == "failed_limit_exceeded" || d.errorCode == "ERR_DRIVER_QUOTA_EXHAUSTED" || d.errorCode == "ERR_DRIVER_RATE_LIMITED"
            if isLimitFailure {
                let code = d.errorCode ?? "ERR_DRIVER_QUOTA_EXHAUSTED"
                if live {
                    quotaHandoff = QuotaHandoffState(
                        threadID: tid,
                        errorCode: code,
                        message: d.error ?? d.state ?? "",
                        suggestedDrivers: d.suggestedHandoffDrivers ?? []
                    )
                    errorBanner = nil
                }
            } else if let state = d.state, state != "completed", state != "cancelled_by_user" {
                let code = d.errorCode ?? "ERR_TURN"
                let msg = d.error ?? state
                errorBanner = "\(code): \(msg)"
            }
            if live, let current = quotaHandoff, current.threadID == tid, d.state == "completed" {
                quotaHandoff = nil
            }
            Task { await refreshDiff(threadID: tid) }
            Task { await refreshApprovals() }
            let childParentID = threads.first(where: { $0.id == tid })?.parentThreadID ?? ""
            Task {
                if !childParentID.isEmpty {
                    await self.loadSubagents(parentThreadID: childParentID)
                } else {
                    await self.loadSubagents(parentThreadID: tid)
                }
                await self.loadCheckpoints(threadID: tid)
            }

        case "driver.handoff":
            guard let d = ev.decodeData(DriverHandoffPayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            applyHandoffPayload(d, threadID: tid, live: live)

        case "subagent.spawned":
            guard let d = ev.decodeData(SubagentSpawnedPayload.self) else { return }
            let pid = d.parentThreadID ?? ev.threadID ?? ""
            guard !pid.isEmpty else { return }
            if let info = d.subagent {
                upsertSubagent(info, parentID: pid)
            }
            if live {
                Task { await reloadThreads() }
            }

        case "checkpoint.updated":
            guard live, let tid = ev.threadID, !tid.isEmpty else { return }
            Task { await loadCheckpoints(threadID: tid) }

        case "thread.updated":
            if let info = ev.decodeData(ThreadInfo.self), let idx = threads.firstIndex(where: { $0.id == info.id }) {
                if let model = info.model { threads[idx].model = model }
                if let effort = info.reasoningEffort { threads[idx].reasoningEffort = effort }
                if let mode = info.permissionMode { threads[idx].permissionMode = mode }
                if let driver = CLIDriver(rawValue: info.driverID) { threads[idx].driver = driver }
                threads[idx].parentThreadID = info.parentThreadID ?? threads[idx].parentThreadID
                if let role = info.role, !role.isEmpty { threads[idx].role = role }
                if let isolation = info.isolationMode { threads[idx].isolationMode = isolation }
            }
            if live {
                Task { await reloadThreads() }
            }

        default:
            break
        }
    }

    private func applyHandoffPayload(_ d: DriverHandoffPayload, threadID tid: String, live: Bool) {
        let segmentID = d.segmentID ?? UUID().uuidString
        let fromDriver = d.fromDriverID ?? d.capsule?.fromDriverID ?? ""
        let toDriver = d.toDriverID ?? d.capsule?.toDriverID ?? ""
        let capsule = d.capsule
        let info = HandoffCardInfo(
            segmentID: segmentID,
            fromDriver: fromDriver,
            toDriver: toDriver,
            originalGoal: capsule?.originalGoal ?? "",
            decisions: capsule?.recentDecisions ?? [],
            gitStatus: capsule?.worktree.gitStatus ?? [],
            gitDiffStat: capsule?.worktree.gitDiffStat ?? "",
            comments: capsule?.unresolvedComments ?? [],
            breakpoint: d.breakpoint ?? capsule?.breakpointRequest ?? "",
            capsuleBytes: d.capsuleBytes ?? 0,
            createdAtMs: d.createdAtMs ?? capsule?.generatedAtMs ?? 0
        )
        let msgID = "handoff_\(segmentID)"
        var list = messagesByThread[tid] ?? []
        if !list.contains(where: { $0.id == msgID }) {
            list.append(
                ConversationMessage(
                    id: msgID,
                    role: .handoff,
                    text: "",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString(),
                    handoff: info
                )
            )
            messagesByThread[tid] = list
        }
        if let idx = threads.firstIndex(where: { $0.id == tid }) {
            if let driver = CLIDriver(rawValue: toDriver) { threads[idx].driver = driver }
            threads[idx].model = ""
            threads[idx].reasoningEffort = ""
            threads[idx].permissionMode = ""
            if live { threads[idx].status = .idle }
        }
        if let idx = threads.firstIndex(where: { $0.id == tid }), live {
            _ = idx
            Task { await reloadCapabilitiesForActiveWorkspace() }
        }
    }

    private func upsertSubagent(_ info: SubagentInfo, parentID: String) {
        var list = subagentsByParent[parentID] ?? []
        if let idx = list.firstIndex(where: { $0.threadID == info.threadID }) {
            list[idx] = info
        } else {
            list.append(info)
        }
        subagentsByParent[parentID] = list
    }

    private func applyContextUsage(_ d: ContextUsagePayload, threadID tid: String) {
        let approx = d.approx ?? false
        if approx { return }
        let window = d.contextWindow ?? 0
        guard window > 0 || (d.compacted ?? false) else { return }
        let existing = contextByThread[tid]
        let threshold = d.compactionThreshold ?? existing?.threshold ?? 0.85
        let used = d.contextUsedTokens ?? 0
        let pct = d.contextPercent ?? (window > 0 ? (Double(used) / Double(window)) * 100.0 : 0)
        contextByThread[tid] = ContextUsageState(
            usedTokens: used,
            window: window > 0 ? window : (existing?.window ?? 200000),
            percent: pct,
            threshold: threshold,
            compacted: d.compacted ?? false,
            needsCompaction: d.needsCompaction ?? (pct >= threshold * 100.0)
        )
    }

    private func applyContextCompacted(_ d: ContextCompactedPayload, threadID tid: String) {
        let compactedAt = d.compactedAtMs ?? 0
        let key = "compacted_\(compactedAt)"
        let method = d.method ?? "core_summary"
        let before = d.tokensBefore ?? 0
        let after = d.tokensAfter ?? 0
        let pct = d.contextPercent ?? 0
        let window = d.contextWindow ?? (contextByThread[tid]?.window ?? 200000)
        let existing = contextByThread[tid]
        contextByThread[tid] = ContextUsageState(
            usedTokens: after,
            window: window,
            percent: pct,
            threshold: existing?.threshold ?? 0.85,
            compacted: true,
            needsCompaction: false
        )
        if compactedAt > 0, !compactedCardKeys.contains(key) {
            compactedCardKeys.insert(key)
            let info = CompactionCardInfo(
                method: method,
                focusNote: d.focusNote ?? "",
                previousSession: d.previousSessionID ?? "",
                tokensBefore: before,
                tokensAfter: after,
                contextPercent: pct,
                automatic: d.automatic ?? false,
                compactedAtMs: compactedAt,
                summary: d.summary ?? ""
            )
            var list = messagesByThread[tid] ?? []
            if !list.contains(where: { $0.id == key }) {
                list.append(
                    ConversationMessage(
                        id: key,
                        role: .compaction,
                        text: "",
                        toolSteps: [],
                        codeFilename: nil,
                        codeLanguage: nil,
                        codeBody: nil,
                        timestamp: currentTimeString(),
                        compaction: info
                    )
                )
                messagesByThread[tid] = list
            }
        }
    }

    private func attachMetrics(_ metrics: MessageMetrics, threadID: String, turnID: String, live: Bool, preferExistingFinal: Bool) {
        let msgID = "stream_\(turnID)"
        var list = messagesByThread[threadID] ?? []
        if let idx = list.firstIndex(where: { $0.id == msgID }) {
            if preferExistingFinal, let existing = list[idx].metrics, !existing.approx, metrics.approx {
                return
            }
            var merged = metrics
            if metrics.approx, let existing = list[idx].metrics {
                merged.inputTokens = existing.inputTokens
                merged.cacheReadTokens = existing.cacheReadTokens
                merged.cacheCreationTokens = existing.cacheCreationTokens
                merged.contextUsedTokens = existing.contextUsedTokens
                merged.contextWindow = existing.contextWindow
                merged.contextPercent = existing.contextPercent
                merged.cacheHitPercent = existing.cacheHitPercent
                merged.totalDurationMs = existing.totalDurationMs
            }
            list[idx].metrics = merged
            messagesByThread[threadID] = list
        } else if !metrics.approx && (metrics.outputTokens > 0 || metrics.genTPS > 0) {
            list.append(
                ConversationMessage(
                    id: msgID,
                    role: .assistant,
                    text: "",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString(),
                    metrics: metrics
                )
            )
            messagesByThread[threadID] = list
        }
        _ = live
    }

    private func appendDelta(threadID: String, turnID: String, text: String, thought: Bool, traceID: String?, live: Bool) {
        let msgID = "stream_\(turnID)"
        var list = messagesByThread[threadID] ?? []
        if let idx = list.firstIndex(where: { $0.id == msgID }) {
            if thought {
                let stepID = "thought_\(turnID)"
                if let sIdx = list[idx].toolSteps.firstIndex(where: { $0.id == stepID }) {
                    let old = list[idx].toolSteps[sIdx]
                    list[idx].toolSteps[sIdx] = ToolStepItem(id: stepID, name: old.name, detail: old.detail + text, durationMs: old.durationMs)
                } else {
                    list[idx].toolSteps.append(ToolStepItem(id: stepID, name: "thinking", detail: text, durationMs: 0))
                }
            } else {
                list[idx].text += text
            }
        } else {
            let message = ConversationMessage(
                id: msgID,
                role: .assistant,
                text: thought ? "" : text,
                toolSteps: thought ? [ToolStepItem(id: "thought_\(turnID)", name: "thinking", detail: text, durationMs: 0)] : [],
                codeFilename: nil,
                codeLanguage: nil,
                codeBody: nil,
                timestamp: currentTimeString()
            )
            list.append(message)
        }
        messagesByThread[threadID] = list
        if live, let idx = threads.firstIndex(where: { $0.id == threadID }), threads[idx].status != .approvalPending {
            threads[idx].status = .running
        }
        _ = traceID
    }

    private func applyToolUpdate(threadID: String, turnID: String, toolCallID: String, title: String, kind: String, status: String) {
        let msgID = "stream_\(turnID)"
        var list = messagesByThread[threadID] ?? []
        if !list.contains(where: { $0.id == msgID }) {
            list.append(
                ConversationMessage(
                    id: msgID,
                    role: .assistant,
                    text: "",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString()
                )
            )
        }
        guard let idx = list.firstIndex(where: { $0.id == msgID }) else { return }
        let stepID = "tool_\(toolCallID)"
        let detail = status.isEmpty ? kind : status
        let name = title.isEmpty ? (kind.isEmpty ? "tool" : kind) : title
        if let sIdx = list[idx].toolSteps.firstIndex(where: { $0.id == stepID }) {
            let old = list[idx].toolSteps[sIdx]
            list[idx].toolSteps[sIdx] = ToolStepItem(id: stepID, name: name, detail: detail, durationMs: old.durationMs)
        } else {
            list[idx].toolSteps.append(ToolStepItem(id: stepID, name: name, detail: detail, durationMs: 0))
        }
        messagesByThread[threadID] = list
    }

    // MARK: - Approvals

    func simulateApproval() {
        let iso = ISO8601DateFormatter()
        let tid = activeThread?.id ?? (isScreenshotMode ? "thr_01_auth" : (threads.first?.id ?? ""))
        if let client = daemonClient, !isScreenshotMode {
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
                    if let idx = self.approvals.firstIndex(where: { $0.id == reg.id }) {
                        self.approvals[idx] = reg
                    } else {
                        self.approvals.insert(reg, at: 0)
                    }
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
            if let client = daemonClient, !isScreenshotMode, !record.id.hasPrefix("apr_demo_") {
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

    private func normalizedResolvedDecision(state: String?, decision: String?) -> String {
        let raw = (state?.isEmpty == false ? state : decision) ?? ""
        switch raw {
        case "approved": return "approved"
        case "expired": return "denied_timeout"
        case "denied": return "denied_by_user"
        case "denied_by_user", "denied_timeout", "cancelled_by_user": return raw
        default: return raw.isEmpty ? "denied_by_user" : raw
        }
    }

    private func rebuildApproval(_ old: ApprovalRecord, decision: String?, actor: String?, reason: String?) -> ApprovalRecord {
        ApprovalRecord(
            id: old.id,
            threadID: old.threadID,
            turnID: old.turnID,
            toolName: old.toolName,
            targetPath: old.targetPath,
            command: old.command,
            riskLevel: old.riskLevel,
            decision: decision ?? old.decision,
            actor: actor ?? old.actor,
            reason: reason ?? old.reason,
            createdAt: old.createdAt,
            expiresAt: old.expiresAt
        )
    }

    private func applyResolvedApproval(_ resolved: ApprovalRecord) {
        let normalized = rebuildApproval(
            resolved,
            decision: normalizedResolvedDecision(state: nil, decision: resolved.decision),
            actor: resolved.actor,
            reason: resolved.reason
        )
        if let idx = approvals.firstIndex(where: { $0.id == normalized.id }) {
            approvals[idx] = normalized
        } else {
            approvals.append(normalized)
        }
        if let tIdx = threads.firstIndex(where: { $0.id == normalized.threadID }),
           threads[tIdx].status == .approvalPending
        {
            threads[tIdx].status = normalized.decision == "approved" ? .running : .idle
        }
        if !isScreenshotMode, let tid = activeThread?.id, tid == normalized.threadID {
            Task { await refreshDiff(threadID: tid) }
        }
    }

    private func applyResolvedApprovalFields(id: String, state: String?, decision: String?, actor: String?, reason: String?) {
        guard let idx = approvals.firstIndex(where: { $0.id == id }) else {
            if !isScreenshotMode {
                Task { await refreshApprovals() }
            }
            return
        }
        let updated = rebuildApproval(
            approvals[idx],
            decision: normalizedResolvedDecision(state: state, decision: decision),
            actor: actor,
            reason: reason
        )
        applyResolvedApproval(updated)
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

    // MARK: - Threads & Turns

    func createThread(title: String, driver: CLIDriver, worktreeEnabled: Bool, branch: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let branchTrimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)

        if isScreenshotMode {
            let tid = "thr_\(UUID().uuidString.prefix(8).lowercased())"
            let wtBranch = worktreeEnabled ? (branchTrimmed.isEmpty ? "wt/\(tid)" : branchTrimmed) : nil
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
            return
        }

        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        let projectID = activeProjectID
        Task {
            do {
                let info = try await client.createThread(
                    projectID: projectID,
                    title: trimmed,
                    driverID: driver.rawValue,
                    worktreeEnabled: worktreeEnabled,
                    branch: branchTrimmed
                )
                let thread = AgentThread(info: info, fallbackProjectID: projectID)
                if let idx = self.threads.firstIndex(where: { $0.id == thread.id }) {
                    self.threads[idx] = thread
                } else {
                    self.threads.insert(thread, at: 0)
                }
                self.activeProjectID = thread.projectID
                self.activeThreadID = thread.id
                self.showNewThreadSheet = false
                self.messagesByThread[thread.id] = []
                await self.refreshDiff(threadID: thread.id)
            } catch {
                self.reportError(error)
            }
        }
    }

    // MARK: - Phase C: Settings (SSH Remote MCP, Keychain Secrets, Skill Lock)

    /// Reloads non-secret Settings state (Keychain presence flags and skill lock status).
    /// Keychain read failures never drop configured secret names: names are only pruned when
    /// the backend definitively reports absence, keeping missing-secret handling fail-closed.
    func reloadSettingsState() async {
        if isScreenshotMode { return }
        settingsMessage = nil
        settingsErrorMessage = nil
        sshTestMessage = nil
        sshTestSucceeded = false
        refreshLaunchAtLoginState()

        var keychainFailed = false
        do {
            sshLeaseTokenStored = try secretStore.credentialExists(account: SecretStore.sshLeaseTokenAccount)
        } catch {
            keychainFailed = true
            settingsErrorMessage = formattedError(error)
        }

        var retained: [String] = []
        var droppedAny = false
        for name in driverSecretEnvNames {
            do {
                if try secretStore.envSecretExists(envName: name) {
                    retained.append(name)
                } else {
                    droppedAny = true
                }
            } catch {
                keychainFailed = true
                retained.append(name)
                if settingsErrorMessage == nil {
                    settingsErrorMessage = formattedError(error)
                }
            }
        }
        if !keychainFailed && droppedAny {
            driverSecretEnvNames = retained
            persistDriverSecretNames()
        }
        await refreshSkillLockStatus(silent: true)
        await refreshUpdateStatus()
    }

    // MARK: - Phase E: Launch at Login (SMAppService)

    func refreshLaunchAtLoginState() {
        if isScreenshotMode { return }
        launchAtLoginStatus = loginItemManager.currentStatus()
        launchAtLoginEnabled = launchAtLoginStatus == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard !isScreenshotMode else { return }
        settingsMessage = nil
        settingsErrorMessage = nil
        do {
            try loginItemManager.setEnabled(enabled)
            refreshLaunchAtLoginState()
            switch launchAtLoginStatus {
            case .requiresApproval:
                settingsMessage = L("settings.login.requires_approval")
            case .enabled:
                settingsMessage = L("settings.login.enabled")
            default:
                settingsMessage = L(enabled ? "settings.login.enabled" : "settings.login.disabled")
            }
        } catch {
            refreshLaunchAtLoginState()
            settingsErrorMessage = Lf("settings.login.failed_fmt", formattedError(error))
        }
    }

    @discardableResult
    func saveSSHRemoteSettings() -> Bool {
        sshTestMessage = nil
        sshTestSucceeded = false
        let host = sshRemoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let portText = sshRemotePort.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = sshRemoteIdentityFile.trimmingCharacters(in: .whitespacesAndNewlines)
        let binary = sshRemoteBinary.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBinary = binary.isEmpty ? "oneagent" : binary
        let tokenEnv = sshRemoteTokenEnv.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTokenEnv = tokenEnv.isEmpty ? "ONEAGENT_MCP_TOKEN" : tokenEnv

        guard !host.isEmpty,
              host.range(of: "^[A-Za-z0-9_][A-Za-z0-9._@:%\\[\\]-]{0,253}$", options: .regularExpression) != nil
        else {
            settingsErrorMessage = L("settings.ssh.invalid_host")
            settingsMessage = nil
            return false
        }
        guard let port = Int(portText), (1...65535).contains(port) else {
            settingsErrorMessage = L("settings.ssh.invalid_port")
            settingsMessage = nil
            return false
        }
        guard identity.utf8.count <= 4096,
              !identity.contains("\n"),
              !identity.contains("\r"),
              !identity.contains("\0"),
              !identity.hasPrefix("-")
        else {
            settingsErrorMessage = L("settings.ssh.invalid_identity")
            settingsMessage = nil
            return false
        }
        guard resolvedBinary.range(of: "^[A-Za-z0-9_./-]{1,255}$", options: .regularExpression) != nil,
              !resolvedBinary.hasPrefix("-")
        else {
            settingsErrorMessage = L("settings.ssh.invalid_binary")
            settingsMessage = nil
            return false
        }
        guard resolvedTokenEnv.range(of: "^[A-Z_][A-Z0-9_]{0,63}$", options: .regularExpression) != nil else {
            settingsErrorMessage = L("settings.ssh.invalid_token_env")
            settingsMessage = nil
            return false
        }

        sshRemoteHost = host
        sshRemotePort = String(port)
        sshRemoteIdentityFile = identity
        sshRemoteBinary = resolvedBinary
        sshRemoteTokenEnv = resolvedTokenEnv

        if !isScreenshotMode {
            let defaults = UserDefaults.standard
            defaults.set(host, forKey: Self.sshHostDefaultsKey)
            defaults.set(String(port), forKey: Self.sshPortDefaultsKey)
            defaults.set(identity, forKey: Self.sshIdentityDefaultsKey)
            defaults.set(resolvedBinary, forKey: Self.sshBinaryDefaultsKey)
            defaults.set(resolvedTokenEnv, forKey: Self.sshTokenEnvDefaultsKey)
        }
        settingsErrorMessage = nil
        settingsMessage = L("settings.ssh.saved")
        return true
    }

    @discardableResult
    func saveSSHLeaseToken(_ rawToken: String) -> Bool {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.range(of: "^[A-Za-z0-9_.-]{8,256}$", options: .regularExpression) != nil else {
            settingsErrorMessage = L("settings.ssh.invalid_token")
            settingsMessage = nil
            return false
        }
        if isScreenshotMode {
            sshLeaseTokenStored = true
            settingsErrorMessage = nil
            settingsMessage = L("settings.ssh.token_saved")
            return true
        }
        do {
            try secretStore.storeCredential(account: SecretStore.sshLeaseTokenAccount, value: token)
            sshLeaseTokenStored = true
            settingsErrorMessage = nil
            settingsMessage = L("settings.ssh.token_saved")
            return true
        } catch {
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
            return false
        }
    }

    func clearSSHLeaseToken() {
        if isScreenshotMode {
            sshLeaseTokenStored = false
            settingsErrorMessage = nil
            settingsMessage = L("settings.ssh.token_cleared")
            return
        }
        do {
            try secretStore.deleteCredential(account: SecretStore.sshLeaseTokenAccount)
            sshLeaseTokenStored = false
            settingsErrorMessage = nil
            settingsMessage = L("settings.ssh.token_cleared")
        } catch {
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
        }
    }

    /// Tests SSH connectivity and remote `oneagent mcp-stdio` reachability via read-only `ping`.
    /// The lease token is loaded from Keychain on demand and never persisted or logged.
    func testSSHConnection() async {
        guard !sshTesting else { return }
        sshTestMessage = nil
        sshTestSucceeded = false
        if isScreenshotMode {
            guard saveSSHRemoteSettings() else { return }
            sshTestSucceeded = true
            sshTestMessage = L("settings.ssh.test_ok")
            return
        }
        guard saveSSHRemoteSettings() else { return }
        guard let client = daemonClient else {
            sshTestSucceeded = false
            sshTestMessage = L("settings.skills.daemon_offline")
            return
        }
        sshTesting = true
        defer { sshTesting = false }
        do {
            let token = try secretStore.loadCredential(account: SecretStore.sshLeaseTokenAccount)
            let port = Int(sshRemotePort) ?? 22
            let resp = try await client.sshCall(
                host: sshRemoteHost,
                port: port,
                identityFile: sshRemoteIdentityFile,
                remoteBinary: sshRemoteBinary,
                tokenEnv: sshRemoteTokenEnv,
                leaseToken: token,
                threadID: activeThread?.id ?? "",
                method: "ping"
            )
            if let remoteErr = resp.remoteError {
                sshTestSucceeded = false
                sshTestMessage = Lf("settings.ssh.remote_error_fmt", remoteErr.message)
            } else {
                sshTestSucceeded = true
                sshTestMessage = L("settings.ssh.test_ok")
            }
        } catch {
            sshTestSucceeded = false
            sshTestMessage = formattedError(error)
        }
    }

    @discardableResult
    func addDriverSecret(envName: String, value: String) -> Bool {
        let name = envName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SecretStore.isValidEnvName(name) else {
            settingsErrorMessage = formattedError(SecretStoreError.invalidEnvName(name))
            settingsMessage = nil
            return false
        }
        if !driverSecretEnvNames.contains(name),
           driverSecretEnvNames.count >= SecretStore.maxEnvSecretEntries
        {
            settingsErrorMessage = L("settings.secrets.too_many")
            settingsMessage = nil
            return false
        }
        if isScreenshotMode {
            guard !value.isEmpty else {
                settingsErrorMessage = formattedError(SecretStoreError.emptyValue(name))
                settingsMessage = nil
                return false
            }
            if !driverSecretEnvNames.contains(name) {
                driverSecretEnvNames.append(name)
                driverSecretEnvNames.sort()
            }
            settingsErrorMessage = nil
            settingsMessage = Lf("settings.secrets.saved_fmt", name)
            return true
        }
        do {
            try secretStore.storeEnvSecret(envName: name, value: value)
            if !driverSecretEnvNames.contains(name) {
                driverSecretEnvNames.append(name)
                driverSecretEnvNames.sort()
                persistDriverSecretNames()
            }
            settingsErrorMessage = nil
            settingsMessage = Lf("settings.secrets.saved_fmt", name)
            return true
        } catch {
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
            return false
        }
    }

    func removeDriverSecret(envName: String) {
        if isScreenshotMode {
            driverSecretEnvNames.removeAll { $0 == envName }
            settingsErrorMessage = nil
            settingsMessage = Lf("settings.secrets.deleted_fmt", envName)
            return
        }
        do {
            try secretStore.deleteEnvSecret(envName: envName)
            driverSecretEnvNames.removeAll { $0 == envName }
            persistDriverSecretNames()
            settingsErrorMessage = nil
            settingsMessage = Lf("settings.secrets.deleted_fmt", envName)
        } catch {
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
        }
    }

    private func persistDriverSecretNames() {
        guard !isScreenshotMode else { return }
        UserDefaults.standard.set(driverSecretEnvNames, forKey: Self.driverSecretNamesDefaultsKey)
    }

    func refreshSkillLockStatus(silent: Bool = false) async {
        if isScreenshotMode { return }
        let root = skillWorkspacePath
        guard let client = daemonClient, !root.isEmpty else {
            skillLockState = nil
            if !silent {
                settingsErrorMessage = L(root.isEmpty ? "settings.skills.no_workspace" : "settings.skills.daemon_offline")
                settingsMessage = nil
            }
            return
        }
        do {
            let state = try await client.skillStatus(workspacePath: root)
            guard root == skillWorkspacePath else { return }
            skillLockState = state
            if !silent {
                settingsErrorMessage = nil
                settingsMessage = L("settings.skills.refreshed")
            }
        } catch {
            guard root == skillWorkspacePath else { return }
            if !silent {
                settingsErrorMessage = formattedError(error)
                settingsMessage = nil
            } else {
                skillLockState = nil
            }
        }
    }

    func lockSkills() async {
        guard !skillLockBusy else { return }
        if isScreenshotMode {
            settingsErrorMessage = nil
            settingsMessage = L("settings.skills.locked_ok")
            return
        }
        let root = skillWorkspacePath
        guard !root.isEmpty else {
            settingsErrorMessage = L("settings.skills.no_workspace")
            settingsMessage = nil
            return
        }
        guard let client = daemonClient else {
            settingsErrorMessage = L("settings.skills.daemon_offline")
            settingsMessage = nil
            return
        }
        skillLockBusy = true
        defer { skillLockBusy = false }
        do {
            let resp = try await client.skillLock(workspacePath: root)
            guard root == skillWorkspacePath else { return }
            skillLockState = resp.status
            settingsErrorMessage = nil
            settingsMessage = L("settings.skills.locked_ok")
        } catch {
            guard root == skillWorkspacePath else { return }
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
        }
    }

    func verifySkills() async {
        guard !skillLockBusy else { return }
        if isScreenshotMode {
            settingsErrorMessage = nil
            settingsMessage = L("settings.skills.verify_ok")
            return
        }
        let root = skillWorkspacePath
        guard !root.isEmpty else {
            settingsErrorMessage = L("settings.skills.no_workspace")
            settingsMessage = nil
            return
        }
        guard let client = daemonClient else {
            settingsErrorMessage = L("settings.skills.daemon_offline")
            settingsMessage = nil
            return
        }
        skillLockBusy = true
        defer { skillLockBusy = false }
        do {
            let state = try await client.skillVerify(workspacePath: root)
            guard root == skillWorkspacePath else { return }
            skillLockState = state
            settingsErrorMessage = nil
            if !state.locked {
                settingsMessage = L("settings.skills.not_locked")
            } else if state.valid {
                settingsMessage = L("settings.skills.verify_ok")
            } else {
                settingsMessage = L("settings.skills.verify_drift")
            }
        } catch {
            guard root == skillWorkspacePath else { return }
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
            await refreshSkillLockStatus(silent: true)
        }
    }

    // MARK: - Update (Settings)

    var effectiveUpdateCheck: UpdateCheckResult? {
        updateStatus?.check ?? updateCheckResult
    }

    var effectiveUpdateInstall: UpdateInstallResult? {
        updateInstallResult ?? updateStatus?.lastInstall
    }

    var isUpdateDownloading: Bool {
        if updateStatus?.state == "downloading" { return true }
        guard let downloadState = updateStatus?.download?.state else { return false }
        return downloadState == "downloading" || downloadState == "verifying"
    }

    var isUpdateInstalling: Bool {
        updateStatus?.state == "installing"
    }

    /// True while an update RPC or background download/install is in flight.
    var isUpdateBusy: Bool {
        updateBusy || isUpdateDownloading || isUpdateInstalling || updateStatus?.state == "checking"
    }

    /// Localized update error for display, resolved from the stored raw code/message
    /// at render time so switching language retranslates it.
    var localizedUpdateError: String? {
        if let key = updateNoticeKey {
            return L(key)
        }
        if let code = updateErrorCode {
            return OneAgentL10n.formatDaemonError(
                errorCode: code,
                fallbackMessage: updateErrorFallback ?? "",
                localeIdentifier: effectiveLocale
            )
        }
        if let fallback = updateErrorFallback, !fallback.isEmpty {
            return OneAgentL10n.formatDaemonError(
                errorCode: nil,
                fallbackMessage: fallback,
                localeIdentifier: effectiveLocale
            )
        }
        return nil
    }

    func localizedUpdateErrorInfo(_ info: UpdateErrorInfo) -> String {
        OneAgentL10n.formatDaemonError(
            errorCode: info.code,
            fallbackMessage: info.message,
            localeIdentifier: effectiveLocale
        )
    }

    func localizedUpdateState(_ state: String) -> String {
        let key = "settings.update.state.\(state)"
        let localized = L(key)
        return localized == key ? state : localized
    }

    func localizedUpdateDownloadState(_ state: String) -> String {
        let key = "settings.update.download_state.\(state)"
        let localized = L(key)
        return localized == key ? state : localized
    }

    func localizedUpdateInstallStatus(_ status: String) -> String {
        let key = "settings.update.install_status.\(status)"
        let localized = L(key)
        return localized == key ? status : localized
    }

    func refreshUpdateStatus() async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        // Passive refresh/poll failures must not latch a local action error.
        await fetchUpdateStatus(client: client, recordError: false)
    }

    func checkForUpdates() async {
        guard !isScreenshotMode else { return }
        guard let client = daemonClient else {
            setUpdateOfflineNotice()
            return
        }
        guard !updateBusy else { return }
        updateBusy = true
        clearUpdateError()
        syncUpdatePolling()
        defer {
            updateBusy = false
            syncUpdatePolling()
        }
        do {
            let result = try await client.call(
                method: "update.check",
                params: [String: String](),
                as: UpdateCheckResult.self
            )
            guard daemonClient === client else { return }
            updateCheckResult = result
            await fetchUpdateStatus(client: client)
        } catch {
            guard daemonClient === client else { return }
            recordUpdateError(error)
            await fetchUpdateStatus(client: client, recordError: false, clearLocalError: false)
        }
    }

    func downloadUpdate() async {
        guard !isScreenshotMode else { return }
        guard let client = daemonClient else {
            setUpdateOfflineNotice()
            return
        }
        guard !updateBusy else { return }
        updateBusy = true
        clearUpdateError()
        syncUpdatePolling()
        defer {
            updateBusy = false
            syncUpdatePolling()
        }
        do {
            let status = try await client.call(
                method: "update.download",
                params: [String: String](),
                as: UpdateStatus.self
            )
            guard daemonClient === client else { return }
            applyUpdateStatus(status)
        } catch {
            guard daemonClient === client else { return }
            recordUpdateError(error)
            await fetchUpdateStatus(client: client, recordError: false, clearLocalError: false)
        }
    }

    func cancelUpdate() async {
        guard !isScreenshotMode else { return }
        guard let client = daemonClient else {
            setUpdateOfflineNotice()
            return
        }
        guard !updateBusy else { return }
        updateBusy = true
        clearUpdateError()
        syncUpdatePolling()
        defer {
            updateBusy = false
            syncUpdatePolling()
        }
        do {
            let status = try await client.call(
                method: "update.cancel",
                params: [String: String](),
                as: UpdateStatus.self
            )
            guard daemonClient === client else { return }
            applyUpdateStatus(status)
        } catch {
            guard daemonClient === client else { return }
            recordUpdateError(error)
            await fetchUpdateStatus(client: client, recordError: false, clearLocalError: false)
        }
    }

    func installUpdate() async {
        guard !isScreenshotMode else { return }
        guard let client = daemonClient else {
            setUpdateOfflineNotice()
            return
        }
        guard !updateBusy else { return }
        updateBusy = true
        clearUpdateError()
        syncUpdatePolling()
        defer {
            updateBusy = false
            syncUpdatePolling()
        }
        do {
            let result = try await client.call(
                method: "update.install",
                params: [String: String](),
                as: UpdateInstallResult.self
            )
            guard daemonClient === client else { return }
            updateInstallResult = result
            await fetchUpdateStatus(client: client)
        } catch {
            guard daemonClient === client else { return }
            recordUpdateError(error)
            await fetchUpdateStatus(client: client, recordError: false, clearLocalError: false)
        }
    }

    /// Called when the Settings sheet closes: stop polling until it is reopened.
    func handleSettingsSheetClosed() {
        stopUpdatePolling()
    }

    private func fetchUpdateStatus(
        client: UDSIPCClient,
        recordError: Bool = true,
        clearLocalError: Bool = true
    ) async {
        let errorGeneration = updateActionErrorGeneration
        do {
            let status = try await client.call(method: "update.status", as: UpdateStatus.self)
            guard daemonClient === client else { return }
            // Do not let a status response that was in flight before a fresh
            // action error clear that error.
            applyUpdateStatus(
                status,
                clearLocalError: clearLocalError && errorGeneration == updateActionErrorGeneration
            )
        } catch {
            guard daemonClient === client, !Task.isCancelled else { return }
            if recordError {
                recordUpdateError(error)
            }
        }
    }

    private func applyUpdateStatus(_ status: UpdateStatus, clearLocalError: Bool = true) {
        updateStatus = status
        // Status is authoritative: clear any cached check/install that the
        // daemon no longer reports (e.g. checksum mismatch invalidated check).
        updateCheckResult = status.check
        updateInstallResult = status.lastInstall
        if updateNoticeKey == "settings.update.daemon_offline" {
            updateNoticeKey = nil
        }
        if clearLocalError {
            updateErrorCode = nil
            updateErrorFallback = nil
        }
        syncUpdatePolling()
    }

    private func syncUpdatePolling() {
        let shouldPoll = showSettingsSheet
            && !isScreenshotMode
            && daemonClient != nil
            && (updateBusy || isUpdateDownloading || isUpdateInstalling || updateStatus?.state == "downloading")
        if shouldPoll {
            guard updatePollTask == nil else { return }
            updatePollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    guard !Task.isCancelled, let self else { break }
                    guard let client = self.daemonClient else { break }
                    await self.fetchUpdateStatus(client: client, recordError: false)
                }
            }
        } else {
            updatePollTask?.cancel()
            updatePollTask = nil
        }
    }

    private func stopUpdatePolling() {
        updatePollTask?.cancel()
        updatePollTask = nil
    }

    private func setUpdateOfflineNotice() {
        updateErrorCode = nil
        updateErrorFallback = nil
        updateNoticeKey = "settings.update.daemon_offline"
    }

    private func recordUpdateError(_ error: Error) {
        updateActionErrorGeneration += 1
        updateNoticeKey = nil
        if case let IPCError.rpcError(_, errorCode, message) = error {
            updateErrorCode = errorCode
            updateErrorFallback = message
        } else if let ipcErr = error as? IPCError {
            updateErrorCode = ipcErr.errorCode
            updateErrorFallback = ipcErr.localizedDescription
        } else {
            updateErrorCode = nil
            updateErrorFallback = error.localizedDescription
        }
    }

    private func clearUpdateError() {
        updateErrorCode = nil
        updateErrorFallback = nil
        updateNoticeKey = nil
    }

    func sendPrompt() {
        let text = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let thread = activeThread else { return }
        let tid = thread.id

        if quotaHandoff?.threadID == tid {
            quotaHandoff = nil
        }
        if text == "/compact" || text.hasPrefix("/compact ") {
            let focus = String(text.dropFirst("/compact".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            draftPrompt = ""
            compactActiveThread(focusNote: focus)
            return
        }
        if text.hasPrefix("/model ") {
            let requested = String(text.dropFirst("/model ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let caps = capabilities(for: thread.driver), caps.models.contains(where: { $0.id == requested }) {
                draftPrompt = ""
                setActiveThreadModel(requested)
                return
            }
        }

        if isScreenshotMode {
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
            return
        }

        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        // Load Keychain secrets on demand right before starting the turn; fail closed without
        // clearing the draft if any configured secret is missing.
        let secretEnv: [String: String]?
        do {
            let loaded = try secretStore.secretEnv(for: driverSecretEnvNames)
            secretEnv = loaded.isEmpty ? nil : loaded
        } catch {
            reportError(error)
            return
        }
        draftPrompt = ""
        let localID = "local_user_\(UUID().uuidString.prefix(8))"
        let previousStatus = threads.first(where: { $0.id == tid })?.status
        pendingLocalUserMessageIDs[tid] = localID
        messagesByThread[tid, default: []].append(
            ConversationMessage(
                id: localID,
                role: .user,
                text: text,
                toolSteps: [],
                codeFilename: nil,
                codeLanguage: nil,
                codeBody: nil,
                timestamp: currentTimeString()
            )
        )
        if let idx = threads.firstIndex(where: { $0.id == tid }) {
            threads[idx].status = .running
        }
        let driverID = thread.driver.rawValue
        let cfgModel = thread.model
        let cfgEffort = thread.reasoningEffort
        let cfgMode = thread.permissionMode
        Task {
            do {
                await self.pendingConfigTask?.value
                let res = try await client.startTurn(
                    threadID: tid,
                    prompt: text,
                    driverID: driverID,
                    secretEnv: secretEnv,
                    model: cfgModel,
                    reasoningEffort: cfgEffort,
                    permissionMode: cfgMode
                )
                // A very fast turn may complete before this response continuation runs; do not
                // resurrect the Stop button for an already-completed turn.
                if self.activeTurnIDs[tid] == nil && !self.completedTurnIDs.contains(res.turnID) {
                    self.activeTurnIDs[tid] = res.turnID
                }
            } catch {
                if self.pendingLocalUserMessageIDs[tid] == localID {
                    self.pendingLocalUserMessageIDs.removeValue(forKey: tid)
                    self.messagesByThread[tid]?.removeAll { $0.id == localID }
                }
                if let idx = self.threads.firstIndex(where: { $0.id == tid }), self.threads[idx].status == .running {
                    self.threads[idx].status = previousStatus ?? .idle
                }
                if self.activeThread?.id == tid {
                    if self.draftPrompt.isEmpty {
                        self.draftPrompt = text
                    }
                } else if self.failedPromptDrafts[tid] == nil {
                    self.failedPromptDrafts[tid] = text
                }
                self.reportError(error)
            }
        }
    }

    func cancelActiveTurn() {
        guard let tid = activeThread?.id else { return }
        if isScreenshotMode {
            if let idx = threads.firstIndex(where: { $0.id == tid }) {
                threads[idx].status = .idle
            }
            return
        }
        guard let client = daemonClient else { return }
        Task {
            do {
                _ = try await client.cancelTurn(threadID: tid)
            } catch {
                self.reportError(error)
            }
        }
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
        guard !body.isEmpty, let tid = activeThread?.id, let diff = diffsByThread[tid] else { return }
        let lineNo = diff.lines.last?.lineNumber ?? 1
        let author = L("inspector.comment_self")
        if isScreenshotMode {
            var updated = diff
            updated.comments.append(
                InlineReviewComment(
                    id: "cmt_\(UUID().uuidString.prefix(6))",
                    author: author,
                    lineNumber: lineNo,
                    body: body
                )
            )
            diffsByThread[tid] = updated
            draftComment = ""
            return
        }
        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        let filePath = diff.filePath
        draftComment = ""
        Task {
            do {
                let record = try await client.addDiffComment(
                    threadID: tid,
                    filePath: filePath,
                    lineNumber: lineNo,
                    author: author,
                    body: body
                )
                var all = self.threadDiffComments[tid] ?? []
                if !all.contains(where: { $0.id == record.id }) {
                    all.append(record)
                    self.threadDiffComments[tid] = all
                }
                if var current = self.diffsByThread[tid], current.filePath == record.filePath {
                    if !current.comments.contains(where: { $0.id == record.id }) {
                        current.comments.append(
                            InlineReviewComment(
                                id: record.id,
                                author: record.author,
                                lineNumber: record.lineNumber,
                                body: record.body
                            )
                        )
                        self.diffsByThread[tid] = current
                    }
                }
            } catch {
                if self.activeThread?.id == tid {
                    if self.draftComment.isEmpty {
                        self.draftComment = body
                    }
                } else {
                    self.failedCommentDrafts[tid] = body
                }
                self.reportError(error)
            }
        }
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

    // MARK: - Wave 3: Cross-driver handoff, subagents, and checkpoints

    func loadSubagents(parentThreadID: String) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        do {
            let list = try await client.listSubagents(parentThreadID: parentThreadID)
            subagentsByParent[parentThreadID] = list
        } catch {
            if Diagnostics.isEnabled {
                Diagnostics.recordEvent(
                    layer: "macos.ui",
                    op: "subagent.list_error",
                    traceID: nil,
                    errCode: (error as? IPCError)?.errorCode,
                    extra: ["parent_thread_id": parentThreadID]
                )
            }
        }
    }

    func loadCheckpoints(threadID: String) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        do {
            let list = try await client.listCheckpoints(threadID: threadID)
            checkpointsByThread[threadID] = list
        } catch {
            if Diagnostics.isEnabled {
                Diagnostics.recordEvent(
                    layer: "macos.ui",
                    op: "checkpoint.list_error",
                    traceID: nil,
                    errCode: (error as? IPCError)?.errorCode,
                    extra: ["thread_id": threadID]
                )
            }
        }
    }

    func toggleSubagentCard(_ parentID: String) {
        toggleSubagentExpansion(parentID)
    }

    func cancelSubagent(parentThreadID: String, subagentThreadID: String) {
        guard let client = daemonClient, !isScreenshotMode else {
            if var list = subagentsByParent[parentThreadID],
               let idx = list.firstIndex(where: { $0.threadID == subagentThreadID }) {
                list[idx] = SubagentInfo(
                    threadID: list[idx].threadID,
                    parentThreadID: list[idx].parentThreadID,
                    title: list[idx].title,
                    driverID: list[idx].driverID,
                    isolationMode: list[idx].isolationMode,
                    status: "failed",
                    lastTurnState: list[idx].lastTurnState,
                    activeTurnID: nil,
                    worktreePath: list[idx].worktreePath,
                    worktreeBranch: list[idx].worktreeBranch,
                    lastAssistantText: list[idx].lastAssistantText,
                    createdAtMs: list[idx].createdAtMs,
                    updatedAtMs: list[idx].updatedAtMs
                )
                subagentsByParent[parentThreadID] = list
            }
            return
        }
        Task {
            do {
                let res = try await client.cancelSubagent(parentThreadID: parentThreadID, subagentThreadID: subagentThreadID)
                self.upsertSubagent(res.subagent, parentID: parentThreadID)
                await self.reloadThreads()
                await self.loadSubagents(parentThreadID: parentThreadID)
            } catch {
                self.reportError(error)
            }
        }
    }

    func collectSubagent(parentThreadID: String, subagentThreadID: String) {
        guard let client = daemonClient, !isScreenshotMode else {
            if let info = subagentInfos(for: parentThreadID).first(where: { $0.threadID == subagentThreadID }) {
                let text = info.lastAssistantText ?? ""
                var list = messagesByThread[parentThreadID] ?? []
                let msgID = "subagent_collect_\(subagentThreadID)_\(Int(Date().timeIntervalSince1970))"
                list.append(ConversationMessage(
                    id: msgID,
                    role: .system,
                    text: "\(info.title): \(text.isEmpty ? L("subagent.no_output") : text)",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString()
                ))
                messagesByThread[parentThreadID] = list
            }
            return
        }
        Task {
            do {
                let res = try await client.collectSubagent(parentThreadID: parentThreadID, subagentThreadID: subagentThreadID)
                self.upsertSubagent(res.subagent, parentID: parentThreadID)
                var list = self.messagesByThread[parentThreadID] ?? []
                let msgID = "subagent_collect_\(subagentThreadID)_\(Int(Date().timeIntervalSince1970 * 1000))"
                let output = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                list.append(ConversationMessage(
                    id: msgID,
                    role: .system,
                    text: "\(res.subagent.title): \(output.isEmpty ? self.L("subagent.no_output") : output)",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: self.currentTimeString()
                ))
                self.messagesByThread[parentThreadID] = list
            } catch {
                self.reportError(error)
            }
        }
    }

    func requestDriverSwitch(_ driver: CLIDriver) {
        guard let thread = activeThread else { return }
        guard driver != thread.driver else { return }
        pendingDriverSwitchThreadID = thread.id
        pendingDriverSwitch = driver
    }

    func cancelDriverSwitch() {
        pendingDriverSwitch = nil
        pendingDriverSwitchThreadID = ""
    }

    func confirmDriverSwitch() {
        guard let driver = pendingDriverSwitch else { return }
        let tid = pendingDriverSwitchThreadID.isEmpty ? activeThreadID : pendingDriverSwitchThreadID
        pendingDriverSwitch = nil
        pendingDriverSwitchThreadID = ""
        let lastPrompt = messagesByThread[tid]?.last(where: { $0.role == .user })?.text ?? ""
        Task {
            _ = await self.performHandoff(threadID: tid, to: driver, breakpoint: lastPrompt)
        }
    }

    private func performHandoff(threadID: String, to driver: CLIDriver, breakpoint: String) async -> Bool {
        if isScreenshotMode {
            if let idx = threads.firstIndex(where: { $0.id == threadID }) {
                threads[idx].driver = driver
                threads[idx].enforcedByOneAgent = driver.enforcedByOneAgent
                threads[idx].model = ""
                threads[idx].reasoningEffort = ""
                threads[idx].permissionMode = ""
            }
            return true
        }
        guard let client = daemonClient, handoffInFlightThreadID == nil else { return false }
        handoffInFlightThreadID = threadID
        defer { if handoffInFlightThreadID == threadID { handoffInFlightThreadID = nil } }
        do {
            let res = try await client.handoffThread(threadID: threadID, toDriverID: driver.rawValue, breakpoint: breakpoint)
            if let idx = threads.firstIndex(where: { $0.id == threadID }) {
                threads[idx].driver = driver
                threads[idx].enforcedByOneAgent = driver.enforcedByOneAgent
                threads[idx].model = ""
                threads[idx].reasoningEffort = ""
                threads[idx].permissionMode = ""
            }
            let payload = DriverHandoffPayload(
                threadID: res.threadID,
                segmentID: res.segmentID,
                fromDriverID: res.fromDriverID,
                toDriverID: res.toDriverID,
                capsule: res.capsule,
                capsuleBytes: res.capsuleBytes,
                breakpoint: res.capsule.breakpointRequest,
                createdAtMs: res.createdAtMs
            )
            applyHandoffPayload(payload, threadID: threadID, live: false)
            if quotaHandoff?.threadID == threadID {
                quotaHandoff = nil
            }
            handoffNotice = Lf("handoff.done_notice", L("driver.\(res.fromDriverID)"), L("driver.\(res.toDriverID)"))
            persistConfig(threadID: threadID, model: "", effort: "", mode: "")
            await loadCapabilities(for: driver)
            return true
        } catch {
            reportError(error)
            return false
        }
    }

    func relayAfterQuota(to driverID: String) {
        guard let quota = quotaHandoff, let driver = CLIDriver(rawValue: driverID) else { return }
        let tid = quota.threadID
        let lastPrompt = messagesByThread[tid]?.last(where: { $0.role == .user })?.text ?? ""
        Task {
            if await self.performHandoff(threadID: tid, to: driver, breakpoint: lastPrompt) {
                self.quotaHandoff = nil
            }
        }
    }

    func dismissHandoffNotice() {
        handoffNotice = nil
    }

    func dismissQuotaHandoff() {
        quotaHandoff = nil
    }

    func showCheckpointDiff(threadID: String, turnID: String) {
        if isScreenshotMode {
            let cp = checkpoint(forTurn: turnID, threadID: threadID)
            checkpointDiffState = CheckpointDiffState(
                threadID: threadID,
                turnID: turnID,
                title: cp?.label ?? turnID,
                diff: "diff --git a/internal/orchestrator/approval.go b/internal/orchestrator/approval.go\n+// checkpoint snapshot diff preview"
            )
            return
        }
        guard let client = daemonClient else { return }
        let cp = checkpoint(forTurn: turnID, threadID: threadID)
        Task {
            do {
                let res = try await client.checkpointDiff(
                    threadID: threadID,
                    checkpointID: cp?.id ?? "",
                    turnID: cp == nil ? turnID : ""
                )
                self.checkpointDiffState = CheckpointDiffState(
                    threadID: threadID,
                    turnID: turnID,
                    title: cp?.label ?? turnID,
                    diff: res.diff.isEmpty ? self.L("checkpoint.diff_empty") : res.diff
                )
            } catch {
                self.reportError(error)
            }
        }
    }

    func dismissCheckpointDiff() {
        checkpointDiffState = nil
    }

    func requestRestoreCheckpoint(threadID: String, turnID: String) {
        if let cp = checkpoint(forTurn: turnID, threadID: threadID) {
            pendingRestoreCheckpoint = cp
            return
        }
        guard let client = daemonClient, !isScreenshotMode else {
            pendingRestoreCheckpoint = TurnCheckpointInfo(
                id: "chk_demo_\(turnID)",
                threadID: threadID,
                turnID: turnID,
                ref: "",
                commitSHA: "",
                treeSHA: nil,
                parentSHA: nil,
                label: L("checkpoint.before_turn"),
                diffStat: nil,
                createdAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                restoredAtMs: nil
            )
            return
        }
        Task {
            do {
                let list = try await client.listCheckpoints(threadID: threadID)
                self.checkpointsByThread[threadID] = list
                if let cp = list.first(where: { $0.turnID == turnID }) {
                    self.pendingRestoreCheckpoint = cp
                }
            } catch {
                self.reportError(error)
            }
        }
    }

    func cancelRestoreCheckpoint() {
        pendingRestoreCheckpoint = nil
    }

    func confirmRestoreCheckpoint() {
        guard let cp = pendingRestoreCheckpoint else { return }
        pendingRestoreCheckpoint = nil
        let tid = cp.threadID.isEmpty ? activeThreadID : cp.threadID
        if isScreenshotMode {
            checkpointNotice = L("checkpoint.restored_notice")
            return
        }
        guard let client = daemonClient else { return }
        restoringCheckpointID = cp.id
        Task {
            defer { if self.restoringCheckpointID == cp.id { self.restoringCheckpointID = nil } }
            do {
                _ = try await client.restoreCheckpoint(threadID: tid, checkpointID: cp.id, turnID: cp.turnID)
                self.checkpointNotice = self.L("checkpoint.restored_notice")
                await self.refreshDiff(threadID: tid)
                await self.loadCheckpoints(threadID: tid)
                await self.reloadThreads()
            } catch {
                self.reportError(error)
            }
        }
    }

    func dismissCheckpointNotice() {
        checkpointNotice = nil
    }

    func setActiveThreadDriver(_ driver: CLIDriver) {
        guard let idx = threads.firstIndex(where: { $0.id == activeThreadID }) else { return }
        let threadID = threads[idx].id
        threads[idx].driver = driver
        threads[idx].enforcedByOneAgent = driver.enforcedByOneAgent
        // Driver-specific model/effort/permission IDs are not portable across drivers; clear the
        // persisted overrides so the new driver falls back to its own advertised defaults.
        threads[idx].model = ""
        threads[idx].reasoningEffort = ""
        threads[idx].permissionMode = ""
        persistConfig(threadID: threadID, model: "", effort: "", mode: "")
        if !isScreenshotMode {
            Task { await loadCapabilities(for: driver) }
        }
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
        let basePath = activeThread?.worktreePath
            ?? (activeProject?.rootPath ?? FileManager.default.currentDirectoryPath)
        let fullURL = URL(fileURLWithPath: basePath).appendingPathComponent(relativePath)
        if let client = daemonClient, !isScreenshotMode {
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
        errorBanner = formattedError(error)
    }

    private func formattedError(_ error: Error) -> String {
        if let ipcErr = error as? IPCError {
            return OneAgentL10n.formatDaemonError(
                errorCode: ipcErr.errorCode,
                fallbackMessage: ipcErr.localizedDescription,
                localeIdentifier: effectiveLocale
            )
        }
        if let secretErr = error as? SecretStoreError {
            switch secretErr {
            case let .secretMissing(name):
                return OneAgentL10n.format("settings.secrets.missing_fmt", localeIdentifier: effectiveLocale, name)
            case let .invalidEnvName(name):
                return OneAgentL10n.format("settings.secrets.invalid_name_fmt", localeIdentifier: effectiveLocale, name)
            case let .emptyValue(name):
                return OneAgentL10n.format("settings.secrets.empty_fmt", localeIdentifier: effectiveLocale, name)
            case let .containsNUL(name):
                return OneAgentL10n.format("settings.secrets.nul_fmt", localeIdentifier: effectiveLocale, name)
            case let .valueTooLarge(name):
                return OneAgentL10n.format("settings.secrets.too_large_fmt", localeIdentifier: effectiveLocale, name)
            default:
                return OneAgentL10n.formatDaemonError(
                    errorCode: secretErr.errorCode,
                    fallbackMessage: secretErr.localizedDescription,
                    localeIdentifier: effectiveLocale
                )
            }
        }
        return OneAgentL10n.formatDaemonError(
            errorCode: nil,
            fallbackMessage: error.localizedDescription,
            localeIdentifier: effectiveLocale
        )
    }

    private func currentTimeString() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: Date())
    }
}
