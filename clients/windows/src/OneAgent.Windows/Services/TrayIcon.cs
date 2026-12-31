using System.ComponentModel;
using System.Runtime.InteropServices;

namespace OneAgent.Windows.Services;

/// <summary>
/// Native Win32 notification-area icon using the OneAgent.ico brand asset.
/// Implemented with Shell_NotifyIconW + a message-only window so the WinUI 3
/// client does not depend on a third-party tray package or WebView host.
/// </summary>
public sealed class TrayIcon : IDisposable
{
    private const uint WmTrayCallback = 0x8001;
    private const uint WmLeftButtonUp = 0x0202;
    private const uint WmLeftButtonDoubleClick = 0x0203;
    private const uint WmRightButtonUp = 0x0205;
    private const uint NimAdd = 0;
    private const uint NimDelete = 2;
    private const uint NifMessage = 0x00000001;
    private const uint NifIcon = 0x00000002;
    private const uint NifTip = 0x00000004;
    private const uint ImageIcon = 1;
    private const uint LrLoadFromFile = 0x00000010;
    private const uint TpmRightButton = 0x0002;
    private const uint TpmReturnCmd = 0x0100;
    private static readonly IntPtr HwndMessage = new(-3);

    private readonly WndProcDelegate _wndProcDelegate;
    private readonly string _className;
    private readonly IntPtr _hInstance;
    private readonly IntPtr _hIcon;
    private readonly bool _ownsIcon;
    private IntPtr _hWnd;
    private bool _disposed;
    private bool _added;

    public event Action? ShowRequested;
    public event Action? ExitRequested;

    public TrayIcon(string iconPath)
    {
        _wndProcDelegate = WndProc;
        _className = "OneAgentTrayWindow_" + Guid.NewGuid().ToString("N");
        _hInstance = GetModuleHandleW(null);
        var wc = new WndClassEx
        {
            cbSize = (uint)Marshal.SizeOf<WndClassEx>(),
            lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_wndProcDelegate),
            hInstance = _hInstance,
            lpszClassName = _className,
        };
        if (RegisterClassExW(ref wc) == 0)
        {
            throw new Win32Exception(Marshal.GetLastWin32Error(), "RegisterClassExW failed");
        }
        _hWnd = CreateWindowExW(
            0,
            _className,
            "OneAgent",
            0,
            0,
            0,
            0,
            0,
            HwndMessage,
            IntPtr.Zero,
            _hInstance,
            IntPtr.Zero);
        if (_hWnd == IntPtr.Zero)
        {
            UnregisterClassW(_className, _hInstance);
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateWindowExW failed for tray icon");
        }
        var cx = GetSystemMetrics(49);
        var cy = GetSystemMetrics(50);
        if (cx <= 0)
        {
            cx = 16;
        }
        if (cy <= 0)
        {
            cy = 16;
        }
        _hIcon = File.Exists(iconPath)
            ? LoadImageW(IntPtr.Zero, iconPath, ImageIcon, cx, cy, LrLoadFromFile)
            : IntPtr.Zero;
        _ownsIcon = _hIcon != IntPtr.Zero;
        if (_hIcon == IntPtr.Zero)
        {
            _hIcon = LoadIconW(IntPtr.Zero, new IntPtr(32512));
        }
        var data = BuildNotifyData();
        if (!Shell_NotifyIconW(NimAdd, ref data))
        {
            CleanupWindow();
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Shell_NotifyIconW(NIM_ADD) failed");
        }
        _added = true;
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }
        _disposed = true;
        if (_added)
        {
            var data = BuildNotifyData();
            Shell_NotifyIconW(NimDelete, ref data);
            _added = false;
        }
        CleanupWindow();
        GC.KeepAlive(_wndProcDelegate);
    }

    private NotifyIconData BuildNotifyData()
    {
        return new NotifyIconData
        {
            cbSize = (uint)Marshal.SizeOf<NotifyIconData>(),
            hWnd = _hWnd,
            uID = 1,
            uFlags = NifMessage | NifIcon | NifTip,
            uCallbackMessage = WmTrayCallback,
            hIcon = _hIcon,
            szTip = "OneAgent",
            szInfo = "",
            szInfoTitle = "",
        };
    }

    private IntPtr WndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == WmTrayCallback)
        {
            var ev = (uint)(lParam.ToInt64() & 0xFFFF);
            if (ev == WmLeftButtonUp || ev == WmLeftButtonDoubleClick)
            {
                try
                {
                    ShowRequested?.Invoke();
                }
                catch
                {
                    // Tray callbacks are isolated from the message loop.
                }
                return IntPtr.Zero;
            }
            if (ev == WmRightButtonUp)
            {
                ShowContextMenu(hWnd);
                return IntPtr.Zero;
            }
        }
        return DefWindowProcW(hWnd, msg, wParam, lParam);
    }

    private void ShowContextMenu(IntPtr hWnd)
    {
        if (!GetCursorPos(out var pt))
        {
            return;
        }
        var menu = CreatePopupMenu();
        if (menu == IntPtr.Zero)
        {
            return;
        }
        try
        {
            AppendMenuW(menu, 0, new UIntPtr(1), Localization.Get("TrayShow"));
            AppendMenuW(menu, 0, new UIntPtr(2), Localization.Get("TrayExit"));
            SetForegroundWindow(hWnd);
            var cmd = TrackPopupMenu(menu, TpmReturnCmd | TpmRightButton, pt.X, pt.Y, 0, hWnd, IntPtr.Zero);
            PostMessageW(hWnd, 0, IntPtr.Zero, IntPtr.Zero);
            if (cmd == 1)
            {
                try
                {
                    ShowRequested?.Invoke();
                }
                catch
                {
                    // Isolated.
                }
            }
            else if (cmd == 2)
            {
                try
                {
                    ExitRequested?.Invoke();
                }
                catch
                {
                    // Isolated.
                }
            }
        }
        finally
        {
            DestroyMenu(menu);
        }
    }

    private void CleanupWindow()
    {
        if (_hWnd != IntPtr.Zero)
        {
            DestroyWindow(_hWnd);
            _hWnd = IntPtr.Zero;
        }
        if (_ownsIcon && _hIcon != IntPtr.Zero)
        {
            DestroyIcon(_hIcon);
        }
        if (!string.IsNullOrEmpty(_className))
        {
            UnregisterClassW(_className, _hInstance);
        }
    }

    private delegate IntPtr WndProcDelegate(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WndClassEx
    {
        public uint cbSize;
        public uint style;
        public IntPtr lpfnWndProc;
        public int cbClsExtra;
        public int cbWndExtra;
        public IntPtr hInstance;
        public IntPtr hIcon;
        public IntPtr hCursor;
        public IntPtr hbrBackground;
        public string? lpszMenuName;
        public string lpszClassName;
        public IntPtr hIconSm;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NotifyIconData
    {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public IntPtr hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string szTip;
        public uint dwState;
        public uint dwStateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string szInfo;
        public uint uTimeoutOrVersion;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
        public string szInfoTitle;
        public uint dwInfoFlags;
        public Guid guidItem;
        public IntPtr hBalloonIcon;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Point
    {
        public int X;
        public int Y;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern bool Shell_NotifyIconW(uint dwMessage, ref NotifyIconData lpData);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern ushort RegisterClassExW(ref WndClassEx lpwcx);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateWindowExW(
        uint dwExStyle,
        string lpClassName,
        string lpWindowName,
        uint dwStyle,
        int x,
        int y,
        int nWidth,
        int nHeight,
        IntPtr hWndParent,
        IntPtr hMenu,
        IntPtr hInstance,
        IntPtr lpParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr DefWindowProcW(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool DestroyWindow(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool UnregisterClassW(string lpClassName, IntPtr hInstance);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr LoadImageW(IntPtr hinst, string name, uint type, int cx, int cy, uint fuLoad);

    [DllImport("user32.dll")]
    private static extern IntPtr LoadIconW(IntPtr hInstance, IntPtr lpIconName);

    [DllImport("user32.dll")]
    private static extern bool DestroyIcon(IntPtr hIcon);

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int nIndex);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr GetModuleHandleW(string? lpModuleName);

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out Point lpPoint);

    [DllImport("user32.dll")]
    private static extern IntPtr CreatePopupMenu();

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool AppendMenuW(IntPtr hMenu, uint uFlags, UIntPtr uIDNewItem, string lpNewItem);

    [DllImport("user32.dll")]
    private static extern int TrackPopupMenu(IntPtr hMenu, uint uFlags, int x, int y, int nReserved, IntPtr hWnd, IntPtr prcRect);

    [DllImport("user32.dll")]
    private static extern bool DestroyMenu(IntPtr hMenu);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool PostMessageW(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
}
