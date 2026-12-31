import Darwin
import Foundation
import os
import Security

/// Cross-layer debug performance tracing & structured JSONL diagnostics for macOS native client.
/// Zero-overhead in Release: when disabled, `beginSpan` and `recordEvent` return immediately without
/// allocating strings, emitting signposts, or touching the filesystem.
public enum Diagnostics {
    public static let subsystem = "ai.oneagent.client"
    public static let defaultMaxFileBytes: UInt64 = 10 * 1024 * 1024
    public static let defaultMaxFiles = 3

    private static let state = DiagnosticsState()

    public static var isEnabled: Bool {
        state.isEnabled
    }

    public static func envEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let raw = (environment["ONEAGENT_DEBUG"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return raw == "1" || raw == "true" || raw == "yes" || raw == "on"
    }

    /// Configures macOS diagnostics. When `enabled` is false, no log directories or files are created.
    public static func configure(
        enabled: Bool,
        dataDir: URL? = nil,
        fileName: String = "macos-debug.jsonl",
        maxFileBytes: UInt64 = defaultMaxFileBytes,
        maxFiles: Int = defaultMaxFiles
    ) {
        state.configure(
            enabled: enabled,
            dataDir: dataDir,
            fileName: fileName,
            maxFileBytes: maxFileBytes,
            maxFiles: maxFiles
        )
    }

    public static func close() {
        state.configure(enabled: false, dataDir: nil, fileName: "macos-debug.jsonl", maxFileBytes: defaultMaxFileBytes, maxFiles: defaultMaxFiles)
    }

    public static func newTraceID() -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return "trc_" + bytes.map { String(format: "%02x", $0) }.joined()
        }
        return "trc_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
    }

    public static func roundMS(_ seconds: TimeInterval) -> Double {
        ((seconds * 1000.0) * 100.0).rounded() / 100.0
    }

    public static func roundMS(nanoseconds: UInt64) -> Double {
        let ms = Double(nanoseconds) / 1_000_000.0
        return (ms * 100.0).rounded() / 100.0
    }

    public static func maskSecret(_ value: String) -> String {
        "[REDACTED len=\(value.utf8.count)]"
    }

    /// Reads current process physical footprint / resident memory (MB) via Mach `task_info`.
    public static func currentProcessRSSMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        )
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let mb = Double(info.resident_size) / (1024.0 * 1024.0)
        return (mb * 100.0).rounded() / 100.0
    }

    /// Reads another local process's resident memory (MB) via Darwin `proc_pidinfo` (zero subprocess spawn).
    public static func processRSSMB(pid: pid_t) -> Double? {
        guard pid > 0 else { return nil }
        var taskInfo = proc_taskinfo()
        let expectedSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, expectedSize)
        guard ret == expectedSize else { return nil }
        let mb = Double(taskInfo.pti_resident_size) / (1024.0 * 1024.0)
        return (mb * 100.0).rounded() / 100.0
    }

    /// Begins a timed span backed by `OSSignposter` + `os.Logger` + `macos-debug.jsonl`.
    public static func beginSpan(
        layer: String,
        op: String,
        traceID: String? = nil
    ) -> SpanHandle {
        guard state.isEnabled else {
            return SpanHandle.disabled
        }
        let resolvedTrace = (traceID?.isEmpty == false) ? traceID! : newTraceID()
        let signposter = OSSignposter(subsystem: subsystem, category: layer)
        let signpostID = signposter.makeSignpostID()
        let interval = signposter.beginInterval("span", id: signpostID, "\(op, privacy: .public)")
        return SpanHandle(
            active: true,
            layer: layer,
            op: op,
            traceID: resolvedTrace,
            startNanos: DispatchTime.now().uptimeNanoseconds,
            signposter: signposter,
            interval: interval
        )
    }

    /// Emits a structured diagnostic record aligned with Go `daemon-debug.jsonl` fields.
    public static func recordEvent(
        layer: String,
        op: String,
        traceID: String? = nil,
        durMs: Double? = nil,
        bytesIn: Int? = nil,
        bytesOut: Int? = nil,
        rssMB: Double? = nil,
        errCode: String? = nil,
        extra: [String: Any] = [:]
    ) {
        guard state.isEnabled else { return }
        state.writeRecord(
            layer: layer,
            op: op,
            traceID: traceID,
            durMs: durMs,
            bytesIn: bytesIn,
            bytesOut: bytesOut,
            rssMB: rssMB,
            errCode: errCode,
            extra: extra
        )
    }

    /// Samples physical RSS for both the macOS app and optional supervised Go daemon process.
    public static func recordMemorySample(daemonPID: pid_t? = nil, traceID: String? = nil) {
        guard state.isEnabled else { return }
        let selfRSS = currentProcessRSSMB()
        var extra: [String: Any] = [:]
        if let pid = daemonPID, let daemonRSS = processRSSMB(pid: pid) {
            extra["daemon_rss_mb"] = daemonRSS
            extra["daemon_pid"] = Int(pid)
        }
        recordEvent(
            layer: "macos.mem",
            op: "memory.sample",
            traceID: traceID,
            rssMB: selfRSS,
            extra: extra
        )
    }

    public struct SpanHandle: @unchecked Sendable {
        fileprivate static let disabled = SpanHandle(
            active: false,
            layer: "",
            op: "",
            traceID: "",
            startNanos: 0,
            signposter: nil,
            interval: nil
        )

        public let active: Bool
        public let layer: String
        public let op: String
        public let traceID: String
        private let startNanos: UInt64
        private let signposter: OSSignposter?
        private let interval: OSSignpostIntervalState?

        fileprivate init(
            active: Bool,
            layer: String,
            op: String,
            traceID: String,
            startNanos: UInt64,
            signposter: OSSignposter?,
            interval: OSSignpostIntervalState?
        ) {
            self.active = active
            self.layer = layer
            self.op = op
            self.traceID = traceID
            self.startNanos = startNanos
            self.signposter = signposter
            self.interval = interval
        }

        public func end(
            bytesIn: Int? = nil,
            bytesOut: Int? = nil,
            rssMB: Double? = nil,
            errCode: String? = nil,
            extra: [String: Any] = [:]
        ) {
            guard active else { return }
            let elapsed = DispatchTime.now().uptimeNanoseconds &- startNanos
            let durMs = Diagnostics.roundMS(nanoseconds: elapsed)
            if let signposter, let interval {
                signposter.endInterval("span", interval)
            }
            Diagnostics.recordEvent(
                layer: layer,
                op: op,
                traceID: traceID,
                durMs: durMs,
                bytesIn: bytesIn,
                bytesOut: bytesOut,
                rssMB: rssMB,
                errCode: errCode,
                extra: extra
            )
        }
    }
}

private final class DiagnosticsState: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var logURL: URL?
    private var fileHandle: FileHandle?
    private var currentSize: UInt64 = 0
    private var maxFileBytes: UInt64 = Diagnostics.defaultMaxFileBytes
    private var maxFiles: Int = Diagnostics.defaultMaxFiles

    init() {
        if Diagnostics.envEnabled() {
            let paths = RuntimePaths.defaultMacOSPaths()
            configure(
                enabled: true,
                dataDir: paths.dataDir,
                fileName: "macos-debug.jsonl",
                maxFileBytes: Diagnostics.defaultMaxFileBytes,
                maxFiles: Diagnostics.defaultMaxFiles
            )
        }
    }

    var isEnabled: Bool {
        lock.withLock { enabled }
    }

    func configure(
        enabled: Bool,
        dataDir: URL?,
        fileName: String,
        maxFileBytes: UInt64,
        maxFiles: Int
    ) {
        lock.withLock {
            closeLocked()
            self.enabled = enabled
            self.maxFileBytes = maxFileBytes > 0 ? maxFileBytes : Diagnostics.defaultMaxFileBytes
            self.maxFiles = max(1, maxFiles)
            guard enabled, let dataDir else {
                self.logURL = nil
                return
            }
            let logsDir = dataDir.appendingPathComponent("logs", isDirectory: true)
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: logsDir.path)
                let fileURL = logsDir.appendingPathComponent(fileName)
                if !fm.fileExists(atPath: fileURL.path) {
                    fm.createFile(
                        atPath: fileURL.path,
                        contents: nil,
                        attributes: [.posixPermissions: 0o600]
                    )
                } else {
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                }
                let handle = try FileHandle(forWritingTo: fileURL)
                let endOffset = try handle.seekToEnd()
                self.logURL = fileURL
                self.fileHandle = handle
                self.currentSize = endOffset
            } catch {
                self.logURL = nil
                self.fileHandle = nil
                self.currentSize = 0
            }
        }
    }

    func writeRecord(
        layer: String,
        op: String,
        traceID: String?,
        durMs: Double?,
        bytesIn: Int?,
        bytesOut: Int?,
        rssMB: Double?,
        errCode: String?,
        extra: [String: Any]
    ) {
        let tsMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        var obj: [String: Any] = [
            "ts_ms": tsMs,
            "source": "macos",
            "layer": layer,
            "op": op,
        ]
        if let traceID, !traceID.isEmpty {
            obj["trace_id"] = traceID
        }
        if let durMs {
            obj["dur_ms"] = durMs
        }
        if let bytesIn {
            obj["bytes_in"] = bytesIn
        }
        if let bytesOut {
            obj["bytes_out"] = bytesOut
        }
        if let rssMB {
            obj["rss_mb"] = rssMB
        }
        if let errCode, !errCode.isEmpty {
            obj["err_code"] = errCode
        }
        for (k, v) in extra {
            obj[k] = sanitizeValue(key: k, value: v)
        }

        let logger = Logger(subsystem: Diagnostics.subsystem, category: layer)
        let durText = durMs.map { String(format: "%.2fms", $0) } ?? "-"
        let tidText = traceID ?? "-"
        let errText = errCode ?? ""
        logger.debug("[\(tidText, privacy: .public)] \(op, privacy: .public) dur=\(durText, privacy: .public) err=\(errText, privacy: .public)")

        guard
            JSONSerialization.isValidJSONObject(obj),
            var line = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        else {
            return
        }
        line.append(0x0A) // '\n'

        lock.withLock {
            guard enabled, fileHandle != nil else { return }
            if currentSize > 0 && currentSize + UInt64(line.count) > maxFileBytes {
                rotateLocked()
            }
            guard let activeHandle = fileHandle else { return }
            do {
                try activeHandle.write(contentsOf: line)
                currentSize += UInt64(line.count)
            } catch {
                // Never crash caller on diagnostic write error.
            }
        }
    }

    private func rotateLocked() {
        guard let url = logURL else { return }
        closeLocked()
        let fm = FileManager.default
        let maxBackups = maxFiles - 1
        if maxBackups <= 0 {
            try? fm.removeItem(at: url)
        } else {
            let oldest = URL(fileURLWithPath: "\(url.path).\(maxBackups)")
            try? fm.removeItem(at: oldest)
            if maxBackups >= 2 {
                for idx in stride(from: maxBackups - 1, through: 1, by: -1) {
                    let src = URL(fileURLWithPath: "\(url.path).\(idx)")
                    let dst = URL(fileURLWithPath: "\(url.path).\(idx + 1)")
                    if fm.fileExists(atPath: src.path) {
                        try? fm.moveItem(at: src, to: dst)
                    }
                }
            }
            if fm.fileExists(atPath: url.path) {
                try? fm.moveItem(at: url, to: URL(fileURLWithPath: "\(url.path).1"))
            }
        }
        fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        if let fresh = try? FileHandle(forWritingTo: url) {
            self.fileHandle = fresh
            self.currentSize = 0
        }
    }

    private func closeLocked() {
        if let fh = fileHandle {
            try? fh.close()
        }
        fileHandle = nil
        currentSize = 0
    }

    private static let sensitiveKeyFragments = [
        "ipc_boot_token", "boot_token", "mcp_lease_token", "lease_token",
        "access_token", "refresh_token", "session_token", "auth_token",
        "api_key", "apikey", "secret", "password", "passwd", "credential",
        "private_key", "authorization", "cookie",
    ]

    private func sanitizeValue(key: String, value: Any) -> Any {
        let lk = key.lowercased()
        if lk == "token" || lk == "env" || lk == "raw_env" ||
            Self.sensitiveKeyFragments.contains(where: { lk.contains($0) })
        {
            return Diagnostics.maskSecret(String(describing: value))
        }
        if let str = value as? String, containsSecretValue(str) {
            return Diagnostics.maskSecret(str)
        }
        return value
    }

    private func containsSecretValue(_ s: String) -> Bool {
        if s.count < 12 { return false }
        if s.contains("oal_") && s.count >= 20 { return true }
        if s.contains("ONEAGENT_SECRET_") ||
            s.contains("ONEAGENT_IPC_BOOT_TOKEN=") ||
            s.contains("ONEAGENT_MCP_LEASE_TOKEN=") ||
            s.contains("AWS_SECRET_ACCESS_KEY=") ||
            s.contains("GITHUB_TOKEN=")
        {
            return true
        }
        if s.count == 64 && s.allSatisfy({ $0.isHexDigit }) {
            return true
        }
        return false
    }
}
