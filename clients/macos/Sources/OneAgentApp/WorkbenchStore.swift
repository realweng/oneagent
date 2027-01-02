import AppKit
import Foundation
import Observation
import OneAgentCore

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
    let launcher: DaemonLauncher
    let secretStore: SecretStore
    let loginItemManager: LoginItemManaging
    let gateCoordinator: ApprovalGateCoordinator
    let notifier: MacOSNotificationDispatcher
    var ttlTimer: Timer?
    var memoryTimer: Timer?
    var daemonClient: UDSIPCClient?
    var eventTask: Task<Void, Never>?
    var activeTurnIDs: [String: String] = [:]
    var completedTurnIDs: Set<String> = []
    var lastAppliedSeq: [String: UInt64] = [:]
    var historyReplayInProgress = false
    var bufferedLiveEvents: [DaemonEvent] = []
    var pendingLocalUserMessageIDs: [String: String] = [:]
    var expiryRefreshRequested: Set<String> = []
    var reconnectScheduled = false
    var isStopping = false
    var assemblingFixPromptThreadID: String?
    var failedCommentDrafts: [String: String] = [:]
    var failedPromptDrafts: [String: String] = [:]
    var updatePollTask: Task<Void, Never>?
    var updateActionErrorGeneration = 0
    var compactedCardKeys: Set<String> = []

    var onAppearanceChanged: ((AppThemeMode) -> Void)?
    var onLocaleChanged: ((AppLocaleMode) -> Void)?

    static let sshHostDefaultsKey = "oneagent.settings.ssh.host"
    static let sshPortDefaultsKey = "oneagent.settings.ssh.port"
    static let sshIdentityDefaultsKey = "oneagent.settings.ssh.identity_file"
    static let sshBinaryDefaultsKey = "oneagent.settings.ssh.remote_binary"
    static let sshTokenEnvDefaultsKey = "oneagent.settings.ssh.token_env"
    static let driverSecretNamesDefaultsKey = "oneagent.settings.secrets.env_names"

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

    func expireStaleApprovalsIfNeeded() {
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

    func subscribeToEvents(_ client: UDSIPCClient) async {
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

    func handleEventStreamTerminated() {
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
}
