import Foundation
import ServiceManagement

/// Availability of the main app's login-item registration as reported by `SMAppService`.
public enum LoginItemStatus: String, Equatable, Sendable {
    case enabled
    case requiresApproval
    case notRegistered
    case notFound
    case unavailable
}

public protocol LoginItemManaging: Sendable {
    func currentStatus() -> LoginItemStatus
    func setEnabled(_ enabled: Bool) throws
}

/// Native macOS 15+ login-item manager backed by `SMAppService.mainApp`.
/// Registration records the main app bundle; macOS may require the user to approve
/// the item under System Settings > General > Login Items (`.requiresApproval`).
public struct SystemLoginItemManager: LoginItemManaging {
    public init() {}

    public func currentStatus() -> LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered:
            return .notRegistered
        case .notFound:
            return .notFound
        @unknown default:
            return .unavailable
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            if service.status == .enabled {
                return
            }
            try service.register()
        } else {
            if service.status == .notRegistered {
                return
            }
            try service.unregister()
        }
    }
}
