import Darwin
import Foundation
import XCTest
@testable import OneAgentCore

final class LoopbackBridgeTests: XCTestCase {
    private func makeDistFixture() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oa-dist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "<!doctype html><html><body>ok</body></html>".write(
            to: dir.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )
        return dir
    }

    private func rawHTTPExchange(port: UInt16, rawRequest: String) throws -> (String, Int32) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        _ = withUnsafePointer(to: &tv) {
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(res, 0)

        let reqData = Data(rawRequest.utf8)
        _ = reqData.withUnsafeBytes { raw in
            Darwin.write(fd, raw.baseAddress!, reqData.count)
        }

        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let delim = Data("\r\n\r\n".utf8)
        while buf.range(of: delim) == nil {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buf.append(chunk, count: n)
        }
        return (String(data: buf, encoding: .utf8) ?? "", fd)
    }

    private func sendMaskedTextFrame(fd: Int32, text: String) {
        let payload = Array(text.utf8)
        let mask: [UInt8] = [0x12, 0x34, 0x56, 0x78]
        var frame = Data([0x81]) // FIN + text opcode
        if payload.count < 126 {
            frame.append(0x80 | UInt8(payload.count))
        } else {
            frame.append(0x80 | 126)
            frame.append(UInt8((payload.count >> 8) & 0xFF))
            frame.append(UInt8(payload.count & 0xFF))
        }
        frame.append(contentsOf: mask)
        for (i, b) in payload.enumerated() {
            frame.append(b ^ mask[i % 4])
        }
        _ = frame.withUnsafeBytes { raw in
            Darwin.write(fd, raw.baseAddress!, frame.count)
        }
    }

    private func readServerWSFrame(fd: Int32) -> (opcode: UInt8, payload: Data)? {
        var head = [UInt8](repeating: 0, count: 2)
        guard Darwin.read(fd, &head, 2) == 2 else { return nil }
        let opcode = head[0] & 0x0F
        var len = Int(head[1] & 0x7F)
        if len == 126 {
            var ext = [UInt8](repeating: 0, count: 2)
            guard Darwin.read(fd, &ext, 2) == 2 else { return nil }
            len = (Int(ext[0]) << 8) | Int(ext[1])
        }
        var payload = Data(count: len)
        let ok = payload.withUnsafeMutableBytes { raw -> Bool in
            var off = 0
            while off < len {
                let n = Darwin.read(fd, raw.baseAddress!.advanced(by: off), len - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
        return ok ? (opcode, payload) : nil
    }

    func testRejectsIllegalOriginsAndServesStrictCSP() throws {
        let dist = try makeDistFixture()
        defer { try? FileManager.default.removeItem(at: dist) }

        let server = LoopbackBridgeServer(distDir: dist)
        let port = try server.start()
        defer { server.stop() }

        XCTAssertFalse(server.isOriginAllowed(nil))
        XCTAssertFalse(server.isOriginAllowed("null"))
        XCTAssertFalse(server.isOriginAllowed("https://evil.example"))
        XCTAssertTrue(server.isOriginAllowed("http://127.0.0.1:\(port)"))

        // 1. Static index.html serves strict CSP header
        let (indexResp, fd1) = try rawHTTPExchange(
            port: port,
            rawRequest: "GET /index.html HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
        )
        Darwin.close(fd1)
        XCTAssertTrue(indexResp.contains("200 OK"))
        XCTAssertTrue(indexResp.contains("Content-Security-Policy:"))
        XCTAssertTrue(indexResp.contains("connect-src 'self'"))
        XCTAssertTrue(indexResp.contains("frame-ancestors 'none'"))

        // 2. WS upgrade with Origin: null rejected with 403
        let (nullOriginResp, fd2) = try rawHTTPExchange(
            port: port,
            rawRequest: "GET /ws/rpc HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nOrigin: null\r\n\r\n"
        )
        Darwin.close(fd2)
        XCTAssertTrue(nullOriginResp.contains("403 Forbidden"), "expected 403 for Origin: null, got: \(nullOriginResp)")

        // 3. WS upgrade with external Origin rejected with 403
        let (evilOriginResp, fd3) = try rawHTTPExchange(
            port: port,
            rawRequest: "GET /ws/rpc HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nOrigin: https://attacker.example\r\n\r\n"
        )
        Darwin.close(fd3)
        XCTAssertTrue(evilOriginResp.contains("403 Forbidden"), "expected 403 for external origin, got: \(evilOriginResp)")
    }

    func testRejectsExpiredAndReplayedWSTokenAndForwardsValidRPC() throws {
        let dist = try makeDistFixture()
        defer { try? FileManager.default.removeItem(at: dist) }

        let vault = WSTokenVault()
        let server = LoopbackBridgeServer(
            distDir: dist,
            tokenVault: vault,
            rpcForwarder: { method, _ in
                try JSONSerialization.data(withJSONObject: ["ok": true, "echo_method": method])
            }
        )
        let port = try server.start()
        defer { server.stop() }

        // 1. Expired ws_token is rejected with WS close code 4401
        let expired = IssuedWSToken(
            token: "expired_tok_12345",
            clientInstanceID: "test-client",
            expiresAt: Date().addingTimeInterval(-5.0)
        )
        vault.register(expired)

        let wsUpgradeReq = "GET /ws/rpc HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nOrigin: http://127.0.0.1:\(port)\r\n\r\n"
        let (resp1, fd1) = try rawHTTPExchange(port: port, rawRequest: wsUpgradeReq)
        defer { Darwin.close(fd1) }
        XCTAssertTrue(resp1.contains("101 Switching Protocols"))
        sendMaskedTextFrame(fd: fd1, text: #"{"type":"ws_auth_req","ws_token":"expired_tok_12345"}"#)
        let closeFrame = readServerWSFrame(fd: fd1)
        XCTAssertNotNil(closeFrame)
        XCTAssertEqual(closeFrame?.opcode, 0x8)
        if let payload = closeFrame?.payload, payload.count >= 2 {
            let code = (UInt16(payload[0]) << 8) | UInt16(payload[1])
            XCTAssertEqual(code, 4401)
        } else {
            XCTFail("expected close code 4401 payload")
        }

        // 2. Fresh 15s single-use ws_token authenticates and forwards daemon.status RPC
        let valid = server.mintSession(clientInstanceID: "test-valid")
        let (resp2, fd2) = try rawHTTPExchange(port: port, rawRequest: wsUpgradeReq)
        defer { Darwin.close(fd2) }
        XCTAssertTrue(resp2.contains("101 Switching Protocols"))
        sendMaskedTextFrame(fd: fd2, text: #"{"type":"ws_auth_req","ws_token":"\#(valid.wsToken)"}"#)
        sendMaskedTextFrame(fd: fd2, text: #"{"jsonrpc":"2.0","id":7,"method":"daemon.status","params":{}}"#)
        let rpcFrame = readServerWSFrame(fd: fd2)
        XCTAssertEqual(rpcFrame?.opcode, 0x1)
        let rpcText = rpcFrame.flatMap { String(data: $0.payload, encoding: .utf8) } ?? ""
        XCTAssertTrue(rpcText.contains(#""echo_method":"daemon.status""#), "unexpected rpc resp: \(rpcText)")

        // 3. Replaying the consumed ws_token must fail with 4401
        let (resp3, fd3) = try rawHTTPExchange(port: port, rawRequest: wsUpgradeReq)
        defer { Darwin.close(fd3) }
        XCTAssertTrue(resp3.contains("101 Switching Protocols"))
        sendMaskedTextFrame(fd: fd3, text: #"{"type":"ws_auth_req","ws_token":"\#(valid.wsToken)"}"#)
        let replayClose = readServerWSFrame(fd: fd3)
        XCTAssertEqual(replayClose?.opcode, 0x8)
    }

    func testLocalizationBundlesSupportEnglishAndSimplifiedChinese() {
        XCTAssertEqual(OneAgentL10n.string("tray.show_workbench", localeIdentifier: "en-US"), "Show Workbench")
        XCTAssertEqual(OneAgentL10n.string("tray.show_workbench", localeIdentifier: "zh-CN"), "打开工作台")
        XCTAssertEqual(OneAgentL10n.string("notification.approval_title", localeIdentifier: "en"), "Approval Required")
        XCTAssertEqual(OneAgentL10n.string("notification.approval_title", localeIdentifier: "zh-Hans"), "需要审批确认")
    }
}
