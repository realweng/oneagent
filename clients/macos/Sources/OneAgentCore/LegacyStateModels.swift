import Foundation

/// Exact read-only Codable schema mirrored from legacy `app/Sources/OneAgent/Models.swift`
/// for non-destructive CUJ 4 migration from `UserDefaults.standard["oneagent.local-state.v1"]`.
public struct LegacyAgentProfile: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var command: String
    public var arguments: [String]
    public var enabled: Bool
    public var isCustom: Bool

    public init(id: UUID = UUID(), name: String, command: String, arguments: [String] = [], enabled: Bool = true, isCustom: Bool = false) {
        self.id = id
        self.name = name
        self.command = command
        self.arguments = arguments
        self.enabled = enabled
        self.isCustom = isCustom
    }
}

public struct LegacyMCPServer: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var command: String
    public var arguments: [String]
    public var enabled: Bool

    public init(id: UUID = UUID(), name: String, command: String, arguments: [String] = [], enabled: Bool = true) {
        self.id = id
        self.name = name
        self.command = command
        self.arguments = arguments
        self.enabled = enabled
    }
}

public struct LegacyChatMessage: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
        case system
    }

    public var id: UUID
    public var role: Role
    public var text: String
    public var createdAt: Date

    public init(id: UUID = UUID(), role: Role, text: String, createdAt: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
    }
}

public struct LegacyConversation: Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var agentID: UUID?
    public var acpSessionID: String?
    public var workspacePath: String
    public var messages: [LegacyChatMessage]
    public var isArchived: Bool
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "新会话",
        agentID: UUID? = nil,
        acpSessionID: String? = nil,
        workspacePath: String = "",
        messages: [LegacyChatMessage] = [],
        isArchived: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.agentID = agentID
        self.acpSessionID = acpSessionID
        self.workspacePath = workspacePath
        self.messages = messages
        self.isArchived = isArchived
        self.updatedAt = updatedAt
    }
}

public struct LegacyLocalState: Codable, Equatable, Sendable {
    public var agents: [LegacyAgentProfile]
    public var servers: [LegacyMCPServer]
    public var conversations: [LegacyConversation]
    public var selectedAgentID: UUID?
    public var workspacePath: String
    public var appearance: String
    public var permissionMode: String
    public var showDetailedLogs: Bool
    public var showHooks: Bool
    public var showContextNotice: Bool
    public var recommendNextPrompt: Bool
    public var menuBarEnabled: Bool
    public var keepAwake: Bool
    public var autoTitle: Bool
    public var searchEngine: String
    public var readingWidth: String

    public init(
        agents: [LegacyAgentProfile],
        servers: [LegacyMCPServer],
        conversations: [LegacyConversation],
        selectedAgentID: UUID?,
        workspacePath: String,
        appearance: String = "自动",
        permissionMode: String = "询问",
        showDetailedLogs: Bool = false,
        showHooks: Bool = false,
        showContextNotice: Bool = true,
        recommendNextPrompt: Bool = false,
        menuBarEnabled: Bool = true,
        keepAwake: Bool = false,
        autoTitle: Bool = true,
        searchEngine: String = "duckduckgo",
        readingWidth: String = "标准"
    ) {
        self.agents = agents
        self.servers = servers
        self.conversations = conversations
        self.selectedAgentID = selectedAgentID
        self.workspacePath = workspacePath
        self.appearance = appearance
        self.permissionMode = permissionMode
        self.showDetailedLogs = showDetailedLogs
        self.showHooks = showHooks
        self.showContextNotice = showContextNotice
        self.recommendNextPrompt = recommendNextPrompt
        self.menuBarEnabled = menuBarEnabled
        self.keepAwake = keepAwake
        self.autoTitle = autoTitle
        self.searchEngine = searchEngine
        self.readingWidth = readingWidth
    }
}
