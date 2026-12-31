using System.Diagnostics;
using System.Diagnostics.Tracing;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace OneAgent.Windows.Services;

[EventSource(Name = "OneAgent-Windows")]
public sealed class OneAgentEventSource : EventSource
{
    public static OneAgentEventSource Log { get; } = new();

    [Event(1, Level = EventLevel.Informational)]
    public void IpcCall(string layer, string op, string traceId, double durMs, int bytesIn, int bytesOut, string errCode, int rssMb)
    {
        if (IsEnabled())
        {
            WriteEvent(1, layer, op, traceId, durMs, bytesIn, bytesOut, errCode, rssMb);
        }
    }

    [Event(2, Level = EventLevel.Informational)]
    public void MemorySample(double rssMb, double daemonRssMb)
    {
        if (IsEnabled())
        {
            WriteEvent(2, rssMb, daemonRssMb);
        }
    }
}

/// <summary>
/// Client diagnostics: ETW EventSource + structured JSONL at
/// %LOCALAPPDATA%\OneAgent\logs\windows-debug.jsonl.
/// When diagnostics are disabled every hot-path helper returns before allocating,
/// so no trace ids, timers, or strings are created. Boot tokens and secrets are
/// never passed to this class or written to the log.
/// </summary>
public sealed class Diagnostics
{
    public static Diagnostics Instance { get; } = new();

    private readonly object _writeLock = new();
    private volatile bool _enabled;
    private string _dataDir = "";

    public bool Enabled => _enabled;

    public string LogFilePath => Path.Combine(_dataDir, "logs", "windows-debug.jsonl");

    public void Configure(bool enabled, string dataDir)
    {
        _dataDir = dataDir;
        _enabled = enabled;
        if (enabled)
        {
            try
            {
                Directory.CreateDirectory(Path.Combine(dataDir, "logs"));
            }
            catch
            {
                // Diagnostics must never crash the client.
            }
        }
    }

    public string NewTraceId()
    {
        Span<byte> bytes = stackalloc byte[8];
        RandomNumberGenerator.Fill(bytes);
        return "trc_" + Convert.ToHexString(bytes).ToLowerInvariant();
    }

    public double CurrentProcessRssMb()
    {
        try
        {
            using var process = Process.GetCurrentProcess();
            return ReadRssMb(process.Handle);
        }
        catch
        {
            return -1;
        }
    }

    public double ProcessRssMb(int pid)
    {
        if (pid <= 0)
        {
            return -1;
        }
        try
        {
            using var process = Process.GetProcessById(pid);
            return ReadRssMb(process.Handle);
        }
        catch
        {
            return -1;
        }
    }

    public void RecordEvent(
        string layer,
        string op,
        string traceId,
        double durMs,
        int bytesIn,
        int bytesOut,
        string errCode,
        JsonObject? extra = null)
    {
        if (!_enabled)
        {
            return;
        }
        var rssMb = CurrentProcessRssMb();
        var payload = new JsonObject
        {
            ["ts_ms"] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
            ["source"] = "windows",
            ["layer"] = layer,
            ["trace_id"] = traceId,
            ["op"] = op,
            ["dur_ms"] = Math.Round(durMs, 3),
            ["bytes_in"] = bytesIn,
            ["bytes_out"] = bytesOut,
            ["err_code"] = errCode ?? "",
            ["rss_mb"] = rssMb,
        };
        if (extra != null)
        {
            foreach (var pair in extra)
            {
                if (pair.Key is "ipc_boot_token" or "token" or "secret")
                {
                    continue;
                }
                payload[pair.Key] = pair.Value?.DeepClone();
            }
        }
        try
        {
            var line = payload.ToJsonString();
            lock (_writeLock)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(LogFilePath)!);
                File.AppendAllText(LogFilePath, line + "\n", new UTF8Encoding(false));
            }
        }
        catch
        {
            // Logging is best effort.
        }
        try
        {
            OneAgentEventSource.Log.IpcCall(layer, op, traceId, durMs, bytesIn, bytesOut, errCode ?? "", (int)Math.Round(rssMb));
        }
        catch
        {
            // ETW provider failures must not affect IPC.
        }
    }

    public void RecordMemorySample(int daemonPid, string traceId)
    {
        if (!_enabled)
        {
            return;
        }
        var rssMb = CurrentProcessRssMb();
        var daemonRssMb = ProcessRssMb(daemonPid);
        var extra = new JsonObject
        {
            ["daemon_pid"] = daemonPid,
            ["daemon_rss_mb"] = daemonRssMb,
        };
        RecordEvent("windows.mem", "memory.sample", traceId, 0, 0, 0, "", extra);
        try
        {
            OneAgentEventSource.Log.MemorySample(rssMb, daemonRssMb);
        }
        catch
        {
            // ETW is best effort.
        }
    }

    private static double ReadRssMb(IntPtr processHandle)
    {
        try
        {
            if (GetProcessMemoryInfo(processHandle, out var counters, (uint)Marshal.SizeOf<ProcessMemoryCounters>()))
            {
                return Math.Round(counters.WorkingSetSize.ToUInt64() / 1048576.0, 2);
            }
        }
        catch
        {
            // Fall back below.
        }
        return -1;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessMemoryCounters
    {
        public uint cb;
        public uint PageFaultCount;
        public UIntPtr PeakWorkingSetSize;
        public UIntPtr WorkingSetSize;
        public UIntPtr QuotaPeakPagedPoolUsage;
        public UIntPtr QuotaPagedPoolUsage;
        public UIntPtr QuotaPeakNonPagedPoolUsage;
        public UIntPtr QuotaNonPagedPoolUsage;
        public UIntPtr PagefileUsage;
        public UIntPtr PeakPagefileUsage;
    }

    [DllImport("psapi.dll", SetLastError = true)]
    private static extern bool GetProcessMemoryInfo(IntPtr hProcess, out ProcessMemoryCounters counters, uint cb);
}
