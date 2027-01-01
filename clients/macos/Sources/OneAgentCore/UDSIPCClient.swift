import Darwin
import Foundation

public struct DaemonStatus: Codable, Equatable, Sendable {
    public let version: String
    public let dataDir: String
    public let socketPath: String
    public let interruptedTurns: Int
    public let cancelledApproval: Int
    public let pendingApprovals: Int

    enum CodingKeys: String, CodingKey {
        case version
        case dataDir = "data_dir"
        case socketPath = "socket_path"
        case interruptedTurns = "interrupted_turns"
        case cancelledApproval = "cancelled_approval"
        case pendingApprovals = "pending_approvals"
    }
}

public struct ApprovalRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let threadID: String
    public let turnID: String?
    public let toolName: String
    public let targetPath: String?
    public let command: String?
    public let riskLevel: String
    public let decision: String
    public let actor: String?
    public let reason: String?
    public let createdAt: String?
    public let expiresAt: String?

    public init(
        id: String,
        threadID: String,
        turnID: String? = nil,
        toolName: String,
        targetPath: String? = nil,
        command: String? = nil,
        riskLevel: String,
        decision: String,
        actor: String? = nil,
        reason: String? = nil,
        createdAt: String? = nil,
        expiresAt: String? = nil
    ) {
        self.id = id
        self.threadID = threadID
        self.turnID = turnID
        self.toolName = toolName
        self.targetPath = targetPath
        self.command = command
        self.riskLevel = riskLevel
        self.decision = decision
        self.actor = actor
        self.reason = reason
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case threadID = "thread_id"
        case turnID = "turn_id"
        case toolName = "tool_name"
        case targetPath = "target_path"
        case command
        case riskLevel = "risk_level"
        case decision
        case actor
        case reason
        case createdAt = "created_at"
        case expiresAt = "expires_at"
    }
}

public struct LeaseToken: Codable, Equatable, Sendable {
    public let token: String
    public let threadID: String
    public let scope: String
    public let issuedAt: String
    public let expiresAt: String
    public let revoked: Bool

    enum CodingKeys: String, CodingKey {
        case token
        case threadID = "thread_id"
        case scope
        case issuedAt = "issued_at"
        case expiresAt = "expires_at"
        case revoked
    }
}

public struct WorkspaceInfo: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let rootPath: String
    public let isGitRepo: Bool
    public let createdAtMs: Int64?
    public let updatedAtMs: Int64?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case rootPath = "root_path"
        case isGitRepo = "is_git_repo"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }
}

public struct ThreadInfo: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let projectID: String?
    public let title: String
    public let driverID: String
    public let driverSessionID: String?
    public let workspacePath: String
    public let worktreePath: String?
    public let worktreeBranch: String?
    public let baseCommitSHA: String?
    public let model: String?
    public let reasoningEffort: String?
    public let permissionMode: String?
    public let isArchived: Bool
    public let lastEventSeq: UInt64?
    public let createdAtMs: Int64?
    public let updatedAtMs: Int64?
    public let status: String
    public let parentThreadID: String?
    public let role: String?
    public let isolationMode: String?

    enum CodingKeys: String, CodingKey {
        case id
        case projectID = "project_id"
        case title
        case driverID = "driver_id"
        case driverSessionID = "driver_session_id"
        case workspacePath = "workspace_path"
        case worktreePath = "worktree_path"
        case worktreeBranch = "worktree_branch"
        case baseCommitSHA = "base_commit_sha"
        case model
        case reasoningEffort = "reasoning_effort"
        case permissionMode = "permission_mode"
        case isArchived = "is_archived"
        case lastEventSeq = "last_event_seq"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
        case status
        case parentThreadID = "parent_thread_id"
        case role
        case isolationMode = "isolation_mode"
    }
}

// MARK: - Wave 3: Cross-driver handoff, subagents, and turn checkpoints

public struct HandoffWorktreeInfo: Codable, Equatable, Sendable {
    public let path: String
    public let branch: String?
    public let baseCommit: String?
    public let gitStatus: [String]
    public let gitDiffStat: String

    enum CodingKeys: String, CodingKey {
        case path
        case branch
        case baseCommit = "base_commit"
        case gitStatus = "git_status"
        case gitDiffStat = "git_diff_stat"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        self.branch = try c.decodeIfPresent(String.self, forKey: .branch)
        self.baseCommit = try c.decodeIfPresent(String.self, forKey: .baseCommit)
        self.gitStatus = try c.decodeIfPresent([String].self, forKey: .gitStatus) ?? []
        self.gitDiffStat = try c.decodeIfPresent(String.self, forKey: .gitDiffStat) ?? ""
    }
}

public struct HandoffCommentRef: Codable, Equatable, Sendable {
    public let filePath: String
    public let lineNumber: Int
    public let author: String
    public let body: String

    enum CodingKeys: String, CodingKey {
        case filePath = "file_path"
        case lineNumber = "line_number"
        case author
        case body
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.filePath = try c.decodeIfPresent(String.self, forKey: .filePath) ?? ""
        self.lineNumber = try c.decodeIfPresent(Int.self, forKey: .lineNumber) ?? 0
        self.author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        self.body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
    }
}

public struct HandoffCapsuleInfo: Codable, Equatable, Sendable {
    public let version: Int
    public let threadID: String
    public let fromDriverID: String
    public let toDriverID: String
    public let originalGoal: String
    public let recentDecisions: [String]
    public let worktree: HandoffWorktreeInfo
    public let unresolvedComments: [HandoffCommentRef]
    public let breakpointRequest: String
    public let generatedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case version
        case threadID = "thread_id"
        case fromDriverID = "from_driver_id"
        case toDriverID = "to_driver_id"
        case originalGoal = "original_goal"
        case recentDecisions = "recent_decisions"
        case worktree
        case unresolvedComments = "unresolved_comments"
        case breakpointRequest = "breakpoint_request"
        case generatedAtMs = "generated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.threadID = try c.decodeIfPresent(String.self, forKey: .threadID) ?? ""
        self.fromDriverID = try c.decodeIfPresent(String.self, forKey: .fromDriverID) ?? ""
        self.toDriverID = try c.decodeIfPresent(String.self, forKey: .toDriverID) ?? ""
        self.originalGoal = try c.decodeIfPresent(String.self, forKey: .originalGoal) ?? ""
        self.recentDecisions = try c.decodeIfPresent([String].self, forKey: .recentDecisions) ?? []
        self.worktree = try c.decodeIfPresent(HandoffWorktreeInfo.self, forKey: .worktree) ?? HandoffWorktreeInfo.empty
        self.unresolvedComments = try c.decodeIfPresent([HandoffCommentRef].self, forKey: .unresolvedComments) ?? []
        self.breakpointRequest = try c.decodeIfPresent(String.self, forKey: .breakpointRequest) ?? ""
        self.generatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .generatedAtMs) ?? 0
    }
}

public extension HandoffWorktreeInfo {
    static let empty = try! JSONDecoder().decode(HandoffWorktreeInfo.self, from: Data("{}".utf8))
}

public struct ThreadHandoffResult: Codable, Equatable, Sendable {
    public let threadID: String
    public let fromDriverID: String
    public let toDriverID: String
    public let segmentID: String
    public let capsule: HandoffCapsuleInfo
    public let capsuleJSON: String?
    public let capsuleBytes: Int
    public let prompt: String?
    public let createdAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case fromDriverID = "from_driver_id"
        case toDriverID = "to_driver_id"
        case segmentID = "segment_id"
        case capsule
        case capsuleJSON = "capsule_json"
        case capsuleBytes = "capsule_bytes"
        case prompt
        case createdAtMs = "created_at_ms"
    }
}

public struct SubagentInfo: Codable, Equatable, Sendable, Identifiable {
    public let threadID: String
    public let parentThreadID: String
    public let title: String
    public let driverID: String
    public let isolationMode: String
    public let status: String
    public let lastTurnState: String?
    public let activeTurnID: String?
    public let worktreePath: String?
    public let worktreeBranch: String?
    public let lastAssistantText: String?
    public let createdAtMs: Int64
    public let updatedAtMs: Int64

    public var id: String { threadID }

    public init(
        threadID: String,
        parentThreadID: String,
        title: String,
        driverID: String,
        isolationMode: String,
        status: String,
        lastTurnState: String? = nil,
        activeTurnID: String? = nil,
        worktreePath: String? = nil,
        worktreeBranch: String? = nil,
        lastAssistantText: String? = nil,
        createdAtMs: Int64 = 0,
        updatedAtMs: Int64 = 0
    ) {
        self.threadID = threadID
        self.parentThreadID = parentThreadID
        self.title = title
        self.driverID = driverID
        self.isolationMode = isolationMode
        self.status = status
        self.lastTurnState = lastTurnState
        self.activeTurnID = activeTurnID
        self.worktreePath = worktreePath
        self.worktreeBranch = worktreeBranch
        self.lastAssistantText = lastAssistantText
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
    }

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case parentThreadID = "parent_thread_id"
        case title
        case driverID = "driver_id"
        case isolationMode = "isolation_mode"
        case status
        case lastTurnState = "last_turn_state"
        case activeTurnID = "active_turn_id"
        case worktreePath = "worktree_path"
        case worktreeBranch = "worktree_branch"
        case lastAssistantText = "last_assistant_text"
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.threadID = try c.decodeIfPresent(String.self, forKey: .threadID) ?? ""
        self.parentThreadID = try c.decodeIfPresent(String.self, forKey: .parentThreadID) ?? ""
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.driverID = try c.decodeIfPresent(String.self, forKey: .driverID) ?? ""
        self.isolationMode = try c.decodeIfPresent(String.self, forKey: .isolationMode) ?? ""
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? "idle"
        self.lastTurnState = try c.decodeIfPresent(String.self, forKey: .lastTurnState)
        self.activeTurnID = try c.decodeIfPresent(String.self, forKey: .activeTurnID)
        self.worktreePath = try c.decodeIfPresent(String.self, forKey: .worktreePath)
        self.worktreeBranch = try c.decodeIfPresent(String.self, forKey: .worktreeBranch)
        self.lastAssistantText = try c.decodeIfPresent(String.self, forKey: .lastAssistantText)
        self.createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
        self.updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0
    }
}

public struct SubagentListResult: Codable, Equatable, Sendable {
    public let parentThreadID: String
    public let subagents: [SubagentInfo]

    enum CodingKeys: String, CodingKey {
        case parentThreadID = "parent_thread_id"
        case subagents
    }
}

public struct SpawnSubagentResult: Codable, Equatable, Sendable {
    public let subagent: SubagentInfo
    public let threadID: String
    public let turnID: String
    public let traceID: String

    enum CodingKeys: String, CodingKey {
        case subagent
        case threadID = "thread_id"
        case turnID = "turn_id"
        case traceID = "trace_id"
    }
}

public struct CancelSubagentResult: Codable, Equatable, Sendable {
    public let subagent: SubagentInfo
    public let cancelled: Bool
    public let turnID: String?

    enum CodingKeys: String, CodingKey {
        case subagent
        case cancelled
        case turnID = "turn_id"
    }
}

public struct CollectSubagentResult: Codable, Equatable, Sendable {
    public let subagent: SubagentInfo
    public let threadID: String
    public let output: String
    public let turnID: String?

    enum CodingKeys: String, CodingKey {
        case subagent
        case threadID = "thread_id"
        case output
        case turnID = "turn_id"
    }
}

public struct TurnCheckpointInfo: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let threadID: String
    public let turnID: String
    public let ref: String
    public let commitSHA: String
    public let treeSHA: String?
    public let parentSHA: String?
    public let label: String
    public let diffStat: String?
    public let createdAtMs: Int64
    public let restoredAtMs: Int64?

    public init(
        id: String,
        threadID: String,
        turnID: String,
        ref: String,
        commitSHA: String,
        treeSHA: String? = nil,
        parentSHA: String? = nil,
        label: String,
        diffStat: String? = nil,
        createdAtMs: Int64 = 0,
        restoredAtMs: Int64? = nil
    ) {
        self.id = id
        self.threadID = threadID
        self.turnID = turnID
        self.ref = ref
        self.commitSHA = commitSHA
        self.treeSHA = treeSHA
        self.parentSHA = parentSHA
        self.label = label
        self.diffStat = diffStat
        self.createdAtMs = createdAtMs
        self.restoredAtMs = restoredAtMs
    }

    enum CodingKeys: String, CodingKey {
        case id
        case threadID = "thread_id"
        case turnID = "turn_id"
        case ref
        case commitSHA = "commit_sha"
        case treeSHA = "tree_sha"
        case parentSHA = "parent_sha"
        case label
        case diffStat = "diff_stat"
        case createdAtMs = "created_at_ms"
        case restoredAtMs = "restored_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.threadID = try c.decodeIfPresent(String.self, forKey: .threadID) ?? ""
        self.turnID = try c.decodeIfPresent(String.self, forKey: .turnID) ?? ""
        self.ref = try c.decodeIfPresent(String.self, forKey: .ref) ?? ""
        self.commitSHA = try c.decodeIfPresent(String.self, forKey: .commitSHA) ?? ""
        self.treeSHA = try c.decodeIfPresent(String.self, forKey: .treeSHA)
        self.parentSHA = try c.decodeIfPresent(String.self, forKey: .parentSHA)
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        self.diffStat = try c.decodeIfPresent(String.self, forKey: .diffStat)
        self.createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
        self.restoredAtMs = try c.decodeIfPresent(Int64.self, forKey: .restoredAtMs)
    }
}

public struct CheckpointListResponse: Codable, Equatable, Sendable {
    public let threadID: String
    public let checkpoints: [TurnCheckpointInfo]

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case checkpoints
    }
}

public struct CheckpointDiffResponse: Codable, Equatable, Sendable {
    public let threadID: String
    public let checkpointID: String?
    public let turnID: String?
    public let diff: String

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case checkpointID = "checkpoint_id"
        case turnID = "turn_id"
        case diff
    }
}

public struct CheckpointRestoreResponse: Codable, Equatable, Sendable {
    public let threadID: String
    public let checkpoint: TurnCheckpointInfo
    public let restored: Bool

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case checkpoint
        case restored
    }
}

// MARK: - Wave 2: Dynamic driver capabilities, compaction, and turn metrics

public struct DriverModelCapability: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let contextWindow: Int
    public let supportsEffort: Bool
    public let defaultEffort: String

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case contextWindow = "context_window"
        case supportsEffort = "supports_effort"
        case defaultEffort = "default_effort"
    }

    public init(id: String, label: String, contextWindow: Int = 200000, supportsEffort: Bool = false, defaultEffort: String = "") {
        self.id = id
        self.label = label
        self.contextWindow = contextWindow
        self.supportsEffort = supportsEffort
        self.defaultEffort = defaultEffort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? self.id
        self.contextWindow = try c.decodeIfPresent(Int.self, forKey: .contextWindow) ?? 0
        self.supportsEffort = try c.decodeIfPresent(Bool.self, forKey: .supportsEffort) ?? false
        self.defaultEffort = try c.decodeIfPresent(String.self, forKey: .defaultEffort) ?? ""
    }
}

public struct PermissionModeCapability: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let description: String?

    public init(id: String, label: String, description: String? = nil) {
        self.id = id
        self.label = label
        self.description = description
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? self.id
        self.description = try c.decodeIfPresent(String.self, forKey: .description)
    }
}

public struct SlashCommandCapability: Codable, Equatable, Sendable, Identifiable {
    public let name: String
    public let description: String
    public let argsHint: String
    public let source: String

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case argsHint = "args_hint"
        case source
    }

    public init(name: String, description: String = "", argsHint: String = "", source: String = "cli_builtin") {
        self.name = name
        self.description = description
        self.argsHint = argsHint
        self.source = source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.argsHint = try c.decodeIfPresent(String.self, forKey: .argsHint) ?? ""
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? "cli_builtin"
    }
}

public struct DriverCapabilities: Codable, Equatable, Sendable {
    public let driverID: String
    public let label: String
    public let available: Bool
    public let defaultModel: String
    public let models: [DriverModelCapability]
    public let effortLevels: [String]
    public let defaultEffort: String
    public let permissionModes: [PermissionModeCapability]
    public let defaultPermissionMode: String
    public let slashCommands: [SlashCommandCapability]
    public let contextWindow: Int
    public let compactionThreshold: Double
    public let supportsNativeCompact: Bool

    enum CodingKeys: String, CodingKey {
        case driverID = "driver_id"
        case label
        case available
        case defaultModel = "default_model"
        case models
        case effortLevels = "effort_levels"
        case defaultEffort = "default_effort"
        case permissionModes = "permission_modes"
        case defaultPermissionMode = "default_permission_mode"
        case slashCommands = "slash_commands"
        case contextWindow = "context_window"
        case compactionThreshold = "compaction_threshold"
        case supportsNativeCompact = "supports_native_compact"
    }

    public init(
        driverID: String,
        label: String,
        available: Bool = true,
        defaultModel: String = "",
        models: [DriverModelCapability] = [],
        effortLevels: [String] = [],
        defaultEffort: String = "",
        permissionModes: [PermissionModeCapability] = [],
        defaultPermissionMode: String = "",
        slashCommands: [SlashCommandCapability] = [],
        contextWindow: Int = 200000,
        compactionThreshold: Double = 0.85,
        supportsNativeCompact: Bool = false
    ) {
        self.driverID = driverID
        self.label = label
        self.available = available
        self.defaultModel = defaultModel
        self.models = models
        self.effortLevels = effortLevels
        self.defaultEffort = defaultEffort
        self.permissionModes = permissionModes
        self.defaultPermissionMode = defaultPermissionMode
        self.slashCommands = slashCommands
        self.contextWindow = contextWindow
        self.compactionThreshold = compactionThreshold
        self.supportsNativeCompact = supportsNativeCompact
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.driverID = try c.decodeIfPresent(String.self, forKey: .driverID) ?? ""
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? self.driverID
        self.available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? false
        self.defaultModel = try c.decodeIfPresent(String.self, forKey: .defaultModel) ?? ""
        self.models = try c.decodeIfPresent([DriverModelCapability].self, forKey: .models) ?? []
        self.effortLevels = try c.decodeIfPresent([String].self, forKey: .effortLevels) ?? []
        self.defaultEffort = try c.decodeIfPresent(String.self, forKey: .defaultEffort) ?? ""
        self.permissionModes = try c.decodeIfPresent([PermissionModeCapability].self, forKey: .permissionModes) ?? []
        self.defaultPermissionMode = try c.decodeIfPresent(String.self, forKey: .defaultPermissionMode) ?? ""
        self.slashCommands = try c.decodeIfPresent([SlashCommandCapability].self, forKey: .slashCommands) ?? []
        self.contextWindow = try c.decodeIfPresent(Int.self, forKey: .contextWindow) ?? 200000
        self.compactionThreshold = try c.decodeIfPresent(Double.self, forKey: .compactionThreshold) ?? 0.85
        self.supportsNativeCompact = try c.decodeIfPresent(Bool.self, forKey: .supportsNativeCompact) ?? false
    }
}

public struct CompactThreadResult: Codable, Equatable, Sendable {
    public let threadID: String
    public let method: String
    public let summary: String
    public let focusNote: String?
    public let previousSession: String?
    public let tokensBefore: Int
    public let tokensAfter: Int
    public let contextPercent: Double
    public let compactedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case method
        case summary
        case focusNote = "focus_note"
        case previousSession = "previous_session_id"
        case tokensBefore = "tokens_before"
        case tokensAfter = "tokens_after"
        case contextPercent = "context_percent"
        case compactedAtMs = "compacted_at_ms"
    }

    public init(
        threadID: String,
        method: String,
        summary: String,
        focusNote: String? = nil,
        previousSession: String? = nil,
        tokensBefore: Int,
        tokensAfter: Int,
        contextPercent: Double,
        compactedAtMs: Int64
    ) {
        self.threadID = threadID
        self.method = method
        self.summary = summary
        self.focusNote = focusNote
        self.previousSession = previousSession
        self.tokensBefore = tokensBefore
        self.tokensAfter = tokensAfter
        self.contextPercent = contextPercent
        self.compactedAtMs = compactedAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.threadID = try c.decodeIfPresent(String.self, forKey: .threadID) ?? ""
        self.method = try c.decodeIfPresent(String.self, forKey: .method) ?? "core_summary"
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.focusNote = try c.decodeIfPresent(String.self, forKey: .focusNote)
        self.previousSession = try c.decodeIfPresent(String.self, forKey: .previousSession)
        self.tokensBefore = try c.decodeIfPresent(Int.self, forKey: .tokensBefore) ?? 0
        self.tokensAfter = try c.decodeIfPresent(Int.self, forKey: .tokensAfter) ?? 0
        self.contextPercent = try c.decodeIfPresent(Double.self, forKey: .contextPercent) ?? 0
        self.compactedAtMs = try c.decodeIfPresent(Int64.self, forKey: .compactedAtMs) ?? 0
    }
}

public struct StartTurnResult: Codable, Equatable, Sendable {
    public let turnID: String
    public let threadID: String
    public let traceID: String?
    public let state: String
    public let driverID: String

    enum CodingKeys: String, CodingKey {
        case turnID = "turn_id"
        case threadID = "thread_id"
        case traceID = "trace_id"
        case state
        case driverID = "driver_id"
    }
}

public struct GitDiffLine: Codable, Equatable, Sendable {
    public let kind: String
    public let oldLine: Int?
    public let newLine: Int?
    public let content: String

    enum CodingKeys: String, CodingKey {
        case kind
        case oldLine = "old_line"
        case newLine = "new_line"
        case content
    }
}

public struct GitDiffHunk: Codable, Equatable, Sendable {
    public let header: String
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    public let lines: [GitDiffLine]

    enum CodingKeys: String, CodingKey {
        case header
        case oldStart = "old_start"
        case oldCount = "old_count"
        case newStart = "new_start"
        case newCount = "new_count"
        case lines
    }
}

public struct GitDiffFile: Codable, Equatable, Sendable {
    public let path: String
    public let oldPath: String?
    public let added: Int
    public let removed: Int
    public let hunks: [GitDiffHunk]

    enum CodingKeys: String, CodingKey {
        case path
        case oldPath = "old_path"
        case added
        case removed
        case hunks
    }
}

public struct GitDiffResult: Codable, Equatable, Sendable {
    public let threadID: String
    public let root: String
    public let patch: String
    public let files: [GitDiffFile]
    public let added: Int
    public let removed: Int

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case root
        case patch
        case files
        case added
        case removed
    }
}

// MARK: - Phase B: Worktrees & Diff Review Comments

public struct WorktreeInfo: Codable, Equatable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let head: String
    public let branch: String
    public let isMain: Bool
    public let dirty: Bool
    public let threadID: String?
    public let threadTitle: String?
    public let threadStatus: String?

    public init(
        path: String,
        head: String,
        branch: String,
        isMain: Bool,
        dirty: Bool,
        threadID: String? = nil,
        threadTitle: String? = nil,
        threadStatus: String? = nil
    ) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isMain = isMain
        self.dirty = dirty
        self.threadID = threadID
        self.threadTitle = threadTitle
        self.threadStatus = threadStatus
    }

    enum CodingKeys: String, CodingKey {
        case path
        case head
        case branch
        case isMain = "is_main"
        case dirty
        case threadID = "thread_id"
        case threadTitle = "thread_title"
        case threadStatus = "thread_status"
    }
}

public struct WorktreeListResult: Codable, Equatable, Sendable {
    public let workspaceID: String?
    public let repoPath: String
    public let currentBranch: String?
    public let worktrees: [WorktreeInfo]

    enum CodingKeys: String, CodingKey {
        case workspaceID = "workspace_id"
        case repoPath = "repo_path"
        case currentBranch = "current_branch"
        case worktrees
    }
}

public struct MergeWorktreeResult: Codable, Equatable, Sendable {
    public let threadID: String
    public let branch: String
    public let targetBranch: String
    public let commitSHA: String
    public let merged: Bool
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case branch
        case targetBranch = "target_branch"
        case commitSHA = "commit_sha"
        case merged
        case message
    }
}

public struct DiffCommentRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let threadID: String
    public let filePath: String
    public let lineNumber: Int
    public let author: String
    public let body: String
    public let state: String
    public let createdAtMs: Int64

    public init(
        id: String,
        threadID: String,
        filePath: String,
        lineNumber: Int,
        author: String,
        body: String,
        state: String,
        createdAtMs: Int64
    ) {
        self.id = id
        self.threadID = threadID
        self.filePath = filePath
        self.lineNumber = lineNumber
        self.author = author
        self.body = body
        self.state = state
        self.createdAtMs = createdAtMs
    }

    enum CodingKeys: String, CodingKey {
        case id
        case threadID = "thread_id"
        case filePath = "file_path"
        case lineNumber = "line_number"
        case author
        case body
        case state
        case createdAtMs = "created_at_ms"
    }
}

public struct AssembleFixPromptResult: Codable, Equatable, Sendable {
    public let prompt: String
    public let commentCount: Int

    enum CodingKeys: String, CodingKey {
        case prompt
        case commentCount = "comment_count"
    }
}

// MARK: - Phase C: SecretStore / Skill pinning / SSH remote MCP bridge

/// Minimal JSON value used for opaque JSON-RPC params (e.g. SSH remote tool calls).
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(v): try container.encode(v)
        case let .number(v): try container.encode(v)
        case let .bool(v): try container.encode(v)
        case let .object(v): try container.encode(v)
        case let .array(v): try container.encode(v)
        case .null: try container.encodeNil()
        }
    }
}

/// State of `skills.lock.json` for a workspace (mirrors Go `orchestrator.SkillLockState`).
public struct SkillLockStateResponse: Codable, Equatable, Sendable {
    public let workspacePath: String
    public let locked: Bool
    public let lockPath: String
    public let root: String?
    public let fileCount: Int
    public let valid: Bool
    public let driftFiles: [String]?
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case workspacePath = "workspace_path"
        case locked
        case lockPath = "lock_path"
        case root
        case fileCount = "file_count"
        case valid
        case driftFiles = "drift_files"
        case message
    }

    public init(
        workspacePath: String,
        locked: Bool,
        lockPath: String,
        root: String? = nil,
        fileCount: Int,
        valid: Bool,
        driftFiles: [String]? = nil,
        message: String? = nil
    ) {
        self.workspacePath = workspacePath
        self.locked = locked
        self.lockPath = lockPath
        self.root = root
        self.fileCount = fileCount
        self.valid = valid
        self.driftFiles = driftFiles
        self.message = message
    }
}

public struct SkillLockWriteResponse: Codable, Equatable, Sendable {
    public let status: SkillLockStateResponse

    public init(status: SkillLockStateResponse) {
        self.status = status
    }
}

public struct SSHRemoteRPCErrorInfo: Codable, Equatable, Sendable {
    public let code: Int
    public let message: String

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
}

/// Response from daemon `ssh.call` (remote mcp-stdio result body is intentionally opaque here).
public struct SSHBridgeCallResponse: Decodable, Equatable, Sendable {
    public let approved: Bool
    public let approvalID: String?
    public let remoteMethod: String?
    public let remoteError: SSHRemoteRPCErrorInfo?

    enum CodingKeys: String, CodingKey {
        case approved
        case approvalID = "approval_id"
        case remoteMethod = "remote_method"
        case remoteError = "remote_error"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.approved = try c.decodeIfPresent(Bool.self, forKey: .approved) ?? false
        self.approvalID = try c.decodeIfPresent(String.self, forKey: .approvalID)
        self.remoteMethod = try c.decodeIfPresent(String.self, forKey: .remoteMethod)
        self.remoteError = try c.decodeIfPresent(SSHRemoteRPCErrorInfo.self, forKey: .remoteError)
    }
}

/// Server-initiated push event (`events.push` notification params).
public struct DaemonEvent: Equatable, Sendable {
    public let event: String
    public let threadID: String?
    public let traceID: String?
    public let tsMs: Int64
    public let seq: UInt64?
    public let data: Data?

    public init(
        event: String,
        threadID: String? = nil,
        traceID: String? = nil,
        tsMs: Int64 = 0,
        seq: UInt64? = nil,
        data: Data? = nil
    ) {
        self.event = event
        self.threadID = threadID
        self.traceID = traceID
        self.tsMs = tsMs
        self.seq = seq
        self.data = data
    }

    public func decodeData<T: Decodable>(_ type: T.Type = T.self) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

/// One page returned by `events.replay` (persisted NDJSON events).
public struct EventReplayPage: Equatable, Sendable {
    public let events: [DaemonEvent]
    public let hasMore: Bool

    public init(events: [DaemonEvent], hasMore: Bool) {
        self.events = events
        self.hasMore = hasMore
    }
}

public enum IPCError: Error, LocalizedError, Equatable, Sendable {
    case socketPathTooLong(String)
    case syscallFailed(String, Int32)
    case frameTooLarge(UInt32)
    case emptyFrame
    case invalidFrameHeader
    case eof
    case invalidResponse(String)
    case rpcError(code: Int, errorCode: String?, message: String)
    case daemonBinaryNotFound
    case daemonReadyTimeout(String)
    case insecureBootTokenPermissions(UInt16)

    public var errorCode: String? {
        if case let .rpcError(_, code, _) = self {
            return code
        }
        return nil
    }

    public var errorDescription: String? {
        switch self {
        case let .socketPathTooLong(p): return "Unix socket path too long: \(p)"
        case let .syscallFailed(op, err): return "\(op) failed: \(String(cString: strerror(err))) (\(err))"
        case let .frameTooLarge(n): return "IPC frame exceeds 16 MiB limit: \(n)"
        case .emptyFrame: return "IPC frame length must be > 0"
        case .invalidFrameHeader: return "IPC frame header must be exactly 4 bytes"
        case .eof: return "Unexpected EOF on UDS IPC socket"
        case let .invalidResponse(msg): return "Invalid IPC response: \(msg)"
        case let .rpcError(code, errCode, msg):
            if let errCode, !errCode.isEmpty {
                return "RPC error \(code) (\(errCode)): \(msg)"
            }
            return "RPC error \(code): \(msg)"
        case .daemonBinaryNotFound: return "Could not locate oneagent daemon binary"
        case let .daemonReadyTimeout(path): return "Timed out waiting for daemon socket/token at \(path)"
        case let .insecureBootTokenPermissions(mode):
            return String(format: "Boot token file permissions must be 0600, got %04o", mode)
        }
    }
}

/// Binary 4-byte big-endian uint32 framing helpers matching Go `internal/transport/framing.go`.
public enum IPCFraming {
    public static let maxFrameBytes: UInt32 = 16 * 1024 * 1024

    public static func encodeFrame(_ payload: Data) throws -> Data {
        guard !payload.isEmpty else {
            throw IPCError.emptyFrame
        }
        guard payload.count <= Int(maxFrameBytes) else {
            throw IPCError.frameTooLarge(UInt32(payload.count))
        }
        var lengthBE = UInt32(payload.count).bigEndian
        var frame = Data(capacity: 4 + payload.count)
        withUnsafeBytes(of: &lengthBE) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    public static func decodeFrameLength(_ header: Data) throws -> UInt32 {
        guard header.count == 4 else {
            throw IPCError.invalidFrameHeader
        }
        let n: UInt32 = header.withUnsafeBytes { ptr in
            let b0 = UInt32(ptr[0]) << 24
            let b1 = UInt32(ptr[1]) << 16
            let b2 = UInt32(ptr[2]) << 8
            let b3 = UInt32(ptr[3])
            return b0 | b1 | b2 | b3
        }
        guard n > 0 else { throw IPCError.emptyFrame }
        guard n <= maxFrameBytes else { throw IPCError.frameTooLarge(n) }
        return n
    }
}

/// Pure Swift POSIX AF_UNIX client speaking 4-byte big-endian length-prefixed JSON-RPC 2.0
/// directly to `oneagent daemon` (zero HTTP/WebSocket exposure).
///
/// Full-duplex design: a dedicated reader thread dispatches responses by request id while
/// routing server-initiated `events.push` notifications into `AsyncStream<DaemonEvent>`s.
public final class UDSIPCClient: @unchecked Sendable {
    private let fd: Int32
    private let readerQueue = DispatchQueue(label: "ai.oneagent.uds.reader")
    private let writerLock = NSLock()
    private let stateLock = NSLock()

    private var nextID: UInt64 = 1
    private var closed = false
    private var pending: [String: PendingCall] = [:]
    private var eventContinuations: [UUID: AsyncStream<DaemonEvent>.Continuation] = [:]

    /// Connects to `socketPath` and immediately authenticates via first-frame `auth.hello`.
    public init(socketPath: String, bootToken: String, timeoutSeconds: Int = 5) throws {
        let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else {
            throw IPCError.syscallFailed("socket(AF_UNIX)", errno)
        }

        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = withUnsafePointer(to: &tv) {
            setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }
        _ = withUnsafePointer(to: &tv) {
            setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            Darwin.close(sock)
            throw IPCError.socketPathTooLong(socketPath)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            for (i, b) in pathBytes.enumerated() {
                rawBuf[i] = b
            }
            rawBuf[pathBytes.count] = 0
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(sock, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            let err = errno
            Darwin.close(sock)
            throw IPCError.syscallFailed("connect(\(socketPath))", err)
        }

        self.fd = sock
        self.nextID = 2

        do {
            try self.performInitialAuth(bootToken: bootToken)
        } catch {
            Darwin.close(sock)
            self.markClosedWithoutFD()
            throw error
        }

        // Switch to blocking full-duplex reads: the reader loop stays parked on read(2).
        var zero = timeval(tv_sec: 0, tv_usec: 0)
        _ = withUnsafePointer(to: &zero) {
            setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }
        _ = withUnsafePointer(to: &zero) {
            setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }

        // Capture only the fd in the reader loop so `self` can deinit (and close the fd in deinit)
        // while the thread is parked in read(2); shutdown/close from deinit unblocks it.
        let readerFD = sock
        readerQueue.async { [weak self] in
            while true {
                let frame: Data
                do {
                    frame = try UDSIPCClient.readFrameBlocking(fd: readerFD)
                } catch {
                    self?.failConnection(error)
                    return
                }
                guard let self else { return }
                self.handleIncomingFrame(frame)
            }
        }
    }

    deinit {
        close()
    }

    /// Initial synchronous `auth.hello` exchange performed before the reader loop starts.
    private func performInitialAuth(bootToken: String) throws {
        let debugOn = Diagnostics.isEnabled
        let resolvedTraceID: String? = debugOn ? Diagnostics.newTraceID() : nil
        let span = debugOn
            ? Diagnostics.beginSpan(layer: "macos.uds", op: "auth.hello", traceID: resolvedTraceID)
            : Diagnostics.beginSpan(layer: "", op: "")

        let encodeStart: UInt64 = debugOn ? DispatchTime.now().uptimeNanoseconds : 0
        var reqDict: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "auth.hello",
            "params": ["ipc_boot_token": bootToken],
        ]
        if let resolvedTraceID {
            reqDict["trace_id"] = resolvedTraceID
        }
        let reqBytes = try JSONSerialization.data(withJSONObject: reqDict)
        // Clear sensitive value as soon as serialization completed.
        reqDict.removeAll()
        let frame = try IPCFraming.encodeFrame(reqBytes)
        let encodeMs: Double = debugOn
            ? Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- encodeStart)
            : 0

        let rttStart: UInt64 = debugOn ? DispatchTime.now().uptimeNanoseconds : 0
        let respBytes: Data
        do {
            try frame.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var sent = 0
                while sent < frame.count {
                    let n = Darwin.write(fd, base.advanced(by: sent), frame.count - sent)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw IPCError.syscallFailed("write", errno)
                    }
                    if n == 0 { throw IPCError.eof }
                    sent += n
                }
            }
            respBytes = try Self.readFrameBlocking(fd: fd)
        } catch {
            if debugOn {
                let rttMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- rttStart)
                span.end(bytesIn: 0, bytesOut: frame.count, errCode: "ERR_UDS_AUTH", extra: ["encode_ms": encodeMs, "uds_rtt_ms": rttMs])
            }
            throw error
        }
        let rttMs: Double = debugOn
            ? Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- rttStart)
            : 0

        let decodeStart: UInt64 = debugOn ? DispatchTime.now().uptimeNanoseconds : 0
        guard
            let envelope = try JSONSerialization.jsonObject(with: respBytes) as? [String: Any],
            let result = envelope["result"] as? [String: Any],
            let auth = result["authenticated"] as? Bool,
            auth
        else {
            if let errObj = (try? JSONSerialization.jsonObject(with: respBytes)) as? [String: Any],
               let e = errObj["error"] as? [String: Any]
            {
                let code = e["code"] as? Int ?? -32603
                let errCode = e["error_code"] as? String
                let msg = e["message"] as? String ?? "auth.hello failed"
                if debugOn {
                    let decodeMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- decodeStart)
                    span.end(
                        bytesIn: respBytes.count,
                        bytesOut: frame.count,
                        errCode: errCode ?? "ERR_RPC_\(code)",
                        extra: ["encode_ms": encodeMs, "uds_rtt_ms": rttMs, "decode_ms": decodeMs]
                    )
                }
                throw IPCError.rpcError(code: code, errorCode: errCode, message: msg)
            }
            if debugOn {
                let decodeMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- decodeStart)
                span.end(
                    bytesIn: respBytes.count,
                    bytesOut: frame.count,
                    errCode: "ERR_INVALID_RESPONSE",
                    extra: ["encode_ms": encodeMs, "uds_rtt_ms": rttMs, "decode_ms": decodeMs]
                )
            }
            throw IPCError.invalidResponse("auth.hello did not return authenticated=true")
        }
        if debugOn {
            let decodeMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- decodeStart)
            span.end(
                bytesIn: respBytes.count,
                bytesOut: frame.count,
                extra: ["encode_ms": encodeMs, "uds_rtt_ms": rttMs, "decode_ms": decodeMs]
            )
        }
    }

    private func markClosedWithoutFD() {
        stateLock.lock()
        closed = true
        stateLock.unlock()
    }

    public func close() {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let pendingSnapshot = pending
        pending.removeAll()
        let continuationSnapshot = eventContinuations
        eventContinuations.removeAll()
        stateLock.unlock()

        _ = Darwin.shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)

        for (_, call) in pendingSnapshot {
            finishSpanWithError(call, error: IPCError.eof, bytesIn: 0)
            complete(call, result: .failure(IPCError.eof))
        }
        for (_, continuation) in continuationSnapshot {
            continuation.finish()
        }
    }

    // MARK: - Typed async/await RPC API

    public func daemonStatus() async throws -> DaemonStatus {
        try await call(method: "daemon.status", as: DaemonStatus.self)
    }

    public func registerApproval(
        threadID: String,
        turnID: String = "",
        toolName: String,
        targetPath: String = "",
        command: String = "",
        riskLevel: String = "medium",
        ttlSeconds: Int = 45
    ) async throws -> ApprovalRecord {
        struct Params: Encodable {
            let thread_id: String
            let turn_id: String
            let tool_name: String
            let target_path: String
            let command: String
            let risk_level: String
            let ttl_seconds: Int
        }
        return try await call(
            method: "approval.register",
            params: Params(
                thread_id: threadID,
                turn_id: turnID,
                tool_name: toolName,
                target_path: targetPath,
                command: command,
                risk_level: riskLevel,
                ttl_seconds: ttlSeconds
            ),
            as: ApprovalRecord.self
        )
    }

    public func listApprovals() async throws -> [ApprovalRecord] {
        struct ListResp: Decodable, Sendable {
            let pending: [ApprovalRecord]?
        }
        let resp = try await call(method: "approval.list", as: ListResp.self)
        return resp.pending ?? []
    }

    public func resolveApproval(
        approvalID: String,
        allow: Bool,
        actor: String = "macos-native",
        reason: String = ""
    ) async throws -> ApprovalRecord {
        struct Params: Encodable {
            let approval_id: String
            let allow: Bool
            let actor: String
            let reason: String
        }
        return try await call(
            method: "approval.resolve",
            params: Params(approval_id: approvalID, allow: allow, actor: actor, reason: reason),
            as: ApprovalRecord.self
        )
    }

    // MARK: - Workspace / Thread / Turn / Diff RPCs

    public func listWorkspaces() async throws -> [WorkspaceInfo] {
        struct Resp: Decodable, Sendable {
            let workspaces: [WorkspaceInfo]?
        }
        let resp = try await call(method: "workspace.list", as: Resp.self)
        return resp.workspaces ?? []
    }

    public func addWorkspace(name: String, rootPath: String) async throws -> WorkspaceInfo {
        struct Params: Encodable {
            let name: String
            let root_path: String
        }
        return try await call(
            method: "workspace.add",
            params: Params(name: name, root_path: rootPath),
            as: WorkspaceInfo.self
        )
    }

    public func listThreads(projectID: String = "", includeArchived: Bool = false) async throws -> [ThreadInfo] {
        struct Params: Encodable {
            let project_id: String
            let include_archived: Bool
        }
        struct Resp: Decodable, Sendable {
            let threads: [ThreadInfo]?
        }
        let resp = try await call(
            method: "thread.list",
            params: Params(project_id: projectID, include_archived: includeArchived),
            as: Resp.self
        )
        return resp.threads ?? []
    }

    public func createThread(
        projectID: String,
        title: String,
        driverID: String,
        workspacePath: String = "",
        worktreeEnabled: Bool = false,
        branch: String = "",
        model: String = "",
        reasoningEffort: String = "",
        permissionMode: String = ""
    ) async throws -> ThreadInfo {
        struct Params: Encodable {
            let project_id: String
            let title: String
            let driver_id: String
            let workspace_path: String
            let worktree_enabled: Bool
            let branch: String
            let model: String?
            let reasoning_effort: String?
            let permission_mode: String?
        }
        return try await call(
            method: "thread.create",
            params: Params(
                project_id: projectID,
                title: title,
                driver_id: driverID,
                workspace_path: workspacePath,
                worktree_enabled: worktreeEnabled,
                branch: branch,
                model: model.isEmpty ? nil : model,
                reasoning_effort: reasoningEffort.isEmpty ? nil : reasoningEffort,
                permission_mode: permissionMode.isEmpty ? nil : permissionMode
            ),
            as: ThreadInfo.self
        )
    }

    public func driverCapabilities(driverID: String, workspacePath: String = "") async throws -> DriverCapabilities {
        struct Params: Encodable {
            let driver_id: String
            let workspace_path: String
        }
        return try await call(
            method: "driver.capabilities",
            params: Params(driver_id: driverID, workspace_path: workspacePath),
            as: DriverCapabilities.self
        )
    }

    public func updateThreadConfig(
        threadID: String,
        model: String? = nil,
        reasoningEffort: String? = nil,
        permissionMode: String? = nil
    ) async throws -> ThreadInfo {
        struct Params: Encodable {
            let thread_id: String
            let model: String?
            let reasoning_effort: String?
            let permission_mode: String?
        }
        return try await call(
            method: "thread.update_config",
            params: Params(
                thread_id: threadID,
                model: model,
                reasoning_effort: reasoningEffort,
                permission_mode: permissionMode
            ),
            as: ThreadInfo.self
        )
    }

    public func compactThread(
        threadID: String,
        focusNote: String = "",
        automatic: Bool = false
    ) async throws -> CompactThreadResult {
        struct Params: Encodable {
            let thread_id: String
            let focus_note: String?
            let automatic: Bool
        }
        return try await call(
            method: "thread.compact",
            params: Params(
                thread_id: threadID,
                focus_note: focusNote.isEmpty ? nil : focusNote,
                automatic: automatic
            ),
            as: CompactThreadResult.self
        )
    }

    public func handoffThread(
        threadID: String,
        toDriverID: String,
        breakpoint: String = ""
    ) async throws -> ThreadHandoffResult {
        struct Params: Encodable {
            let thread_id: String
            let to_driver_id: String
            let breakpoint: String?
        }
        return try await call(
            method: "thread.handoff",
            params: Params(
                thread_id: threadID,
                to_driver_id: toDriverID,
                breakpoint: breakpoint.isEmpty ? nil : breakpoint
            ),
            as: ThreadHandoffResult.self
        )
    }

    public func spawnSubagent(
        parentThreadID: String,
        prompt: String,
        isolationMode: String = "readonly",
        driverID: String = "",
        title: String = ""
    ) async throws -> SpawnSubagentResult {
        struct Params: Encodable {
            let parent_thread_id: String
            let prompt: String
            let isolation_mode: String
            let driver_id: String?
            let title: String?
        }
        return try await call(
            method: "subagent.spawn",
            params: Params(
                parent_thread_id: parentThreadID,
                prompt: prompt,
                isolation_mode: isolationMode,
                driver_id: driverID.isEmpty ? nil : driverID,
                title: title.isEmpty ? nil : title
            ),
            as: SpawnSubagentResult.self
        )
    }

    public func listSubagents(parentThreadID: String) async throws -> [SubagentInfo] {
        struct Params: Encodable {
            let parent_thread_id: String
        }
        let resp = try await call(
            method: "subagent.list",
            params: Params(parent_thread_id: parentThreadID),
            as: SubagentListResult.self
        )
        return resp.subagents
    }

    public func cancelSubagent(parentThreadID: String, subagentThreadID: String) async throws -> CancelSubagentResult {
        struct Params: Encodable {
            let parent_thread_id: String
            let subagent_thread_id: String
        }
        return try await call(
            method: "subagent.cancel",
            params: Params(parent_thread_id: parentThreadID, subagent_thread_id: subagentThreadID),
            as: CancelSubagentResult.self
        )
    }

    public func collectSubagent(parentThreadID: String, subagentThreadID: String) async throws -> CollectSubagentResult {
        struct Params: Encodable {
            let parent_thread_id: String
            let subagent_thread_id: String
        }
        return try await call(
            method: "subagent.collect",
            params: Params(parent_thread_id: parentThreadID, subagent_thread_id: subagentThreadID),
            as: CollectSubagentResult.self
        )
    }

    public func listCheckpoints(threadID: String) async throws -> [TurnCheckpointInfo] {
        struct Params: Encodable {
            let thread_id: String
        }
        let resp = try await call(
            method: "checkpoint.list",
            params: Params(thread_id: threadID),
            as: CheckpointListResponse.self
        )
        return resp.checkpoints
    }

    public func checkpointDiff(
        threadID: String,
        checkpointID: String = "",
        turnID: String = ""
    ) async throws -> CheckpointDiffResponse {
        struct Params: Encodable {
            let thread_id: String
            let checkpoint_id: String?
            let turn_id: String?
        }
        return try await call(
            method: "checkpoint.diff",
            params: Params(
                thread_id: threadID,
                checkpoint_id: checkpointID.isEmpty ? nil : checkpointID,
                turn_id: turnID.isEmpty ? nil : turnID
            ),
            as: CheckpointDiffResponse.self
        )
    }

    public func restoreCheckpoint(
        threadID: String,
        checkpointID: String = "",
        turnID: String = ""
    ) async throws -> CheckpointRestoreResponse {
        struct Params: Encodable {
            let thread_id: String
            let checkpoint_id: String?
            let turn_id: String?
        }
        return try await call(
            method: "checkpoint.restore",
            params: Params(
                thread_id: threadID,
                checkpoint_id: checkpointID.isEmpty ? nil : checkpointID,
                turn_id: turnID.isEmpty ? nil : turnID
            ),
            as: CheckpointRestoreResponse.self
        )
    }

    public func archiveThread(threadID: String) async throws -> ThreadInfo {
        struct Params: Encodable {
            let thread_id: String
        }
        return try await call(
            method: "thread.archive",
            params: Params(thread_id: threadID),
            as: ThreadInfo.self
        )
    }

    public func startTurn(
        threadID: String,
        prompt: String,
        driverID: String = "",
        secretEnv: [String: String]? = nil,
        model: String = "",
        reasoningEffort: String = "",
        permissionMode: String = ""
    ) async throws -> StartTurnResult {
        struct Params: Encodable {
            let thread_id: String
            let prompt: String
            let driver_id: String
            let secret_env: [String: String]?
            let model: String?
            let reasoning_effort: String?
            let permission_mode: String?
        }
        return try await call(
            method: "turn.start",
            params: Params(
                thread_id: threadID,
                prompt: prompt,
                driver_id: driverID,
                secret_env: secretEnv,
                model: model.isEmpty ? nil : model,
                reasoning_effort: reasoningEffort.isEmpty ? nil : reasoningEffort,
                permission_mode: permissionMode.isEmpty ? nil : permissionMode
            ),
            as: StartTurnResult.self
        )
    }

    @discardableResult
    public func cancelTurn(threadID: String) async throws -> Bool {
        struct Params: Encodable {
            let thread_id: String
        }
        struct Resp: Decodable, Sendable {
            let cancelled: Bool
        }
        let resp = try await call(
            method: "turn.cancel",
            params: Params(thread_id: threadID),
            as: Resp.self
        )
        return resp.cancelled
    }

    public func gitDiff(threadID: String) async throws -> GitDiffResult {
        struct Params: Encodable {
            let thread_id: String
        }
        return try await call(
            method: "git.diff",
            params: Params(thread_id: threadID),
            as: GitDiffResult.self
        )
    }

    // MARK: - Phase B: Worktree management RPCs

    public func listWorktrees(workspaceID: String = "", repoPath: String = "") async throws -> WorktreeListResult {
        struct Params: Encodable {
            let workspace_id: String
            let repo_path: String
        }
        return try await call(
            method: "worktree.list",
            params: Params(workspace_id: workspaceID, repo_path: repoPath),
            as: WorktreeListResult.self
        )
    }

    public func mergeWorktree(threadID: String, targetBranch: String = "") async throws -> MergeWorktreeResult {
        struct Params: Encodable {
            let thread_id: String
            let target_branch: String
        }
        return try await call(
            method: "worktree.merge",
            params: Params(thread_id: threadID, target_branch: targetBranch),
            as: MergeWorktreeResult.self
        )
    }

    @discardableResult
    public func removeWorktree(threadID: String, force: Bool = false) async throws -> Bool {
        struct Params: Encodable {
            let thread_id: String
            let force: Bool
        }
        struct Resp: Decodable, Sendable {
            let removed: Bool
        }
        let resp = try await call(
            method: "worktree.remove",
            params: Params(thread_id: threadID, force: force),
            as: Resp.self
        )
        return resp.removed
    }

    // MARK: - Phase B: Diff review comment RPCs

    public func addDiffComment(
        threadID: String,
        filePath: String,
        lineNumber: Int,
        author: String = "",
        body: String
    ) async throws -> DiffCommentRecord {
        struct Params: Encodable {
            let thread_id: String
            let file_path: String
            let line_number: Int
            let author: String
            let body: String
        }
        return try await call(
            method: "comment.add",
            params: Params(
                thread_id: threadID,
                file_path: filePath,
                line_number: lineNumber,
                author: author,
                body: body
            ),
            as: DiffCommentRecord.self
        )
    }

    public func listDiffComments(threadID: String) async throws -> [DiffCommentRecord] {
        struct Params: Encodable {
            let thread_id: String
        }
        struct Resp: Decodable, Sendable {
            let comments: [DiffCommentRecord]?
        }
        let resp = try await call(
            method: "comment.list",
            params: Params(thread_id: threadID),
            as: Resp.self
        )
        return resp.comments ?? []
    }

    @discardableResult
    public func deleteDiffComment(commentID: String) async throws -> Bool {
        struct Params: Encodable {
            let comment_id: String
        }
        struct Resp: Decodable, Sendable {
            let deleted: Bool
        }
        let resp = try await call(
            method: "comment.delete",
            params: Params(comment_id: commentID),
            as: Resp.self
        )
        return resp.deleted
    }

    public func assembleFixPrompt(threadID: String, locale: String = "") async throws -> AssembleFixPromptResult {
        struct Params: Encodable {
            let thread_id: String
            let locale: String
        }
        return try await call(
            method: "comment.assemble_prompt",
            params: Params(thread_id: threadID, locale: locale),
            as: AssembleFixPromptResult.self
        )
    }

    /// Replays one page of persisted NDJSON events for a thread via `events.replay`.
    public func replayEventsPage(threadID: String, afterSeq: UInt64 = 0, limit: Int = 500) async throws -> EventReplayPage {
        struct Params: Encodable {
            let thread_id: String
            let after_seq: UInt64
            let limit: Int
        }
        let paramsData = try Self.encodeParams(Params(thread_id: threadID, after_seq: afterSeq, limit: limit))
        let raw = try await callRaw(method: "events.replay", paramsData: paramsData)
        guard
            let obj = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
        else {
            return EventReplayPage(events: [], hasMore: false)
        }
        let arr = obj["events"] as? [[String: Any]] ?? []
        let hasMore = obj["has_more"] as? Bool ?? false
        let events: [DaemonEvent] = arr.compactMap { rec in
            guard let kind = rec["kind"] as? String else { return nil }
            var data: Data?
            var payloadThreadID: String?
            if let payload = rec["payload"], !(payload is NSNull) {
                data = try? JSONSerialization.data(withJSONObject: payload, options: [.fragmentsAllowed])
                if let dict = payload as? [String: Any] {
                    payloadThreadID = dict["thread_id"] as? String
                }
            }
            let tsMs = (rec["ts_ms"] as? NSNumber)?.int64Value ?? 0
            let seq = (rec["seq"] as? NSNumber)?.uint64Value
            return DaemonEvent(
                event: kind,
                threadID: payloadThreadID ?? threadID,
                traceID: nil,
                tsMs: tsMs,
                seq: seq,
                data: data
            )
        }
        return EventReplayPage(events: events, hasMore: hasMore)
    }

    /// Replays persisted NDJSON events for a thread via `events.replay`, returning them as `DaemonEvent`s.
    public func replayEvents(threadID: String, afterSeq: UInt64 = 0, limit: Int = 500) async throws -> [DaemonEvent] {
        try await replayEventsPage(threadID: threadID, afterSeq: afterSeq, limit: limit).events
    }

    public func issueToken(threadID: String, scope: String = "read", ttlSeconds: Int = 900) async throws -> LeaseToken {
        struct Params: Encodable {
            let thread_id: String
            let scope: String
            let ttl_seconds: Int
        }
        return try await call(
            method: "token.issue",
            params: Params(thread_id: threadID, scope: scope, ttl_seconds: ttlSeconds),
            as: LeaseToken.self
        )
    }

    public func validateToken(_ token: String) async throws -> LeaseToken {
        try await call(method: "token.validate", params: ["token": token], as: LeaseToken.self)
    }

    public func revokeToken(_ token: String) async throws -> Bool {
        struct RevokeResp: Decodable, Sendable {
            let revoked: Bool
        }
        let resp = try await call(method: "token.revoke", params: ["token": token], as: RevokeResp.self)
        return resp.revoked
    }

    public func validateOpenPath(rootDir: String, targetPath: String) async throws -> String {
        struct PathResp: Decodable, Sendable {
            let ok: Bool
            let resolved_path: String
        }
        let resp = try await call(
            method: "path.validate_open",
            params: ["root_dir": rootDir, "target_path": targetPath],
            as: PathResp.self
        )
        return resp.resolved_path
    }

    public func setSetting<T: Encodable & Sendable>(key: String, value: T) async throws {
        _ = try await call(
            method: "settings.set",
            params: SettingSetParams(key: key, value: value),
            as: SettingSetResp.self
        )
    }

    public func getSetting<T: Decodable & Sendable>(key: String, as type: T.Type = T.self) async throws -> T? {
        let resp = try await call(method: "settings.get", params: ["key": key], as: SettingGetResp<T>.self)
        return resp.found ? resp.value : nil
    }

    public func shutdownDaemon() async throws {
        struct Resp: Decodable, Sendable { let stopping: Bool }
        _ = try await call(method: "daemon.shutdown", as: Resp.self)
    }

    // MARK: - Server Push Subscriptions

    /// Subscribes to daemon push events (`events.subscribe`) and returns a typed `AsyncStream<DaemonEvent>`.
    /// The stream terminates when the connection closes or the subscription is released.
    public func subscribe(topics: [String]? = nil, threadID: String? = nil) async throws -> AsyncStream<DaemonEvent> {
        let token = UUID()
        let stream = AsyncStream<DaemonEvent>(bufferingPolicy: .bufferingNewest(1024)) { continuation in
            self.addEventContinuation(token, continuation: continuation)
            continuation.onTermination = { [weak self] _ in
                self?.removeEventContinuation(token)
            }
        }
        var params: [String: Any] = [:]
        if let threadID, !threadID.isEmpty {
            params["thread_id"] = threadID
        }
        if let topics, !topics.isEmpty {
            params["topics"] = topics
        }
        do {
            let paramsData = try JSONSerialization.data(withJSONObject: params)
            _ = try await callRaw(method: "events.subscribe", paramsData: paramsData)
            return stream
        } catch {
            removeEventContinuation(token)
            throw error
        }
    }

    private func addEventContinuation(_ token: UUID, continuation: AsyncStream<DaemonEvent>.Continuation) {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            continuation.finish()
            return
        }
        eventContinuations[token] = continuation
        stateLock.unlock()
    }

    private func removeEventContinuation(_ token: UUID) {
        stateLock.lock()
        eventContinuations.removeValue(forKey: token)
        stateLock.unlock()
    }

    private func broadcastEvent(_ event: DaemonEvent) {
        stateLock.lock()
        let continuations = Array(eventContinuations.values)
        stateLock.unlock()
        for continuation in continuations {
            continuation.yield(event)
        }
    }

    // MARK: - Generic RPC Dispatch

    public func call<T: Decodable & Sendable>(
        method: String,
        traceID: String? = nil,
        as type: T.Type = T.self
    ) async throws -> T {
        let data = try await callRaw(method: method, paramsData: nil, traceID: traceID)
        return try JSONDecoder().decode(T.self, from: data)
    }

    public func call<P: Encodable, T: Decodable & Sendable>(
        method: String,
        params: P,
        traceID: String? = nil,
        as type: T.Type = T.self
    ) async throws -> T {
        let encoded = try Self.encodeParams(params)
        let data = try await callRaw(method: method, paramsData: encoded, traceID: traceID)
        return try JSONDecoder().decode(T.self, from: data)
    }

    public func callRaw(
        method: String,
        paramsData: Data? = nil,
        traceID: String? = nil
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            do {
                try enqueueRequest(
                    method: method,
                    paramsData: paramsData,
                    traceID: traceID,
                    continuation: continuation,
                    syncWait: nil
                )
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    /// Synchronous RPC variant used by launcher lifecycle probes. Safe from non-async call sites;
    /// responses are delivered by the background reader loop while this call waits on a semaphore.
    public func callRawSync(
        method: String,
        paramsData: Data? = nil,
        traceID: String? = nil
    ) throws -> Data {
        let wait = SyncWait()
        let (key, call) = try enqueueRequest(
            method: method,
            paramsData: paramsData,
            traceID: traceID,
            continuation: nil,
            syncWait: wait
        )
        if wait.semaphore.wait(timeout: .now() + .seconds(30)) == .timedOut {
            stateLock.lock()
            let removed = pending.removeValue(forKey: key)
            stateLock.unlock()
            if removed != nil {
                finishSpanWithError(
                    call,
                    error: IPCError.rpcError(code: -32000, errorCode: "ERR_TIMEOUT", message: "IPC call timed out: \(method)"),
                    bytesIn: 0
                )
            }
            throw IPCError.rpcError(code: -32000, errorCode: "ERR_TIMEOUT", message: "IPC call timed out: \(method)")
        }
        guard let result = wait.result else {
            throw IPCError.eof
        }
        return try result.get()
    }

    @discardableResult
    private func enqueueRequest(
        method: String,
        paramsData: Data?,
        traceID: String?,
        continuation: CheckedContinuation<Data, Error>?,
        syncWait: SyncWait?
    ) throws -> (key: String, call: PendingCall) {
        let debugOn = Diagnostics.isEnabled
        let resolvedTraceID: String? = (traceID?.isEmpty == false)
            ? traceID
            : (debugOn ? Diagnostics.newTraceID() : nil)
        let span = debugOn
            ? Diagnostics.beginSpan(layer: "macos.uds", op: method, traceID: resolvedTraceID)
            : Diagnostics.beginSpan(layer: "", op: "")

        let encodeStart: UInt64 = debugOn ? DispatchTime.now().uptimeNanoseconds : 0
        stateLock.lock()
        if closed {
            stateLock.unlock()
            span.end(bytesIn: 0, bytesOut: 0, errCode: "ERR_UDS_CLOSED")
            throw IPCError.eof
        }
        let id = nextID
        nextID += 1
        stateLock.unlock()

        var reqDict: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
        ]
        if let resolvedTraceID {
            reqDict["trace_id"] = resolvedTraceID
        }
        if let paramsData {
            reqDict["params"] = try JSONSerialization.jsonObject(with: paramsData)
        }

        let reqBytes = try JSONSerialization.data(withJSONObject: reqDict)
        let frame = try IPCFraming.encodeFrame(reqBytes)
        let encodeMs: Double = debugOn
            ? Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- encodeStart)
            : 0

        let call = PendingCall(
            debugOn: debugOn,
            span: span,
            encodeMs: encodeMs,
            frameBytes: frame.count,
            sentNanos: DispatchTime.now().uptimeNanoseconds,
            continuation: continuation,
            syncWait: syncWait
        )
        let key = "n:\(id)"
        stateLock.lock()
        if closed {
            stateLock.unlock()
            span.end(bytesIn: 0, bytesOut: 0, errCode: "ERR_UDS_CLOSED")
            throw IPCError.eof
        }
        pending[key] = call
        stateLock.unlock()

        do {
            try writeFrameBlocking(frame)
        } catch {
            stateLock.lock()
            pending.removeValue(forKey: key)
            stateLock.unlock()
            finishSpanWithError(call, error: error, bytesIn: 0)
            throw error
        }
        return (key, call)
    }

    private static func encodeParams<P: Encodable>(_ params: P) throws -> Data {
        try JSONEncoder().encode(params)
    }

    // MARK: - Reader Loop & Pending Dispatch

    private func readerLoop() {
        while true {
            let frame: Data
            do {
                frame = try Self.readFrameBlocking(fd: fd)
            } catch {
                failConnection(error)
                return
            }
            handleIncomingFrame(frame)
        }
    }

    private func handleIncomingFrame(_ frame: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: frame) as? [String: Any] else {
            return
        }
        // Server-initiated notification (no id / null id).
        if let method = obj["method"] as? String, obj["id"] == nil || obj["id"] is NSNull {
            if method == "events.push", let params = obj["params"] as? [String: Any] {
                let event = Self.parseEvent(params)
                if Diagnostics.isEnabled {
                    Diagnostics.recordEvent(
                        layer: "macos.uds",
                        op: "events.push",
                        traceID: event.traceID,
                        bytesIn: frame.count,
                        extra: ["event": event.event, "thread_id": event.threadID ?? ""]
                    )
                }
                broadcastEvent(event)
            }
            return
        }
        guard let idVal = obj["id"] else { return }
        let key = Self.pendingKey(forID: idVal)
        stateLock.lock()
        let call = pending.removeValue(forKey: key)
        stateLock.unlock()
        guard let call else { return }

        let rttStart = call.sentNanos
        let debugOn = call.debugOn
        let rttMs: Double = debugOn
            ? Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- rttStart)
            : 0
        let decodeStart: UInt64 = debugOn ? DispatchTime.now().uptimeNanoseconds : 0

        if let errObj = obj["error"] as? [String: Any] {
            let code = errObj["code"] as? Int ?? -32603
            let errCode = errObj["error_code"] as? String
            let msg = errObj["message"] as? String ?? "unknown rpc error"
            if debugOn {
                let decodeMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- decodeStart)
                call.span.end(
                    bytesIn: frame.count,
                    bytesOut: call.frameBytes,
                    errCode: errCode ?? "ERR_RPC_\(code)",
                    extra: ["encode_ms": call.encodeMs, "uds_rtt_ms": rttMs, "decode_ms": decodeMs]
                )
            }
            complete(call, result: .failure(IPCError.rpcError(code: code, errorCode: errCode, message: msg)))
            return
        }

        let resultData: Data
        if let result = obj["result"] {
            do {
                resultData = try JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed])
            } catch {
                if debugOn {
                    let decodeMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- decodeStart)
                    call.span.end(
                        bytesIn: frame.count,
                        bytesOut: call.frameBytes,
                        errCode: "ERR_INVALID_RESPONSE",
                        extra: ["encode_ms": call.encodeMs, "uds_rtt_ms": rttMs, "decode_ms": decodeMs]
                    )
                }
                complete(call, result: .failure(IPCError.invalidResponse("failed to re-encode result")))
                return
            }
        } else {
            resultData = Data("{}".utf8)
        }
        if debugOn {
            let decodeMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- decodeStart)
            call.span.end(
                bytesIn: frame.count,
                bytesOut: call.frameBytes,
                extra: [
                    "encode_ms": call.encodeMs,
                    "uds_rtt_ms": rttMs,
                    "decode_ms": decodeMs,
                ]
            )
        }
        complete(call, result: .success(resultData))
    }

    private func complete(_ call: PendingCall, result: Result<Data, Error>) {
        if let continuation = call.continuation {
            continuation.resume(with: result)
        } else if let syncWait = call.syncWait {
            syncWait.result = result
            syncWait.semaphore.signal()
        }
    }

    private func finishSpanWithError(_ call: PendingCall, error: Error, bytesIn: Int) {
        guard call.debugOn else { return }
        let rttMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- call.sentNanos)
        call.span.end(
            bytesIn: bytesIn,
            bytesOut: call.frameBytes,
            errCode: "ERR_UDS_IO",
            extra: ["encode_ms": call.encodeMs, "uds_rtt_ms": rttMs]
        )
    }

    private func failConnection(_ error: Error) {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let pendingSnapshot = pending
        pending.removeAll()
        let continuationSnapshot = eventContinuations
        eventContinuations.removeAll()
        stateLock.unlock()

        _ = Darwin.shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)

        for (_, call) in pendingSnapshot {
            finishSpanWithError(call, error: error, bytesIn: 0)
            complete(call, result: .failure(IPCError.eof))
        }
        for (_, continuation) in continuationSnapshot {
            continuation.finish()
        }
    }

    private static func pendingKey(forID idVal: Any) -> String {
        if let n = idVal as? NSNumber {
            return "n:\(n.int64Value)"
        }
        if let s = idVal as? String {
            if let n = Int64(s) {
                return "n:\(n)"
            }
            return "s:\(s)"
        }
        return "s:\(String(describing: idVal))"
    }

    private static func parseEvent(_ params: [String: Any]) -> DaemonEvent {
        let event = params["event"] as? String ?? ""
        let threadID = params["thread_id"] as? String
        let traceID = params["trace_id"] as? String
        let tsMs: Int64 = (params["ts_ms"] as? NSNumber)?.int64Value ?? 0
        let seq = (params["seq"] as? NSNumber)?.uint64Value
        var dataBytes: Data?
        if let d = params["data"], !(d is NSNull) {
            dataBytes = try? JSONSerialization.data(withJSONObject: d, options: [.fragmentsAllowed])
        }
        return DaemonEvent(event: event, threadID: threadID, traceID: traceID, tsMs: tsMs, seq: seq, data: dataBytes)
    }

    private static func readFrameBlocking(fd: Int32) throws -> Data {
        let hdr = try readExact(fd: fd, count: 4)
        let length = try IPCFraming.decodeFrameLength(hdr)
        return try readExact(fd: fd, count: Int(length))
    }

    private func writeFrameBlocking(_ frame: Data) throws {
        writerLock.lock()
        defer { writerLock.unlock() }
        try frame.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < frame.count {
                let n = Darwin.write(fd, base.advanced(by: sent), frame.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw IPCError.syscallFailed("write", errno)
                }
                if n == 0 {
                    throw IPCError.eof
                }
                sent += n
            }
        }
    }

    private static func readExact(fd: Int32, count: Int) throws -> Data {
        var buf = Data(count: count)
        try buf.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < count {
                let n = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw IPCError.syscallFailed("read", errno)
                }
                if n == 0 {
                    throw IPCError.eof
                }
                offset += n
            }
        }
        return buf
    }
    // MARK: - Phase C: Skill pinning & SSH remote MCP bridge RPCs

    public func skillStatus(workspacePath: String) async throws -> SkillLockStateResponse {
        struct Params: Encodable {
            let workspace_path: String
        }
        return try await call(
            method: "skill.status",
            params: Params(workspace_path: workspacePath),
            as: SkillLockStateResponse.self
        )
    }

    public func skillLock(
        workspacePath: String,
        skillsDir: String = "",
        lockPath: String = ""
    ) async throws -> SkillLockWriteResponse {
        struct Params: Encodable {
            let workspace_path: String
            let skills_dir: String?
            let lock_path: String?
        }
        return try await call(
            method: "skill.lock",
            params: Params(
                workspace_path: workspacePath,
                skills_dir: skillsDir.isEmpty ? nil : skillsDir,
                lock_path: lockPath.isEmpty ? nil : lockPath
            ),
            as: SkillLockWriteResponse.self
        )
    }

    public func skillVerify(workspacePath: String) async throws -> SkillLockStateResponse {
        struct Params: Encodable {
            let workspace_path: String
        }
        return try await call(
            method: "skill.verify",
            params: Params(workspace_path: workspacePath),
            as: SkillLockStateResponse.self
        )
    }

    public func sshCall(
        host: String,
        port: Int? = nil,
        identityFile: String = "",
        remoteBinary: String = "",
        tokenEnv: String = "",
        leaseToken: String,
        threadID: String = "",
        method: String,
        params: JSONValue? = nil,
        riskLevel: String = "",
        approvalTTLSeconds: Int? = nil
    ) async throws -> SSHBridgeCallResponse {
        struct Params: Encodable {
            let host: String
            let port: Int?
            let identity_file: String?
            let remote_binary: String?
            let token_env: String?
            let lease_token: String
            let thread_id: String?
            let method: String
            let params: JSONValue?
            let risk_level: String?
            let approval_ttl_seconds: Int?
        }
        return try await call(
            method: "ssh.call",
            params: Params(
                host: host,
                port: port,
                identity_file: identityFile.isEmpty ? nil : identityFile,
                remote_binary: remoteBinary.isEmpty ? nil : remoteBinary,
                token_env: tokenEnv.isEmpty ? nil : tokenEnv,
                lease_token: leaseToken,
                thread_id: threadID.isEmpty ? nil : threadID,
                method: method,
                params: params,
                risk_level: riskLevel.isEmpty ? nil : riskLevel,
                approval_ttl_seconds: approvalTTLSeconds
            ),
            as: SSHBridgeCallResponse.self
        )
    }

}

private final class SyncWait: @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<Data, Error>?
}

private final class PendingCall: @unchecked Sendable {
    let debugOn: Bool
    let span: Diagnostics.SpanHandle
    let encodeMs: Double
    let frameBytes: Int
    let sentNanos: UInt64
    let continuation: CheckedContinuation<Data, Error>?
    let syncWait: SyncWait?

    init(
        debugOn: Bool,
        span: Diagnostics.SpanHandle,
        encodeMs: Double,
        frameBytes: Int,
        sentNanos: UInt64,
        continuation: CheckedContinuation<Data, Error>?,
        syncWait: SyncWait?
    ) {
        self.debugOn = debugOn
        self.span = span
        self.encodeMs = encodeMs
        self.frameBytes = frameBytes
        self.sentNanos = sentNanos
        self.continuation = continuation
        self.syncWait = syncWait
    }
}

private struct SettingSetParams<V: Encodable & Sendable>: Encodable, Sendable {
    let key: String
    let value: V
}

private struct SettingSetResp: Decodable, Sendable {
    let ok: Bool
}

private struct SettingGetResp<V: Decodable & Sendable>: Decodable, Sendable {
    let found: Bool
    let value: V?
}
