import Foundation
import Security

/// Errors surfaced by `SecretStore`. Error descriptions never contain secret values.
public enum SecretStoreError: Error, Equatable, LocalizedError, Sendable {
    case secretMissing(String)
    case invalidEnvName(String)
    case invalidAccount(String)
    case emptyValue(String)
    case containsNUL(String)
    case valueTooLarge(String)
    case keychainFailure(OSStatus)
    case encodingFailed

    /// Locale-independent error code aligned with the Go core's transport error codes.
    public var errorCode: String {
        switch self {
        case .secretMissing:
            return "ERR_SECRET_MISSING"
        case .invalidEnvName, .invalidAccount, .emptyValue, .containsNUL, .valueTooLarge:
            return "ERR_INVALID_PARAMS"
        case .keychainFailure, .encodingFailed:
            return "ERR_INTERNAL"
        }
    }

    public var errorDescription: String? {
        switch self {
        case let .secretMissing(name):
            return "Secret missing from macOS Keychain for \(name)"
        case let .invalidEnvName(name):
            return "Invalid secret environment variable name \(name)"
        case let .invalidAccount(account):
            return "Invalid credential account key \(account)"
        case let .emptyValue(name):
            return "Secret value for \(name) must not be empty"
        case let .containsNUL(name):
            return "Secret value for \(name) must not contain a NUL byte"
        case let .valueTooLarge(name):
            return "Secret value for \(name) exceeds the 64 KiB limit"
        case let .keychainFailure(status):
            return "macOS Keychain operation failed (OSStatus \(status))"
        case .encodingFailed:
            return "Failed to encode secret value as UTF-8"
        }
    }
}

/// Injectable Keychain persistence backend used by `SecretStore`.
public protocol SecretBackend: Sendable {
    func read(service: String, account: String) throws -> String?
    func write(service: String, account: String, value: String) throws
    func remove(service: String, account: String) throws
}

/// Production backend backed by macOS `Security.framework` Generic Password Keychain items.
public struct SecurityKeychainBackend: SecretBackend, Sendable {
    public init() {}

    public func read(service: String, account: String) throws -> String? {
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
            return nil
        }
        guard status == errSecSuccess, let data = item as? Data else {
            throw SecretStoreError.keychainFailure(status)
        }
        guard let value = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.encodingFailed
        }
        return value
    }

    public func write(service: String, account: String, value: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw SecretStoreError.encodingFailed
        }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(
                baseQuery as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
            guard updateStatus == errSecSuccess else {
                throw SecretStoreError.keychainFailure(updateStatus)
            }
            return
        }
        guard addStatus == errSecSuccess else {
            throw SecretStoreError.keychainFailure(addStatus)
        }
    }

    public func remove(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.keychainFailure(status)
        }
    }
}

/// Native macOS SecretStore for driver-subprocess secrets and remote credentials.
/// Values live exclusively in Keychain; they are never written to `control.db`,
/// plaintext configuration, UserDefaults, diagnostics logs, or error messages.
public struct SecretStore: Sendable {
    public static let defaultService = "ai.oneagent.client.secrets"
    public static let sshLeaseTokenAccount = "ssh.lease_token"
    public static let maxSecretBytes = 64 * 1024
    public static let maxEnvSecretEntries = 32

    public let service: String
    private let backend: any SecretBackend

    public init(
        service: String = SecretStore.defaultService,
        backend: any SecretBackend = SecurityKeychainBackend()
    ) {
        self.service = service
        self.backend = backend
    }

    // MARK: - Validation (no secret values in errors)

    public static func isValidEnvName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 64, !name.hasPrefix("ONEAGENT_") else {
            return false
        }
        return isValidIdentifier(name)
    }

    public static func isValidAccountKey(_ account: String) -> Bool {
        guard !account.isEmpty, account.utf8.count <= 64, !account.contains("..") else {
            return false
        }
        let bytes = Array(account.utf8)
        guard let first = bytes.first, isAlpha(first) || first == 95 else { return false }
        return bytes.allSatisfy { isAlpha($0) || ($0 >= 48 && $0 <= 57) || $0 == 95 || $0 == 46 || $0 == 45 }
    }

    private static func isValidIdentifier(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard let first = bytes.first, isAlpha(first) || first == 95 else { return false }
        return bytes.allSatisfy { isAlpha($0) || ($0 >= 48 && $0 <= 57) || $0 == 95 }
    }

    private static func isAlpha(_ b: UInt8) -> Bool {
        (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
    }

    private func validateValue(_ value: String, name: String) throws {
        if value.isEmpty {
            throw SecretStoreError.emptyValue(name)
        }
        if value.utf8.count > Self.maxSecretBytes {
            throw SecretStoreError.valueTooLarge(name)
        }
        if value.utf8.contains(0) {
            throw SecretStoreError.containsNUL(name)
        }
    }

    // MARK: - Driver environment secrets

    /// Stores an environment variable secret in Keychain. The env name is validated and
    /// `ONEAGENT_*` names are rejected so callers cannot override daemon-controlled env.
    public func storeEnvSecret(envName: String, value: String) throws {
        guard Self.isValidEnvName(envName) else {
            throw SecretStoreError.invalidEnvName(envName)
        }
        try validateValue(value, name: envName)
        try backend.write(service: service, account: envName, value: value)
    }

    public func loadEnvSecret(envName: String) throws -> String {
        guard Self.isValidEnvName(envName) else {
            throw SecretStoreError.invalidEnvName(envName)
        }
        guard let value = try backend.read(service: service, account: envName) else {
            throw SecretStoreError.secretMissing(envName)
        }
        return value
    }

    public func deleteEnvSecret(envName: String) throws {
        guard Self.isValidEnvName(envName) else {
            throw SecretStoreError.invalidEnvName(envName)
        }
        try backend.remove(service: service, account: envName)
    }

    /// Throwing presence check: returns true/false for definitive Keychain results and
    /// rethrows backend failures so callers never confuse a locked/unreadable Keychain with absence.
    public func envSecretExists(envName: String) throws -> Bool {
        guard Self.isValidEnvName(envName) else {
            throw SecretStoreError.invalidEnvName(envName)
        }
        return try backend.read(service: service, account: envName) != nil
    }

    public func hasEnvSecret(envName: String) -> Bool {
        (try? envSecretExists(envName: envName)) ?? false
    }

    /// Loads the requested env-name secrets on demand (e.g. immediately before spawning a driver).
    /// Fails closed with `secretMissing` when any configured secret is absent from Keychain.
    public func secretEnv(for envNames: [String]) throws -> [String: String] {
        var unique: [String] = []
        var seen = Set<String>()
        for raw in envNames {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty || seen.contains(name) { continue }
            seen.insert(name)
            unique.append(name)
        }
        unique.sort()
        var out: [String: String] = [:]
        for name in unique {
            out[name] = try loadEnvSecret(envName: name)
        }
        return out
    }

    // MARK: - Named credentials (e.g. SSH MCP lease token)

    public func storeCredential(account: String, value: String) throws {
        guard Self.isValidAccountKey(account) else {
            throw SecretStoreError.invalidAccount(account)
        }
        try validateValue(value, name: account)
        try backend.write(service: service, account: account, value: value)
    }

    public func loadCredential(account: String) throws -> String {
        guard Self.isValidAccountKey(account) else {
            throw SecretStoreError.invalidAccount(account)
        }
        guard let value = try backend.read(service: service, account: account) else {
            throw SecretStoreError.secretMissing(account)
        }
        return value
    }

    public func deleteCredential(account: String) throws {
        guard Self.isValidAccountKey(account) else {
            throw SecretStoreError.invalidAccount(account)
        }
        try backend.remove(service: service, account: account)
    }

    /// Throwing presence check for named credentials (see `envSecretExists`).
    public func credentialExists(account: String) throws -> Bool {
        guard Self.isValidAccountKey(account) else {
            throw SecretStoreError.invalidAccount(account)
        }
        return try backend.read(service: service, account: account) != nil
    }

    public func hasCredential(account: String) -> Bool {
        (try? credentialExists(account: account)) ?? false
    }
}
