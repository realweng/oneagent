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
