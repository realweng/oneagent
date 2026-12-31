using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace OneAgent.Windows.Terminal;

/// <summary>
/// Minimal ConPTY host: creates an anonymous pipe pair, binds a pseudoconsole,
/// launches the child shell with PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, and pumps
/// UTF-8 output back to the native terminal panel. No TCP or WebView involved.
/// </summary>
public sealed class ConPtySession : IDisposable
{
    private const uint ProcThreadAttributePseudoConsole = 0x00020016;
    private const uint ExtendedStartupInfoPresent = 0x00080000;
    private const uint CreateUnicodeEnvironment = 0x00000400;

    private readonly object _gate = new();
    private readonly object _writeGate = new();
    private IntPtr _hPC;
    private IntPtr _hProcess;
    private FileStream? _input;
    private FileStream? _output;
    private CancellationTokenSource? _cts;
    private Task? _readTask;
    private bool _disposed;

    public event Action<string>? OutputReceived;
    public event Action? Exited;

    public ConPtySession(string? workingDirectory, short cols = 100, short rows = 30)
    {
        StartProcess(workingDirectory, cols, rows);
    }

    public Task WriteAsync(string text)
    {
        return Task.Run(() =>
        {
            lock (_writeGate)
            {
                if (_disposed || _input == null)
                {
                    return;
                }
                try
                {
                    var bytes = Encoding.UTF8.GetBytes(text);
                    _input.Write(bytes, 0, bytes.Length);
                    _input.Flush();
                }
                catch
                {
                    // The shell may have exited; input failures are non-fatal.
                }
            }
        });
    }

    public void Resize(short cols, short rows)
    {
        lock (_gate)
        {
            if (_disposed || _hPC == IntPtr.Zero)
            {
                return;
            }
            try
            {
                ResizePseudoConsole(_hPC, new Coord { X = cols, Y = rows });
            }
            catch
            {
                // Resizing is best effort.
            }
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
        }
        try
        {
            _cts?.Cancel();
        }
        catch
        {
            // Ignore cancellation races.
        }
        IntPtr hpc;
        lock (_gate)
        {
            hpc = _hPC;
            _hPC = IntPtr.Zero;
        }
        if (hpc != IntPtr.Zero)
        {
            try
            {
                ClosePseudoConsole(hpc);
            }
            catch
            {
                // Ignore teardown races.
            }
        }
        lock (_writeGate)
        {
            try
            {
                _input?.Dispose();
            }
            catch
            {
                // Ignore pipe teardown races.
            }
            _input = null;
        }
        try
        {
            _output?.Dispose();
        }
        catch
        {
            // Ignore pipe teardown races.
        }
        _output = null;
        if (_hProcess != IntPtr.Zero)
        {
            CloseHandle(_hProcess);
            _hProcess = IntPtr.Zero;
        }
        _cts?.Dispose();
    }

    private void StartProcess(string? workingDirectory, short cols, short rows)
    {
        if (!CreatePipe(out var hInRead, out var hInWrite, IntPtr.Zero, 0))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CreatePipe(input) failed");
        }
        if (!CreatePipe(out var hOutRead, out var hOutWrite, IntPtr.Zero, 0))
        {
            CloseHandle(hInRead);
            CloseHandle(hInWrite);
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CreatePipe(output) failed");
        }
        var hr = CreatePseudoConsole(new Coord { X = cols, Y = rows }, hInRead, hOutWrite, 0, out _hPC);
        CloseHandle(hInRead);
        CloseHandle(hOutWrite);
        if (hr != 0)
        {
            CloseHandle(hInWrite);
            CloseHandle(hOutRead);
            throw Marshal.GetExceptionForHR(hr) ?? new InvalidOperationException("CreatePseudoConsole failed: " + hr);
        }
        var attributeListSize = IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref attributeListSize);
        if (attributeListSize == IntPtr.Zero)
        {
            CleanupPartial(hInWrite, hOutRead);
            throw new Win32Exception(Marshal.GetLastWin32Error(), "InitializeProcThreadAttributeList(size) failed");
        }
        var attributeList = Marshal.AllocHGlobal(attributeListSize);
        try
        {
            if (!InitializeProcThreadAttributeList(attributeList, 1, 0, ref attributeListSize))
            {
                CleanupPartial(hInWrite, hOutRead);
                throw new Win32Exception(Marshal.GetLastWin32Error(), "InitializeProcThreadAttributeList failed");
            }
            try
            {
                if (!UpdateProcThreadAttribute(
                        attributeList,
                        0,
                        (IntPtr)ProcThreadAttributePseudoConsole,
                        _hPC,
                        (IntPtr)IntPtr.Size,
                        IntPtr.Zero,
                        IntPtr.Zero))
                {
                    CleanupPartial(hInWrite, hOutRead);
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "UpdateProcThreadAttribute failed");
                }
                var startupInfo = new StartupInfoEx();
                startupInfo.StartupInfo.cb = Marshal.SizeOf<StartupInfoEx>();
                startupInfo.lpAttributeList = attributeList;

                var comspec = Environment.GetEnvironmentVariable("COMSPEC");
                if (string.IsNullOrWhiteSpace(comspec))
                {
                    comspec = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
                }
                var commandLine = new StringBuilder("\"" + comspec + "\"");
                var cwd = !string.IsNullOrWhiteSpace(workingDirectory) && Directory.Exists(workingDirectory)
                    ? workingDirectory
                    : null;
                var created = CreateProcessW(
                    null,
                    commandLine,
                    IntPtr.Zero,
                    IntPtr.Zero,
                    false,
                    ExtendedStartupInfoPresent | CreateUnicodeEnvironment,
                    IntPtr.Zero,
                    cwd,
                    ref startupInfo,
                    out var processInfo);
                if (!created)
                {
                    CleanupPartial(hInWrite, hOutRead);
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateProcessW failed for ConPTY shell");
                }
                _hProcess = processInfo.hProcess;
                if (processInfo.hThread != IntPtr.Zero)
                {
                    CloseHandle(processInfo.hThread);
                }
            }
            finally
            {
                DeleteProcThreadAttributeList(attributeList);
            }
        }
        finally
        {
            Marshal.FreeHGlobal(attributeList);
        }
        _input = new FileStream(new SafeFileHandle(hInWrite, true), FileAccess.Write, 4096, false);
        _output = new FileStream(new SafeFileHandle(hOutRead, true), FileAccess.Read, 4096, false);
        _cts = new CancellationTokenSource();
        var token = _cts.Token;
        var output = _output;
        _readTask = Task.Run(() => ReadLoop(output, token));
    }

    private void CleanupPartial(IntPtr hInWrite, IntPtr hOutRead)
    {
        CloseHandle(hInWrite);
        CloseHandle(hOutRead);
        if (_hPC != IntPtr.Zero)
        {
            ClosePseudoConsole(_hPC);
            _hPC = IntPtr.Zero;
        }
    }

    private void ReadLoop(FileStream output, CancellationToken ct)
    {
        var buffer = new byte[4096];
        var chars = new char[4096];
        var decoder = Encoding.UTF8.GetDecoder();
        try
        {
            while (!ct.IsCancellationRequested)
            {
                var read = output.Read(buffer, 0, buffer.Length);
                if (read <= 0)
                {
                    break;
                }
                var count = decoder.GetChars(buffer, 0, read, chars, 0);
                if (count > 0)
                {
                    try
                    {
                        OutputReceived?.Invoke(new string(chars, 0, count));
                    }
                    catch
                    {
                        // UI listener failures must not kill the pump.
                    }
                }
            }
        }
        catch (IOException)
        {
            // Pseudoconsole closed.
        }
        catch (ObjectDisposedException)
        {
            // Terminal disposed.
        }
        catch (OperationCanceledException)
        {
            // Expected shutdown path.
        }
        finally
        {
            try
            {
                Exited?.Invoke();
            }
            catch
            {
                // Listener errors are ignored.
            }
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Coord
    {
        public short X;
        public short Y;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct StartupInfo
    {
        public int cb;
        public string? lpReserved;
        public string? lpDesktop;
        public string? lpTitle;
        public int dwX;
        public int dwY;
        public int dwXSize;
        public int dwYSize;
        public int dwXCountChars;
        public int dwYCountChars;
        public int dwFillAttribute;
        public int dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfoEx
    {
        public StartupInfo StartupInfo;
        public IntPtr lpAttributeList;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInformation
    {
        public IntPtr hProcess;
        public IntPtr hThread;
        public uint dwProcessId;
        public uint dwThreadId;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CreatePipe(out IntPtr hReadPipe, out IntPtr hWritePipe, IntPtr lpPipeAttributes, uint nSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern int CreatePseudoConsole(Coord size, IntPtr hInput, IntPtr hOutput, uint dwFlags, out IntPtr phPC);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern int ResizePseudoConsole(IntPtr hPC, Coord size);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern void ClosePseudoConsole(IntPtr hPC);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool InitializeProcThreadAttributeList(IntPtr lpAttributeList, int dwAttributeCount, int dwFlags, ref IntPtr lpSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool UpdateProcThreadAttribute(
        IntPtr lpAttributeList,
        uint dwFlags,
        IntPtr attribute,
        IntPtr lpValue,
        IntPtr cbSize,
        IntPtr lpPreviousValue,
        IntPtr lpReturnSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern void DeleteProcThreadAttributeList(IntPtr lpAttributeList);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CreateProcessW(
        string? lpApplicationName,
        StringBuilder lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string? lpCurrentDirectory,
        ref StartupInfoEx lpStartupInfo,
        out ProcessInformation lpProcessInformation);
}
