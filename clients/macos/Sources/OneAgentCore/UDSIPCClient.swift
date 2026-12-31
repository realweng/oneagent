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
public final class UDSIPCClient: @unchecked Sendable {
    private let fd: Int32
    private let ioQueue = DispatchQueue(label: "ai.oneagent.uds.ipc")
    private let lock = NSLock()
    private var nextID: UInt64 = 1
    private var closed = false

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

        do {
            let raw = try callRawSync(method: "auth.hello", paramsData: try Self.encodeParams(["ipc_boot_token": bootToken]))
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
            ioQueue.async {
                do {
                    let result = try self.callRawSync(method: method, paramsData: paramsData, traceID: traceID)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func callRawSync(
        method: String,
        paramsData: Data? = nil,
        traceID: String? = nil
    ) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if closed {
            throw IPCError.eof
        }

        let id = nextID
        nextID += 1

        let debugOn = Diagnostics.isEnabled
        let resolvedTraceID: String? = (traceID?.isEmpty == false)
            ? traceID
            : (debugOn ? Diagnostics.newTraceID() : nil)
        let span = debugOn
            ? Diagnostics.beginSpan(layer: "macos.uds", op: method, traceID: resolvedTraceID)
            : Diagnostics.beginSpan(layer: "", op: "")

        let encodeStart: UInt64 = debugOn ? DispatchTime.now().uptimeNanoseconds : 0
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

        let rttStart: UInt64 = debugOn ? DispatchTime.now().uptimeNanoseconds : 0
        let respBytes: Data
        do {
            try writeAll(frame)
            respBytes = try readFrame()
        } catch {
            if debugOn {
                let rttMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- rttStart)
                span.end(
                    bytesIn: 0,
                    bytesOut: frame.count,
                    errCode: "ERR_UDS_IO",
                    extra: ["encode_ms": encodeMs, "uds_rtt_ms": rttMs]
                )
            }
            throw error
        }
        let rttMs: Double = debugOn
            ? Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- rttStart)
            : 0

        let decodeStart: UInt64 = debugOn ? DispatchTime.now().uptimeNanoseconds : 0
        guard let envelope = try JSONSerialization.jsonObject(with: respBytes) as? [String: Any] else {
            if debugOn {
                let decodeMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- decodeStart)
                span.end(
                    bytesIn: respBytes.count,
                    bytesOut: frame.count,
                    errCode: "ERR_INVALID_RESPONSE",
                    extra: ["encode_ms": encodeMs, "uds_rtt_ms": rttMs, "decode_ms": decodeMs]
                )
            }
            throw IPCError.invalidResponse("response is not JSON object")
        }
        if let errObj = envelope["error"] as? [String: Any] {
            let code = errObj["code"] as? Int ?? -32603
            let errCode = errObj["error_code"] as? String
            let msg = errObj["message"] as? String ?? "unknown rpc error"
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
        let resultData: Data
        if let result = envelope["result"] {
            resultData = try JSONSerialization.data(withJSONObject: result)
        } else {
            resultData = Data("{}".utf8)
        }
        if debugOn {
            let decodeMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- decodeStart)
            span.end(
                bytesIn: respBytes.count,
                bytesOut: frame.count,
                extra: [
                    "encode_ms": encodeMs,
                    "uds_rtt_ms": rttMs,
                    "decode_ms": decodeMs,
                ]
            )
        }
        return resultData
    }

    private static func encodeParams<P: Encodable>(_ params: P) throws -> Data {
        try JSONEncoder().encode(params)
    }

    private func readFrame() throws -> Data {
        let hdr = try readExact(4)
        let length = try IPCFraming.decodeFrameLength(hdr)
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
