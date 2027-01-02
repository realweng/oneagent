using System.Diagnostics;
using System.IO.Pipes;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;

namespace OneAgent.Windows.Services;

public sealed class DaemonPaths
{
    public string DataDir { get; init; } = "";
    public string RunDir { get; init; } = "";
    public string PipePath { get; init; } = "";
    public string BootTokenPath { get; init; } = "";
    public string LockPath { get; init; } = "";
    public string SessionScope { get; init; } = "";

    /// Mirrors Go `platform.SessionScopeKey` / Swift / C++ byte-wise sanitization.
    public static string SessionScopeKey()
    {
        var overrideValue = (Environment.GetEnvironmentVariable("ONEAGENT_SESSION_ID") ?? "").Trim();
        if (!string.IsNullOrEmpty(overrideValue))
        {
            var overrideKey = SanitizeSessionKey("custom-" + overrideValue);
            if (!string.IsNullOrEmpty(overrideKey))
            {
                return overrideKey;
            }
        }
        try
        {
            var sessionId = Process.GetCurrentProcess().SessionId;
            var key = SanitizeSessionKey("win-" + sessionId);
            if (!string.IsNullOrEmpty(key))
            {
                return key;
            }
        }
        catch
        {
            // Fall back to legacy per-user paths when the session ID is unavailable.
        }
        return "";
    }

    private static string SanitizeSessionKey(string raw)
    {
        var trimmed = raw.Trim();
        if (trimmed.Length == 0)
        {
            return "";
        }
        var input = Encoding.UTF8.GetBytes(trimmed);
        var output = new StringBuilder(Math.Min(input.Length, 64));
        for (var i = 0; i < input.Length && output.Length < 64; i++)
        {
            var b = input[i];
            var allowed = (b >= (byte)'a' && b <= (byte)'z')
                || (b >= (byte)'A' && b <= (byte)'Z')
                || (b >= (byte)'0' && b <= (byte)'9')
                || b == (byte)'.' || b == (byte)'_' || b == (byte)'-';
            output.Append(allowed ? (char)b : '-');
        }
        if (output.Length == 0)
        {
            return "";
        }
        var key = output.ToString();
        return key == "." || key == ".." ? "" : key;
    }

    public static DaemonPaths Resolve()
    {
        var overrideDir = Environment.GetEnvironmentVariable("ONEAGENT_DATA_DIR");
        // Go treats any non-empty override (including whitespace-only) as set.
        var hasOverride = !string.IsNullOrEmpty(overrideDir);
        var scope = hasOverride ? "" : SessionScopeKey();
        var localAppData = Environment.GetEnvironmentVariable("LOCALAPPDATA");
        if (string.IsNullOrWhiteSpace(localAppData))
        {
            localAppData = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
                "AppData",
                "Local");
        }
        var baseDataDir = Path.Combine(localAppData, "OneAgent");
        var dataDir = hasOverride
            ? overrideDir!
            : (string.IsNullOrEmpty(scope)
                ? baseDataDir
                : Path.Combine(baseDataDir, "sessions", scope));
        var runDir = hasOverride
            ? NamedPipeIpcClient.JoinWindowsPath(overrideDir!, "run")
            : Path.Combine(dataDir, "run");
        string pipePath;
        if (hasOverride)
        {
            // Match Go's platform.DefaultRuntimePaths override contract: the daemon
            // maps the cleaned data-dir socket path through normalizePipeName into a
            // deterministic per-data-dir test pipe instead of the per-user SID pipe.
            var endpoint = NamedPipeIpcClient.JoinWindowsPath(runDir, "oneagentd.sock");
            pipePath = @"\\.\pipe\" + NamedPipeIpcClient.ToPipeName(endpoint);
        }
        else
        {
            var sid = "";
            try
            {
                sid = WindowsIdentity.GetCurrent().User?.Value ?? "";
            }
            catch
            {
                sid = "";
            }
            if (string.IsNullOrEmpty(sid))
            {
                pipePath = string.IsNullOrEmpty(scope)
                    ? @"\\.\pipe\oneagentd"
                    : @"\\.\pipe\oneagentd-" + scope;
            }
            else if (string.IsNullOrEmpty(scope))
            {
                pipePath = @"\\.\pipe\oneagentd-" + sid;
            }
            else
            {
                pipePath = @"\\.\pipe\oneagentd-" + sid + "-" + scope;
            }
        }
        return new DaemonPaths
        {
            DataDir = dataDir,
            RunDir = runDir,
            PipePath = pipePath,
            BootTokenPath = hasOverride
                ? NamedPipeIpcClient.JoinWindowsPath(runDir, "ipc_boot_token")
                : Path.Combine(runDir, "ipc_boot_token"),
            LockPath = hasOverride
                ? NamedPipeIpcClient.JoinWindowsPath(runDir, "oneagentd.lock")
                : Path.Combine(runDir, "oneagentd.lock"),
            SessionScope = scope,
        };
    }
}

public sealed class DaemonLauncher
{
    private static readonly Regex TokenPattern = new("^[0-9a-fA-F]{32,256}$", RegexOptions.Compiled);

    public DaemonPaths Paths { get; } = DaemonPaths.Resolve();

    public int DaemonPid { get; private set; }

    public string ResolveDaemonBinary()
    {
        foreach (var envName in new[] { "ONEAGENT_BIN", "ONEAGENT_DAEMON_PATH" })
        {
            var configured = Environment.GetEnvironmentVariable(envName);
            if (!string.IsNullOrWhiteSpace(configured) && File.Exists(configured))
            {
                return configured!;
            }
        }
        var baseDir = AppContext.BaseDirectory;
        var relativeCandidates = new[]
        {
            Path.Combine(baseDir, "oneagent.exe"),
            Path.Combine(baseDir, "..", "oneagent.exe"),
            Path.Combine(baseDir, "..", "bin", "windows", "oneagent.exe"),
            Path.Combine(baseDir, "..", "..", "oneagent.exe"),
        };
        foreach (var candidate in relativeCandidates)
        {
            try
            {
                var full = Path.GetFullPath(candidate);
                if (File.Exists(full))
                {
                    return full;
                }
            }
            catch
            {
                // Ignore malformed candidate paths.
            }
        }
        var pathVar = Environment.GetEnvironmentVariable("PATH") ?? "";
        foreach (var dir in pathVar.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            foreach (var name in new[] { "oneagent.exe" })
            {
                try
                {
                    var candidate = Path.Combine(dir.Trim(), name);
                    if (File.Exists(candidate))
                    {
                        return candidate;
                    }
                }
                catch
                {
                    // Ignore invalid PATH entries.
                }
            }
        }
        return "";
    }

    public bool ReadBootToken(out string token, out string error)
    {
        token = "";
        error = "";
        var path = Paths.BootTokenPath;
        try
        {
            if (!File.Exists(path))
            {
                error = Localization.Get("ErrorDaemonTokenMissing");
                return false;
            }
            var info = new FileInfo(path);
            if ((info.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                error = Localization.Get("ErrorDaemonTokenInvalid");
                return false;
            }
            if (info.Length <= 0 || info.Length > 1024)
            {
                error = Localization.Get("ErrorDaemonTokenInvalid");
                return false;
            }
            var raw = File.ReadAllText(path).Trim();
            if (!TokenPattern.IsMatch(raw))
            {
                error = Localization.Get("ErrorDaemonTokenInvalid");
                return false;
            }
            token = raw;
            return true;
        }
        catch
        {
            error = Localization.Get("ErrorDaemonTokenInvalid");
            return false;
        }
    }

    public async Task<bool> EnsureRunningAsync(bool debug, int timeoutMs, CancellationToken ct)
    {
        if (await PipeReachableAsync(250, ct) && File.Exists(Paths.BootTokenPath))
        {
            return true;
        }
        var binary = ResolveDaemonBinary();
        if (string.IsNullOrEmpty(binary))
        {
            return false;
        }
        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = binary,
                Arguments = debug ? "daemon --debug" : "daemon",
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = Path.GetDirectoryName(binary) ?? Paths.DataDir,
            };
            if (debug)
            {
                psi.Environment["ONEAGENT_DEBUG"] = "1";
            }
            else
            {
                psi.Environment.Remove("ONEAGENT_DEBUG");
            }
            var process = Process.Start(psi);
            if (process == null)
            {
                return false;
            }
            DaemonPid = process.Id;
        }
        catch
        {
            return false;
        }
        var deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        while (DateTime.UtcNow < deadline && !ct.IsCancellationRequested)
        {
            if (File.Exists(Paths.BootTokenPath) && await PipeReachableAsync(150, ct))
            {
                return true;
            }
            try
            {
                await Task.Delay(60, ct);
            }
            catch (OperationCanceledException)
            {
                return false;
            }
        }
        return false;
    }

    private async Task<bool> PipeReachableAsync(int timeoutMs, CancellationToken ct)
    {
        try
        {
            var pipeName = NamedPipeIpcClient.ToPipeName(Paths.PipePath);
            using var probe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
            var connectTask = probe.ConnectAsync(Math.Max(1, timeoutMs));
            if (ct.CanBeCanceled)
            {
                await connectTask.WaitAsync(ct);
            }
            else
            {
                await connectTask;
            }
            return true;
        }
        catch
        {
            return false;
        }
    }
}
