import Foundation

public struct RuntimePaths: Sendable, Equatable {
    public let dataDir: URL
    public let runDir: URL
    public let socketPath: String
    public let bootTokenPath: String
    public let lockPath: String
    public let sessionScope: String
    /// True when the caller supplied an explicit data-dir override (ONEAGENT_DATA_DIR,
    /// --data-dir, or screenshot/test isolation) that must be forwarded to the daemon.
    public let explicitDataDirOverride: Bool

    public init(dataDir: URL, sessionScope: String = "", explicitDataDirOverride: Bool = true) {
        self.dataDir = dataDir
        self.runDir = dataDir.appendingPathComponent("run", isDirectory: true)
        self.socketPath = self.runDir.appendingPathComponent("oneagentd.sock").path
        self.bootTokenPath = self.runDir.appendingPathComponent("ipc_boot_token").path
        self.lockPath = self.runDir.appendingPathComponent("oneagentd.lock").path
        self.sessionScope = sessionScope
        self.explicitDataDirOverride = explicitDataDirOverride
    }

    /// Resolves session-scoped default paths matching Go `platform.DefaultRuntimePaths`.
    /// An explicit `ONEAGENT_DATA_DIR` stays self-contained with no session nesting.
    public static func defaultMacOSPaths(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        auditSessionID: Int32? = nil
    ) -> RuntimePaths {
        if let override = environment["ONEAGENT_DATA_DIR"], !override.isEmpty {
            return RuntimePaths(
                dataDir: URL(fileURLWithPath: override, isDirectory: true),
                explicitDataDirOverride: true
            )
        }
        let appSupport = legacyDataDir(environment: environment)
        let scope = sessionScopeKey(environment: environment, auditSessionID: auditSessionID)
        let root = scope.isEmpty
            ? appSupport
            : appSupport
                .appendingPathComponent("sessions", isDirectory: true)
                .appendingPathComponent(scope, isDirectory: true)
        return RuntimePaths(
            dataDir: root,
            sessionScope: scope,
            explicitDataDirOverride: false
        )
    }

    /// Legacy per-user default data directory (before per-login-session scoping).
    public static func legacyDataDir(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let home: URL
        if let homePath = environment["HOME"], !homePath.isEmpty {
            home = URL(fileURLWithPath: homePath, isDirectory: true)
        } else {
            home = FileManager.default.homeDirectoryForCurrentUser
        }
        return home
            .appendingPathComponent("Library/Application Support/OneAgent", isDirectory: true)
    }

    /// Mirrors Go `platform.SessionScopeKey` / C++ / C# byte-wise sanitization.
    public static func sessionScopeKey(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        auditSessionID: Int32? = nil
    ) -> String {
        if let raw = environment["ONEAGENT_SESSION_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let key = sanitizedSessionKey("custom-" + raw), !key.isEmpty {
            return key
        }
        let asid = auditSessionID ?? currentAuditSessionID()
        if asid > 0, let key = sanitizedSessionKey("asid-\(asid)"), !key.isEmpty {
            return key
        }
        if let raw = environment["SECURITYSESSIONID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let key = sanitizedSessionKey("sec-" + raw), !key.isEmpty {
            return key
        }
        return ""
    }

    private static func currentAuditSessionID() -> Int32 {
        var info = auditinfo_addr()
        let rc = withUnsafeMutablePointer(to: &info) { pointer in
            getaudit_addr(pointer, Int32(MemoryLayout<auditinfo_addr>.size))
        }
        return rc == 0 ? info.ai_asid : 0
    }

    private static func sanitizedSessionKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        var bytes: [UInt8] = []
        for byte in trimmed.utf8 {
            if bytes.count >= 64 { break }
            let allowed = (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
                || byte == 46 || byte == 95 || byte == 45
            bytes.append(allowed ? byte : 45)
        }
        if bytes.isEmpty { return nil }
        let key = String(decoding: bytes, as: UTF8.self)
        if key == "." || key == ".." { return nil }
        return key
    }
}

/// Locates, launches, supervises (with crash auto-restart), and gracefully shuts down `oneagent daemon`.
public final class DaemonLauncher: @unchecked Sendable {
    public let paths: RuntimePaths
    public let autoRestart: Bool
    public let debugEnabled: Bool
    private let explicitBinaryPath: String?
    private let lock = NSLock()
    private var childProcess: Process?
    private var activeClient: UDSIPCClient?
    private var stopping = false
    private var restartCount = 0
    private let maxAutoRestarts = 3
    private var stderrLogHandle: FileHandle?

    public init(
        paths: RuntimePaths = .defaultMacOSPaths(),
        daemonBinaryPath: String? = nil,
        autoRestart: Bool = true,
        debugEnabled: Bool = false
    ) {
        self.paths = paths
        self.explicitBinaryPath = daemonBinaryPath
        self.autoRestart = autoRestart
        self.debugEnabled = debugEnabled
    }

    /// PID of the supervised child `oneagent daemon` process if currently running.
    public var daemonPID: pid_t? {
        lock.withLock {
            guard let proc = childProcess, proc.isRunning else { return nil }
            return proc.processIdentifier
        }
    }

    deinit {
        stop()
    }

    /// Resolves `oneagent` binary across explicit override, `ONEAGENT_BIN`,
    /// bundled `Contents/Helpers/oneagent`, `Contents/Resources/bin/oneagent`, and repo `bin/darwin/oneagent`.
    public func resolveDaemonBinary() -> URL? {
        let fm = FileManager.default
        if let explicitBinaryPath, fm.isExecutableFile(atPath: explicitBinaryPath) {
            return URL(fileURLWithPath: explicitBinaryPath)
        }
        if let envBin = ProcessInfo.processInfo.environment["ONEAGENT_BIN"], fm.isExecutableFile(atPath: envBin) {
            return URL(fileURLWithPath: envBin)
        }

        // Bundled .app helpers (v3.1 primary layout: Contents/Helpers/oneagent)
        let helpersBin = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/oneagent")
        if fm.isExecutableFile(atPath: helpersBin.path) {
            return helpersBin
        }
        if let resURL = Bundle.main.resourceURL {
            let bundled = resURL.appendingPathComponent("bin/oneagent")
            if fm.isExecutableFile(atPath: bundled.path) {
                return bundled
            }
        }

        // Development checkout discovery walking up from CWD and source file path.
        // Supports both the Makefile layout (`bin/darwin/<arch>/oneagent`) and the
        // legacy flat layout (`bin/darwin/oneagent`).
        #if arch(arm64)
        let preferredArch = "arm64"
        #else
        let preferredArch = "x86_64"
        #endif
        let devCandidates = [
            "bin/darwin/\(preferredArch)/oneagent",
            "bin/darwin/arm64/oneagent",
            "bin/darwin/x86_64/oneagent",
            "bin/darwin/oneagent",
        ]
        let roots = [
            URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true),
            URL(fileURLWithPath: #filePath).deletingLastPathComponent(),
        ]
        for start in roots {
            var cur = start.standardizedFileURL
            for _ in 0 ..< 6 {
                for rel in devCandidates {
                    let candidate = cur.appendingPathComponent(rel)
                    if fm.isExecutableFile(atPath: candidate.path) {
                        return candidate
                    }
                }
                let parent = cur.deletingLastPathComponent()
                if parent.path == cur.path { break }
                cur = parent
            }
        }
        return nil
    }

    /// Connects to an existing daemon or launches a supervised `oneagent daemon`, verifying `0600` boot token
    /// and completing `auth.hello` + `daemon.status`.
    public func ensureRunning(timeoutSeconds: TimeInterval = 5.0) throws -> DaemonStatus {
        let span = Diagnostics.beginSpan(layer: "macos.launcher", op: "daemon.ensure_running")
        lock.lock()
        stopping = false
        lock.unlock()

        if let existing = try? connectExisting() {
            do {
                let raw = try existing.callRawSync(method: "daemon.status", traceID: span.active ? span.traceID : nil)
                let status = try JSONDecoder().decode(DaemonStatus.self, from: raw)
                lock.lock()
                self.activeClient = existing
                lock.unlock()
                span.end(extra: ["reused": true])
                return status
            } catch {
                existing.close()
            }
        }

        do {
            try spawnDaemonProcess()
        } catch {
            span.end(errCode: "ERR_DAEMON_SPAWN")
            throw error
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let connected = try? connectExisting() {
                do {
                    let raw = try connected.callRawSync(method: "daemon.status", traceID: span.active ? span.traceID : nil)
                    let status = try JSONDecoder().decode(DaemonStatus.self, from: raw)
                    lock.lock()
                    self.activeClient = connected
                    lock.unlock()
                    span.end(extra: ["reused": false, "daemon_pid": Int(daemonPID ?? 0)])
                    return status
                } catch {
                    connected.close()
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        span.end(errCode: "ERR_DAEMON_TIMEOUT")
        throw IPCError.daemonReadyTimeout(paths.socketPath)
    }

    public func readVerifiedBootToken() throws -> String {
        let attrs = try FileManager.default.attributesOfItem(atPath: paths.bootTokenPath)
        if let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value {
            let masked = perms & 0o777
            if masked != 0o600 {
                throw IPCError.insecureBootTokenPermissions(masked)
            }
        }
        let raw = try String(contentsOfFile: paths.bootTokenPath, encoding: .utf8)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw IPCError.invalidResponse("empty ipc_boot_token")
        }
        return trimmed
    }

    public func connectExisting() throws -> UDSIPCClient {
        let token = try readVerifiedBootToken()
        return try UDSIPCClient(socketPath: paths.socketPath, bootToken: token)
    }

    public func client() throws -> UDSIPCClient {
        lock.lock()
        if let c = activeClient {
            lock.unlock()
            return c
        }
        lock.unlock()
        let fresh = try connectExisting()
        lock.lock()
        activeClient = fresh
        lock.unlock()
        return fresh
    }

    private func openDaemonStderrLog() -> FileHandle? {
        let fm = FileManager.default
        let logsDir = paths.dataDir.appendingPathComponent("logs", isDirectory: true)
        do {
            try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
            let logURL = logsDir.appendingPathComponent("daemon-stderr.log")
            if !fm.fileExists(atPath: logURL.path) {
                fm.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: logURL)
            _ = try handle.seekToEnd()
            return handle
        } catch {
            return nil
        }
    }

    private func spawnDaemonProcess() throws {
        guard let binURL = resolveDaemonBinary() else {
            throw IPCError.daemonBinaryNotFound
        }
        try FileManager.default.createDirectory(at: paths.dataDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = binURL
        let forwardDebug = debugEnabled || Diagnostics.isEnabled || Diagnostics.envEnabled()
        proc.arguments = forwardDebug ? ["daemon", "--debug"] : ["daemon"]
        var env = ProcessInfo.processInfo.environment
        if paths.explicitDataDirOverride {
            env["ONEAGENT_DATA_DIR"] = paths.dataDir.path
        } else {
            // Let the daemon resolve the same session-scoped default path itself so
            // daemon.status / diagnostics report the real session scope.
            env.removeValue(forKey: "ONEAGENT_DATA_DIR")
        }
        if forwardDebug {
            env["ONEAGENT_DEBUG"] = "1"
        }
        proc.environment = env
        let errHandle = openDaemonStderrLog()
        lock.lock()
        let previousHandle = self.stderrLogHandle
        self.stderrLogHandle = errHandle
        lock.unlock()
        try? previousHandle?.close()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errHandle ?? FileHandle.nullDevice

        proc.terminationHandler = { [weak self] terminated in
            guard let self else { return }
            self.handleUnexpectedTermination(exitStatus: terminated.terminationStatus)
        }

        try proc.run()

        lock.lock()
        self.childProcess = proc
        lock.unlock()
    }

    private func closeStderrLogIfIdle() {
        lock.lock()
        let handle = self.stderrLogHandle
        self.stderrLogHandle = nil
        lock.unlock()
        try? handle?.close()
    }

    private func handleUnexpectedTermination(exitStatus: Int32) {
        lock.lock()
        let shouldRestart = autoRestart && !stopping && exitStatus != 0 && restartCount < maxAutoRestarts
        if shouldRestart {
            restartCount += 1
        }
        let oldClient = activeClient
        activeClient = nil
        childProcess = nil
        lock.unlock()

        oldClient?.close()
        if shouldRestart {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) { [weak self] in
                _ = try? self?.spawnDaemonProcess()
            }
        } else {
            closeStderrLogIfIdle()
        }
    }

    /// Gracefully disconnects, and requests `daemon.shutdown` only when this instance
    /// spawned the daemon (owner) or the user explicitly chose "Quit Completely".
    public func stop(forceShutdown: Bool = false) {
        lock.lock()
        stopping = true
        let ipc = activeClient
        let proc = childProcess
        activeClient = nil
        childProcess = nil
        lock.unlock()

        let shouldShutdown = forceShutdown || proc != nil
        if shouldShutdown {
            if let ipc {
                _ = try? ipc.callRawSync(method: "daemon.shutdown")
                ipc.close()
            } else if let fallback = try? connectExisting() {
                _ = try? fallback.callRawSync(method: "daemon.shutdown")
                fallback.close()
            }
        } else {
            ipc?.close()
        }

        if let proc, proc.isRunning {
            let deadline = Date().addingTimeInterval(2.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                proc.terminate()
            }
        }
        closeStderrLogIfIdle()
    }
}
