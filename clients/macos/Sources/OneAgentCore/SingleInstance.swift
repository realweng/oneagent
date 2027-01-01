import Darwin
import Foundation

/// User-session single-instance guard backed by an exclusive `flock(2)` lock file.
/// Returns `nil` from `init` when another process already holds the lock.
public final class SingleInstanceGuard: @unchecked Sendable {
    /// Distributed notification posted by a duplicate launch to activate the existing window.
    public static let distributedActivationName = "ai.oneagent.client.activate"
    public static let activationNotificationName = Notification.Name(distributedActivationName)

    public let lockURL: URL
    private var fileDescriptor: Int32

    public init?(lockURL: URL) {
        self.lockURL = lockURL
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: lockURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            return nil
        }
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return nil
        }
        _ = ftruncate(fd, 0)
        let line = "\(getpid())\n"
        _ = line.withCString { ptr in
            write(fd, ptr, strlen(ptr))
        }
        self.fileDescriptor = fd
    }

    public func release() {
        guard fileDescriptor >= 0 else { return }
        _ = flock(fileDescriptor, LOCK_UN)
        close(fileDescriptor)
        fileDescriptor = -1
    }

    deinit {
        release()
    }
}
