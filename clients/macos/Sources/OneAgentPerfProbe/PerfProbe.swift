import Darwin
import Dispatch
import Foundation
import OneAgentCore

/// Perf-gate probe: connects to a running Go daemon over UDS with `UDSIPCClient`
/// and measures sequential Swift↔Go `daemon.status` round-trip latency.
/// Runs with `ONEAGENT_DEBUG=1` so diagnostics overhead is included in the measurement.
@main
struct PerfProbe {
    static func main() async {
        var dataDir = ""
        var samples = 200
        var warmup = 20
        let args = CommandLine.arguments
        var index = 1
        while index < args.count {
            switch args[index] {
            case "--data-dir" where index + 1 < args.count:
                dataDir = args[index + 1]
                index += 1
            case "--samples" where index + 1 < args.count:
                samples = Int(args[index + 1]) ?? samples
                index += 1
            case "--warmup" where index + 1 < args.count:
                warmup = Int(args[index + 1]) ?? warmup
                index += 1
            default:
                break
            }
            index += 1
        }

        guard !dataDir.isEmpty, samples > 0 else {
            fputs("usage: OneAgentPerfProbe --data-dir <dir> [--samples N] [--warmup N]\n", stderr)
            exit(2)
        }

        let dirURL = URL(fileURLWithPath: dataDir, isDirectory: true)
        Diagnostics.configure(enabled: Diagnostics.envEnabled(), dataDir: dirURL)
        defer { Diagnostics.close() }

        let paths = RuntimePaths(dataDir: dirURL)
        let launcher = DaemonLauncher(paths: paths, autoRestart: false, debugEnabled: true)

        do {
            let client = try launcher.connectExisting()
            defer { client.close() }

            for _ in 0..<max(1, warmup) {
                _ = try client.callRawSync(method: "daemon.status")
            }

            var durations: [Double] = []
            durations.reserveCapacity(samples)
            for _ in 0..<samples {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = try client.callRawSync(method: "daemon.status")
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000.0
                durations.append(elapsed)
            }
            durations.sort()

            let payload: [String: Any] = [
                "samples": samples,
                "rtt_p50_ms": round3(percentile(durations, 0.50)),
                "rtt_p95_ms": round3(percentile(durations, 0.95)),
                "rtt_p99_ms": round3(percentile(durations, 0.99)),
                "rtt_max_ms": round3(durations.last ?? 0),
                "diagnostics_enabled": Diagnostics.isEnabled,
            ]
            let json = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            print(String(data: json, encoding: .utf8) ?? "{}")
        } catch {
            fputs("perf probe error: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        // Nearest-rank percentile.
        let rank = Int(ceil(fraction * Double(sorted.count))) - 1
        let clamped = min(max(rank, 0), sorted.count - 1)
        return sorted[clamped]
    }

    private static func round3(_ value: Double) -> Double {
        (value * 1000.0).rounded() / 1000.0
    }
}
