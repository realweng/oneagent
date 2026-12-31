import Darwin
import Foundation

public struct RuntimePaths: Sendable {
    public let dataDir: URL
    public let runDir: URL
    public let socketPath: String
    public let bootTokenPath: String
    public let lockPath: String

    public init(dataDir: URL) {
        self.dataDir = dataDir
        self.runDir = dataDir.appendingPathComponent("run", isDirectory: true)
        self.socketPath = self.runDir.appendingPathComponent("oneagentd.sock").path
        self.bootTokenPath = self.runDir.appendingPathComponent("ipc_boot_token").path
        self.lockPath = self.runDir.appendingPathComponent("oneagentd.lock").path
    }

    public static func defaultMacOSPaths(environment: [String: String] = ProcessInfo.processInfo.environment) -> RuntimePaths {
        if let override = environment["ONEAGENT_DATA_DIR"], !override.isEmpty {
            return RuntimePaths(dataDir: URL(fileURLWithPath: override, isDirectory: true))
        }
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/OneAgent", isDirectory: true)
        return RuntimePaths(dataDir: appSupport)
    }
}

public struct DaemonStatus: Codable, Sendable {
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

public struct WSMintSession: Codable, Sendable {
    public let rpcWSPath: String
    public let ptyWSBasePath: String
    public let wsToken: String
    public let expiresAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case rpcWSPath = "rpc_ws_path"
        case ptyWSBasePath = "pty_ws_base_path"
        case wsToken = "ws_token"
        case expiresAtMs = "expires_at_ms"
    }
}

public enum IPCError: Error, LocalizedError {
    case socketPathTooLong(String)
    case syscallFailed(String, Int32)
    case frameTooLarge(UInt32)
    case emptyFrame
    case eof
    case invalidResponse(String)
    case rpcError(Int, String?, String)
    case daemonBinaryNotFound
    case daemonReadyTimeout(String)
    case insecureBootTokenPermissions(UInt16)

    public var errorDescription: String? {
        switch self {
        case let .socketPathTooLong(p): return "Unix socket path too long: \(p)"
        case let .syscallFailed(op, err): return "\(op) failed: \(String(cString: strerror(err))) (\(err))"
        case let .frameTooLarge(n): return "IPC frame exceeds 16 MiB limit: \(n)"
        case .emptyFrame: return "Empty IPC frame"
        case .eof: return "Unexpected EOF on IPC socket"
        case let .invalidResponse(msg): return "Invalid IPC response: \(msg)"
        case let .rpcError(code, errCode, msg):
            if let errCode, !errCode.isEmpty {
                return "RPC error \(code) (\(errCode)): \(msg)"
            }
            return "RPC error \(code): \(msg)"
        case .daemonBinaryNotFound: return "Could not locate oneagent daemon binary"
        case let .daemonReadyTimeout(path): return "Timed out waiting for daemon socket/token at \(path)"
        case let .insecureBootTokenPermissions(mode): return String(format: "Boot token file permissions must be 0600, got %04o", mode)
        }
    }
}

/// Thread-safe 4-byte big-endian length-prefixed JSON-RPC 2.0 Unix domain socket client.
public final class UnixIPCClient: @unchecked Sendable {
    public static let maxFrameBytes: UInt32 = 16 * 1024 * 1024

    private let fd: Int32
    private let lock = NSLock()
    private var nextID: UInt64 = 1
    private var closed = false

    public init(socketPath: String, bootToken: String) throws {
        let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else {
            throw IPCError.syscallFailed("socket", errno)
        }

        var tv = timeval(tv_sec: 5, tv_usec: 0)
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

        do {
            let raw = try callRaw(method: "auth.hello", paramsObject: ["ipc_boot_token": bootToken])
            guard
                let dict = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
                let auth = dict["authenticated"] as? Bool,
                auth
            else {
                throw IPCError.invalidResponse("auth.hello did not return authenticated=true")
            }
        } catch {
            close()
            throw error
        }
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if !closed {
            closed = true
            Darwin.close(fd)
        }
    }

    public func callRaw(method: String, paramsObject: Any? = nil) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if closed {
            throw IPCError.eof
        }

        let id = nextID
        nextID += 1

        var reqDict: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
        ]
        if let paramsObject {
            reqDict["params"] = paramsObject
        }

        let reqBytes = try JSONSerialization.data(withJSONObject: reqDict)
        try writeFrame(reqBytes)
        let respBytes = try readFrame()

        guard let envelope = try JSONSerialization.jsonObject(with: respBytes) as? [String: Any] else {
            throw IPCError.invalidResponse("response is not JSON object")
        }
        if let errObj = envelope["error"] as? [String: Any] {
            let code = errObj["code"] as? Int ?? -32603
            let errCode = errObj["error_code"] as? String
            let msg = errObj["message"] as? String ?? "unknown rpc error"
            throw IPCError.rpcError(code, errCode, msg)
        }
        guard let result = envelope["result"] else {
            return Data("{}".utf8)
        }
        return try JSONSerialization.data(withJSONObject: result)
    }

    public func call<T: Decodable>(method: String, paramsObject: Any? = nil, as type: T.Type = T.self) throws -> T {
        let data = try callRaw(method: method, paramsObject: paramsObject)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func writeFrame(_ payload: Data) throws {
        guard !payload.isEmpty else { throw IPCError.emptyFrame }
        guard payload.count <= Int(Self.maxFrameBytes) else {
            throw IPCError.frameTooLarge(UInt32(payload.count))
        }
        var lengthBE = UInt32(payload.count).bigEndian
        let header = withUnsafeBytes(of: &lengthBE) { Data($0) }
        try writeAll(header)
        try writeAll(payload)
    }

    private func readFrame() throws -> Data {
        let hdr = try readExact(4)
        let length = hdr.withUnsafeBytes { ptr -> UInt32 in
            let b0 = UInt32(ptr[0]) << 24
            let b1 = UInt32(ptr[1]) << 16
            let b2 = UInt32(ptr[2]) << 8
            let b3 = UInt32(ptr[3])
            return b0 | b1 | b2 | b3
        }
        guard length > 0 else { throw IPCError.emptyFrame }
        guard length <= Self.maxFrameBytes else { throw IPCError.frameTooLarge(length) }
        return try readExact(Int(length))
    }

    private func writeAll(_ data: Data) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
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

    private func readExact(_ count: Int) throws -> Data {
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
}

/// Supervises the embedded or development `oneagent daemon` binary and manages authenticated UDS IPC.
public final class DaemonLauncher: @unchecked Sendable {
    public let paths: RuntimePaths
    private let explicitBinaryPath: String?
    private let lock = NSLock()
    private var childProcess: Process?
    private var client: UnixIPCClient?

    public init(paths: RuntimePaths = .defaultMacOSPaths(), daemonBinaryPath: String? = nil) {
        self.paths = paths
        self.explicitBinaryPath = daemonBinaryPath
    }

    deinit {
        stop()
    }

    public func resolveDaemonBinary() -> URL? {
        let fm = FileManager.default
        if let explicitBinaryPath, fm.isExecutableFile(atPath: explicitBinaryPath) {
            return URL(fileURLWithPath: explicitBinaryPath)
        }
        if let envBin = ProcessInfo.processInfo.environment["ONEAGENT_BIN"], fm.isExecutableFile(atPath: envBin) {
            return URL(fileURLWithPath: envBin)
        }
        if let resURL = Bundle.main.resourceURL {
            let bundled = resURL.appendingPathComponent("bin/oneagent")
            if fm.isExecutableFile(atPath: bundled.path) {
                return bundled
            }
        }
        // Development repository relative candidates
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let devCandidates = [
            cwd.appendingPathComponent("bin/darwin/oneagent"),
            cwd.appendingPathComponent("../../bin/darwin/oneagent").standardizedFileURL,
        ]
        for candidate in devCandidates where fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    /// Connects to an already-running daemon or spawns `oneagent daemon` and completes `auth.hello`.
    public func ensureRunning(timeoutSeconds: TimeInterval = 5.0) throws -> DaemonStatus {
        if let existing = try? connectExisting() {
            let status: DaemonStatus = try existing.call(method: "daemon.status")
            lock.lock()
            self.client = existing
            lock.unlock()
            return status
        }

        guard let binURL = resolveDaemonBinary() else {
            throw IPCError.daemonBinaryNotFound
        }

        try FileManager.default.createDirectory(at: paths.dataDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = binURL
        proc.arguments = ["daemon"]
        var env = ProcessInfo.processInfo.environment
        env["ONEAGENT_DATA_DIR"] = paths.dataDir.path
        proc.environment = env
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        lock.lock()
        self.childProcess = proc
        lock.unlock()

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let connected = try? connectExisting() {
                let status: DaemonStatus = try connected.call(method: "daemon.status")
                lock.lock()
                self.client = connected
                lock.unlock()
                return status
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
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
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func connectExisting() throws -> UnixIPCClient {
        let tok = try readVerifiedBootToken()
        guard !tok.isEmpty else {
            throw IPCError.invalidResponse("empty boot token")
        }
        return try UnixIPCClient(socketPath: paths.socketPath, bootToken: tok)
    }

    public func mintWebViewSession(clientInstanceID: String) throws -> WSMintSession {
        let ipc = try activeClient()
        return try ipc.call(
            method: "ws.mint_session",
            paramsObject: ["client_instance_id": clientInstanceID],
            as: WSMintSession.self
        )
    }

    public func callRPC(method: String, paramsObject: Any? = nil) throws -> Data {
        let ipc = try activeClient()
        return try ipc.callRaw(method: method, paramsObject: paramsObject)
    }

    private func activeClient() throws -> UnixIPCClient {
        lock.lock()
        if let c = self.client {
            lock.unlock()
            return c
        }
        lock.unlock()
        let fresh = try connectExisting()
        lock.lock()
        self.client = fresh
        lock.unlock()
        return fresh
    }

    public func stop() {
        lock.lock()
        let ipc = self.client
        let proc = self.childProcess
        self.client = nil
        self.childProcess = nil
        lock.unlock()

        if let ipc {
            if proc != nil {
                _ = try? ipc.callRaw(method: "daemon.shutdown")
            }
            ipc.close()
        }
        if let proc, proc.isRunning {
            let deadline = Date().addingTimeInterval(1.5)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                proc.terminate()
            }
        }
    }
}
