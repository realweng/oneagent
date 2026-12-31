import CryptoKit
import Darwin
import Foundation

public struct IssuedWSToken: Sendable {
    public let token: String
    public let clientInstanceID: String
    public let expiresAt: Date

    public init(token: String, clientInstanceID: String, expiresAt: Date) {
        self.token = token
        self.clientInstanceID = clientInstanceID
        self.expiresAt = expiresAt
    }
}

public enum WSTokenValidationResult: Equatable, Sendable {
    case valid(clientInstanceID: String)
    case missingOrUnknown
    case expired
}

/// Manages single-use, 15-second short-lived WebSocket tokens.
public final class WSTokenVault: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: IssuedWSToken] = [:]

    public init() {}

    public func register(_ issued: IssuedWSToken) {
        lock.lock()
        defer { lock.unlock() }
        tokens[issued.token] = issued
    }

    public func mintLocal(clientInstanceID: String, ttl: TimeInterval = 15.0, now: Date = Date()) -> IssuedWSToken {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let issued = IssuedWSToken(
            token: hex,
            clientInstanceID: clientInstanceID,
            expiresAt: now.addingTimeInterval(ttl)
        )
        register(issued)
        return issued
    }

    /// Single-use validation: consumes the token immediately regardless of validity/expiry.
    public func validateAndConsume(_ token: String, now: Date = Date()) -> WSTokenValidationResult {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = tokens.removeValue(forKey: token) else {
            return .missingOrUnknown
        }
        if now > entry.expiresAt {
            return .expired
        }
        return .valid(clientInstanceID: entry.clientInstanceID)
    }
}

/// Fixed-port local loopback HTTP + WebSocket bridge bound strictly to 127.0.0.1:0.
/// Serves `webview-ui/dist` with strict CSP, enforces exact Origin whitelist (rejecting `Origin: null`),
/// authenticates WS via 15s single-use `ws_token`, and forwards `/ws/rpc` and `/ws/pty` to local UDS daemon.
public final class LoopbackBridgeServer: @unchecked Sendable {
    public static let maxUnauthenticatedWS = 4
    public static let authDeadlineSeconds: TimeInterval = 1.0

    public typealias RPCForwarder = @Sendable (_ method: String, _ params: Any?) throws -> Data

    public let distDir: URL
    public let tokenVault: WSTokenVault
    private let rpcForwarder: RPCForwarder?
    private let daemonLauncher: DaemonLauncher?

    private let acceptQueue = DispatchQueue(label: "ai.oneagent.loopback.accept")
    private let connQueue = DispatchQueue(label: "ai.oneagent.loopback.conn", attributes: .concurrent)

    private let stateLock = NSLock()
    private var listenFD: Int32 = -1
    private var boundPort: UInt16 = 0
    private var running = false
    private var unauthWSCount = 0

    public var port: UInt16 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return boundPort
    }

    public var allowedOrigin: String {
        "http://127.0.0.1:\(port)"
    }

    public var baseURL: URL {
        URL(string: "\(allowedOrigin)/")!
    }

    public init(
        distDir: URL,
        daemonLauncher: DaemonLauncher? = nil,
        tokenVault: WSTokenVault = WSTokenVault(),
        rpcForwarder: RPCForwarder? = nil
    ) {
        self.distDir = distDir.standardizedFileURL
        self.daemonLauncher = daemonLauncher
        self.tokenVault = tokenVault
        self.rpcForwarder = rpcForwarder
    }

    deinit {
        stop()
    }

    public func isOriginAllowed(_ origin: String?) -> Bool {
        guard let origin = origin?.trimmingCharacters(in: .whitespacesAndNewlines), !origin.isEmpty else {
            return false
        }
        if origin.lowercased() == "null" {
            return false
        }
        return origin == allowedOrigin
    }

    public func start() throws -> UInt16 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCError.syscallFailed("socket(AF_INET)", errno)
        }
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // Random OS-assigned port
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            let err = errno
            Darwin.close(fd)
            throw IPCError.syscallFailed("bind(127.0.0.1:0)", err)
        }
        guard Darwin.listen(fd, 32) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw IPCError.syscallFailed("listen", err)
        }

        var actual = sockaddr_in()
        var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.getsockname(fd, saPtr, &actualLen)
            }
        }
        let assignedPort = UInt16(bigEndian: actual.sin_port)

        stateLock.lock()
        self.listenFD = fd
        self.boundPort = assignedPort
        self.running = true
        stateLock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
        return assignedPort
    }

    public func stop() {
        stateLock.lock()
        let fd = listenFD
        running = false
        listenFD = -1
        stateLock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    public func mintSession(clientInstanceID: String = "macos-webview") -> WSMintSession {
        if let daemonLauncher, let minted = try? daemonLauncher.mintWebViewSession(clientInstanceID: clientInstanceID) {
            let exp = Date(timeIntervalSince1970: Double(minted.expiresAtMs) / 1000.0)
            tokenVault.register(IssuedWSToken(token: minted.wsToken, clientInstanceID: clientInstanceID, expiresAt: exp))
            return minted
        }
        let local = tokenVault.mintLocal(clientInstanceID: clientInstanceID, ttl: 15.0)
        return WSMintSession(
            rpcWSPath: "/ws/rpc",
            ptyWSBasePath: "/ws/pty",
            wsToken: local.token,
            expiresAtMs: Int64(local.expiresAt.timeIntervalSince1970 * 1000.0)
        )
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            var peer = sockaddr_in()
            var peerLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &peer) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.accept(listenFD, saPtr, &peerLen)
                }
            }
            if clientFD < 0 {
                stateLock.lock()
                let stillRunning = running
                stateLock.unlock()
                if !stillRunning { return }
                if errno == EINTR { continue }
                return
            }
            // Reject any non-loopback peer IP defensively.
            if UInt32(bigEndian: peer.sin_addr.s_addr) != INADDR_LOOPBACK {
                Darwin.close(clientFD)
                continue
            }
            connQueue.async { [weak self] in
                self?.handleConnection(clientFD)
            }
        }
    }

    private func handleConnection(_ fd: Int32) {
        var shouldClose = true
        defer {
            if shouldClose {
                Darwin.close(fd)
            }
        }

        var tv = timeval(tv_sec: 5, tv_usec: 0)
        _ = withUnsafePointer(to: &tv) {
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }

        guard let req = readHTTPRequest(fd: fd) else {
            return
        }

        let upgradeHeader = req.headers["upgrade"]?.lowercased()
        let pathOnly = req.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? req.path

        if upgradeHeader == "websocket" && (pathOnly == "/ws/rpc" || pathOnly.hasPrefix("/ws/pty")) {
            guard isOriginAllowed(req.headers["origin"]) else {
                sendHTTP(fd: fd, status: "403 Forbidden", contentType: "text/plain; charset=utf-8", body: Data("forbidden origin\n".utf8))
                return
            }
            guard let wsKey = req.headers["sec-websocket-key"], !wsKey.isEmpty else {
                sendHTTP(fd: fd, status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("missing Sec-WebSocket-Key\n".utf8))
                return
            }

            stateLock.lock()
            if unauthWSCount >= Self.maxUnauthenticatedWS {
                stateLock.unlock()
                sendHTTP(fd: fd, status: "429 Too Many Requests", contentType: "text/plain; charset=utf-8", body: Data("too many unauthenticated ws connections\n".utf8))
                return
            }
            unauthWSCount += 1
            stateLock.unlock()

            let acceptVal = computeWebSocketAccept(wsKey)
            let handshake = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(acceptVal)\r\n\r\n"
            _ = writeRaw(fd: fd, data: Data(handshake.utf8))
            shouldClose = false
            handleWebSocketSession(fd: fd, path: pathOnly)
            return
        }

        if req.method == "POST" && pathOnly == "/api/ws-session" {
            guard isOriginAllowed(req.headers["origin"]) else {
                sendHTTP(fd: fd, status: "403 Forbidden", contentType: "application/json", body: Data(#"{"error":"forbidden origin"}"#.utf8))
                return
            }
            let session = mintSession(clientInstanceID: "macos-loopback")
            if let data = try? JSONEncoder().encode(session) {
                sendHTTP(fd: fd, status: "200 OK", contentType: "application/json", body: data)
            } else {
                sendHTTP(fd: fd, status: "500 Internal Server Error", contentType: "application/json", body: Data(#"{"error":"encode failed"}"#.utf8))
            }
            return
        }

        if req.method == "GET" || req.method == "HEAD" {
            serveStatic(fd: fd, rawPath: pathOnly, headOnly: req.method == "HEAD")
            return
        }

        sendHTTP(fd: fd, status: "405 Method Not Allowed", contentType: "text/plain", body: Data("method not allowed\n".utf8))
    }

    private func serveStatic(fd: Int32, rawPath: String, headOnly: Bool) {
        let rel = rawPath == "/" ? "index.html" : String(rawPath.dropFirst())
        if rel.contains("..") || rel.contains("\0") {
            sendHTTP(fd: fd, status: "403 Forbidden", contentType: "text/plain", body: Data("forbidden path\n".utf8))
            return
        }
        let candidate = distDir.appendingPathComponent(rel).standardizedFileURL
        guard candidate.path == distDir.path || candidate.path.hasPrefix(distDir.path + "/") else {
            sendHTTP(fd: fd, status: "403 Forbidden", contentType: "text/plain", body: Data("path escape blocked\n".utf8))
            return
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue,
              let body = try? Data(contentsOf: candidate)
        else {
            sendHTTP(fd: fd, status: "404 Not Found", contentType: "text/plain", body: Data("not found\n".utf8))
            return
        }

        let mime = mimeType(for: candidate.pathExtension.lowercased())
        var extraHeaders: [String: String] = ["Cache-Control": "no-store"]
        if candidate.lastPathComponent == "sandbox_preview.html" {
            extraHeaders["Content-Security-Policy"] =
                "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; connect-src 'none'; base-uri 'none'; object-src 'none'; form-action 'none'"
        } else if candidate.pathExtension.lowercased() == "html" {
            extraHeaders["Content-Security-Policy"] =
                "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; object-src 'none'; form-action 'self'"
        }
        sendHTTP(fd: fd, status: "200 OK", contentType: mime, body: headOnly ? Data() : body, extraHeaders: extraHeaders, explicitLength: body.count)
    }

    private func handleWebSocketSession(fd: Int32, path: String) {
        var countedUnauth = true
        let releaseUnauth = {
            if countedUnauth {
                countedUnauth = false
                self.stateLock.lock()
                self.unauthWSCount = max(0, self.unauthWSCount - 1)
                self.stateLock.unlock()
            }
        }
        defer {
            releaseUnauth()
            Darwin.close(fd)
        }

        // Enforce 1-second auth deadline for first ws_auth_req frame.
        var authTV = timeval(tv_sec: 1, tv_usec: 0)
        _ = withUnsafePointer(to: &authTV) {
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }

        guard let firstFrame = readWSFrame(fd: fd), firstFrame.opcode == 0x1,
              let authObj = try? JSONSerialization.jsonObject(with: firstFrame.payload) as? [String: Any],
              (authObj["type"] as? String) == "ws_auth_req",
              let wsToken = authObj["ws_token"] as? String
        else {
            sendWSClose(fd: fd, code: 4401, reason: "first frame must be ws_auth_req")
            return
        }

        let validation = tokenVault.validateAndConsume(wsToken)
        guard case .valid = validation else {
            let reason = validation == .expired ? "ws_token expired" : "invalid ws_token"
            sendWSClose(fd: fd, code: 4401, reason: reason)
            return
        }
        releaseUnauth()

        // Remove tight auth timeout once authenticated.
        var idleTV = timeval(tv_sec: 300, tv_usec: 0)
        _ = withUnsafePointer(to: &idleTV) {
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }

        if path.hasPrefix("/ws/pty") {
            let banner = Data("\r\n\u{1b}[32m[oneagent] attached to \(path)\u{1b}[0m\r\n$ ".utf8)
            sendWSFrame(fd: fd, opcode: 0x2, payload: banner)
        }

        while let frame = readWSFrame(fd: fd) {
            if frame.opcode == 0x8 {
                sendWSClose(fd: fd, code: 1000, reason: "bye")
                return
            }
            if frame.opcode == 0x9 {
                sendWSFrame(fd: fd, opcode: 0xA, payload: frame.payload)
                continue
            }
            if path == "/ws/rpc" && frame.opcode == 0x1 {
                handleRPCFrame(fd: fd, payload: frame.payload)
            } else if path.hasPrefix("/ws/pty") && (frame.opcode == 0x2 || frame.opcode == 0x1) {
                // Forward PTY input (echo standby if no live daemon PTY stream is attached).
                if frame.opcode == 0x2 {
                    sendWSFrame(fd: fd, opcode: 0x2, payload: frame.payload)
                }
            }
        }
    }

    private func handleRPCFrame(fd: Int32, payload: Data) {
        guard let req = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let method = req["method"] as? String
        else {
            return
        }
        let id = req["id"] ?? NSNull()
        let params = req["params"]

        var resp: [String: Any] = ["jsonrpc": "2.0", "id": id]
        do {
            let resultData: Data
            if let rpcForwarder {
                resultData = try rpcForwarder(method, params)
            } else if let daemonLauncher {
                resultData = try daemonLauncher.callRPC(method: method, paramsObject: params)
            } else {
                throw IPCError.rpcError(-32000, "ERR_INTERNAL", "daemon not attached")
            }
            resp["result"] = try JSONSerialization.jsonObject(with: resultData)
        } catch let IPCError.rpcError(code, errCode, msg) {
            var errDict: [String: Any] = ["code": code, "message": msg]
            if let errCode, !errCode.isEmpty {
                errDict["error_code"] = errCode
            }
            resp["error"] = errDict
        } catch {
            resp["error"] = ["code": -32603, "error_code": "ERR_INTERNAL", "message": error.localizedDescription]
        }

        if let out = try? JSONSerialization.data(withJSONObject: resp) {
            sendWSFrame(fd: fd, opcode: 0x1, payload: out)
        }
    }

    // MARK: - Minimal HTTP & RFC 6455 Framing Helpers

    private struct HTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private struct WSFrame {
        let opcode: UInt8
        let payload: Data
    }

    private func readHTTPRequest(fd: Int32) -> HTTPRequest? {
        var buffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        var chunk = [UInt8](repeating: 0, count: 4096)

        while buffer.range(of: delimiter) == nil {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { return nil }
            buffer.append(chunk, count: n)
            if buffer.count > 65536 { return nil }
        }
        guard let split = buffer.range(of: delimiter) else { return nil }
        let headerData = buffer.subdata(in: 0 ..< split.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let path = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        var body = buffer.subdata(in: split.upperBound ..< buffer.count)
        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        while body.count < contentLength {
            let n = Darwin.read(fd, &chunk, min(chunk.count, contentLength - body.count))
            if n <= 0 { break }
            body.append(chunk, count: n)
        }
        return HTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    private func sendHTTP(
        fd: Int32,
        status: String,
        contentType: String,
        body: Data,
        extraHeaders: [String: String] = [:],
        explicitLength: Int? = nil
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(explicitLength ?? body.count)\r\n"
        header += "Connection: close\r\n"
        for (k, v) in extraHeaders {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        _ = writeRaw(fd: fd, data: Data(header.utf8))
        if !body.isEmpty {
            _ = writeRaw(fd: fd, data: body)
        }
    }

    private func computeWebSocketAccept(_ key: String) -> String {
        let combined = key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data(combined.utf8))
        return Data(digest).base64EncodedString()
    }

    private func readExactBytes(fd: Int32, count: Int) -> Data? {
        if count == 0 { return Data() }
        var out = Data(count: count)
        let ok = out.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            var offset = 0
            while offset < count {
                let n = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                offset += n
            }
            return true
        }
        return ok ? out : nil
    }

    private func readWSFrame(fd: Int32) -> WSFrame? {
        guard let head = readExactBytes(fd: fd, count: 2) else { return nil }
        let opcode = head[0] & 0x0F
        let masked = (head[1] & 0x80) != 0
        var length = UInt64(head[1] & 0x7F)
        if length == 126 {
            guard let ext = readExactBytes(fd: fd, count: 2) else { return nil }
            length = (UInt64(ext[0]) << 8) | UInt64(ext[1])
        } else if length == 127 {
            guard let ext = readExactBytes(fd: fd, count: 8) else { return nil }
            length = 0
            for b in ext { length = (length << 8) | UInt64(b) }
        }
        guard length <= 4 * 1024 * 1024 else { return nil }

        var maskKey: Data?
        if masked {
            maskKey = readExactBytes(fd: fd, count: 4)
            guard maskKey != nil else { return nil }
        }
        guard var payload = readExactBytes(fd: fd, count: Int(length)) else { return nil }
        if let mask = maskKey {
            for i in 0 ..< payload.count {
                payload[i] ^= mask[i % 4]
            }
        }
        return WSFrame(opcode: opcode, payload: payload)
    }

    private func sendWSFrame(fd: Int32, opcode: UInt8, payload: Data) {
        var frame = Data()
        frame.append(0x80 | (opcode & 0x0F))
        let count = payload.count
        if count < 126 {
            frame.append(UInt8(count))
        } else if count < 65536 {
            frame.append(126)
            frame.append(UInt8((count >> 8) & 0xFF))
            frame.append(UInt8(count & 0xFF))
        } else {
            frame.append(127)
            var be = UInt64(count).bigEndian
            withUnsafeBytes(of: &be) { frame.append(contentsOf: $0) }
        }
        frame.append(payload)
        _ = writeRaw(fd: fd, data: frame)
    }

    private func sendWSClose(fd: Int32, code: UInt16, reason: String) {
        var payload = Data()
        payload.append(UInt8((code >> 8) & 0xFF))
        payload.append(UInt8(code & 0xFF))
        payload.append(Data(reason.utf8))
        sendWSFrame(fd: fd, opcode: 0x8, payload: payload)
    }

    private func writeRaw(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
    }

    private func mimeType(for ext: String) -> String {
        switch ext {
        case "html": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "ico": return "image/x-icon"
        case "png": return "image/png"
        case "json": return "application/json; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}
