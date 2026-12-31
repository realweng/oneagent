import Foundation
import LocalAuthentication
import Security
import UserNotifications

// MARK: - 1. LocalAuthentication (Touch ID / macOS Password for High-Risk Approvals)

public enum BiometricAuthError: Error, LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case denied(String)

    public var errorDescription: String? {
        switch self {
        case let .unavailable(msg): return "Local authentication unavailable: \(msg)"
        case let .denied(msg): return "Local authentication denied: \(msg)"
        }
    }
}

public protocol BiometricAuthProvider: Sendable {
    func authenticateForApproval(reason: String) async throws
}

/// Production macOS Touch ID / device-owner password authenticator via `LocalAuthentication`.
public struct LocalAuthenticationProvider: BiometricAuthProvider {
    public init() {}

    public func authenticateForApproval(reason: String) async throws {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            throw BiometricAuthError.unavailable(authError?.localizedDescription ?? "policy cannot be evaluated")
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            if !ok {
                throw BiometricAuthError.denied("authentication returned false")
            }
        } catch let err as BiometricAuthError {
            throw err
        } catch {
            throw BiometricAuthError.denied(error.localizedDescription)
        }
    }
}

/// Deterministic mock authenticator for unit testing high-risk approval flows.
public final class MockBiometricAuthProvider: BiometricAuthProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var shouldSucceed: Bool
    private var failureError: BiometricAuthError
    public private(set) var recordedReasons: [String] = []

    public init(shouldSucceed: Bool = true, failureError: BiometricAuthError = .denied("user cancelled Touch ID")) {
        self.shouldSucceed = shouldSucceed
        self.failureError = failureError
    }

    public func authenticateForApproval(reason: String) async throws {
        let (ok, err) = lock.withLock { () -> (Bool, BiometricAuthError) in
            recordedReasons.append(reason)
            return (shouldSucceed, failureError)
        }
        if !ok {
            throw err
        }
    }
}

// MARK: - 2. KeychainStore (Security.framework)

public enum KeychainError: Error, LocalizedError, Equatable, Sendable {
    case itemNotFound
    case unexpectedStatus(OSStatus)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .itemNotFound: return "Keychain item not found"
        case let .unexpectedStatus(s): return "Security.framework OSStatus \(s)"
        case .encodingFailed: return "Failed to encode/decode Keychain UTF-8 data"
        }
    }
}

/// Thin wrapper around macOS `Security.framework` Generic Password Keychain items.
public struct KeychainStore: Sendable {
    public let service: String

    public init(service: String = "ai.oneagent.client") {
        self.service = service
    }

    public func save(account: String, secret: String) throws {
        guard let data = secret.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(
                baseQuery as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
            guard updateStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(updateStatus)
            }
            return
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public func load(account: String) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            throw KeychainError.itemNotFound
        }
        guard status == errSecSuccess, let data = item as? Data, let str = String(data: data, encoding: .utf8) else {
            throw KeychainError.unexpectedStatus(status)
        }
        return str
    }

    public func delete(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}

// MARK: - 3. UserNotifications (Localized Approval Arrival Notifications)

public struct ApprovalNotificationPayload: Equatable, Sendable {
    public let approvalID: String
    public let threadID: String
    public let title: String
    public let body: String

    public init(approvalID: String, threadID: String, title: String, body: String) {
        self.approvalID = approvalID
        self.threadID = threadID
        self.title = title
        self.body = body
    }
}

public protocol ApprovalNotificationDispatcher: Sendable {
    func requestAuthorizationIfNeeded() async -> Bool
    func notifyApprovalArrival(_ record: ApprovalRecord, localeIdentifier: String?) async throws
}

public final class MacOSNotificationDispatcher: ApprovalNotificationDispatcher, @unchecked Sendable {
    public init() {}

    private var hasValidAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public func requestAuthorizationIfNeeded() async -> Bool {
        guard hasValidAppBundle else { return false }
        let center = UNUserNotificationCenter.current()
        return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    public func notifyApprovalArrival(_ record: ApprovalRecord, localeIdentifier: String? = nil) async throws {
        guard hasValidAppBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = OneAgentL10n.string("notification.approval_title", localeIdentifier: localeIdentifier)
        let actionDetail = record.command?.isEmpty == false
            ? record.command!
            : (record.targetPath?.isEmpty == false ? record.targetPath! : record.toolName)
        let prefix = OneAgentL10n.string("notification.approval_body", localeIdentifier: localeIdentifier)
        content.body = "\(prefix) [\(record.riskLevel.uppercased())] \(actionDetail)"
        content.sound = .default
        content.userInfo = [
            "approval_id": record.id,
            "thread_id": record.threadID,
        ]
        let req = UNNotificationRequest(
            identifier: "oneagent.approval.\(record.id)",
            content: content,
            trigger: nil
        )
        try await UNUserNotificationCenter.current().add(req)
    }
}

/// Coordinates high-risk approval confirmation: enforces Touch ID / password before allowing high-risk gates.
public struct ApprovalGateCoordinator: Sendable {
    public let authProvider: BiometricAuthProvider
    public let notifier: ApprovalNotificationDispatcher?

    public init(authProvider: BiometricAuthProvider, notifier: ApprovalNotificationDispatcher? = nil) {
        self.authProvider = authProvider
        self.notifier = notifier
    }

    public func resolveWithGuard(
        client: UDSIPCClient,
        record: ApprovalRecord,
        allow: Bool,
        reason: String = "",
        localeIdentifier: String? = nil
    ) async throws -> ApprovalRecord {
        if allow && record.riskLevel.lowercased() == "high" {
            let promptTitle = OneAgentL10n.string("notification.approval_title", localeIdentifier: localeIdentifier)
            let detail = record.command ?? record.targetPath ?? record.toolName
            try await authProvider.authenticateForApproval(reason: "\(promptTitle): \(detail)")
        }
        return try await client.resolveApproval(
            approvalID: record.id,
            allow: allow,
            actor: allow && record.riskLevel.lowercased() == "high" ? "macos-touchid" : "macos-native",
            reason: reason
        )
    }
}
