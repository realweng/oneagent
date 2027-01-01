using System.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace OneAgent.Windows.Terminal;

public sealed partial class TerminalView : UserControl
{
    private const int MaxOutputChars = 200_000;
    private readonly TerminalEmulator _emulator = new();
    private readonly DispatcherTimer _resizeTimer;
    private ConPtySession? _session;
    private string _workingDirectory = "";
    private short _cols = 100;
    private short _rows = 30;
    private short _pendingCols = 100;
    private short _pendingRows = 30;
    private bool _hasPendingResize;

    public event EventHandler? CloseRequested;

    public TerminalView()
    {
        InitializeComponent();
        _resizeTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(160) };
        _resizeTimer.Tick += (_, _) =>
        {
            _resizeTimer.Stop();
            if (!_hasPendingResize)
            {
                return;
            }
            _hasPendingResize = false;
            ApplyTerminalSize(_pendingCols, _pendingRows);
        };
        SizeChanged += (_, _) => OnViewSizeChanged();
        Loaded += (_, _) => ApplyLocalization();
    }

    public void ApplyLocalization()
    {
        PtyActiveText.Text = Services.Localization.Get("PtyActiveChip.Text");
    }

    public void Start(string workingDirectory)
    {
        _workingDirectory = workingDirectory;
        Stop();
        try
        {
            ComputeTerminalSize(out var cols, out var rows);
            _cols = cols;
            _rows = rows;
            _pendingCols = cols;
            _pendingRows = rows;
            _hasPendingResize = false;
            _emulator.Reset();
            _session = new ConPtySession(workingDirectory, cols, rows);
            _session.OutputReceived += OnOutput;
            OutputBox.Text = "";
            PtyActiveChip.Visibility = Visibility.Visible;
            ApplyLocalization();
            _ = DispatcherQueue.TryEnqueue(() => ApplyTerminalSize(_cols, _rows));
        }
        catch
        {
            _session = null;
            PtyActiveChip.Visibility = Visibility.Collapsed;
            OutputBox.Text = Services.Localization.Get("TerminalStartFailed");
        }
    }

    private void OnViewSizeChanged()
    {
        var session = _session;
        if (session == null)
        {
            return;
        }
        ComputeTerminalSize(out var cols, out var rows);
        if (cols == _pendingCols && rows == _pendingRows && !_hasPendingResize)
        {
            if (cols == _cols && rows == _rows)
            {
                return;
            }
        }
        _pendingCols = cols;
        _pendingRows = rows;
        _hasPendingResize = true;
        // Debounce rapid layout changes (window drag, terminal dock animation) into one ConPTY resize.
        _resizeTimer.Stop();
        _resizeTimer.Start();
    }

    private void ComputeTerminalSize(out short cols, out short rows)
    {
        var width = OutputBox.ActualWidth > 0 ? OutputBox.ActualWidth : Math.Max(ActualWidth, 120);
        var height = OutputBox.ActualHeight > 0 ? OutputBox.ActualHeight : Math.Max(ActualHeight - 66, 80);
        cols = (short)Math.Clamp((int)((width - 4) / 7.4), 20, 240);
        rows = (short)Math.Clamp((int)((height - 4) / 16.0), 4, 80);
    }

    private void ApplyTerminalSize(short cols, short rows)
    {
        var session = _session;
        if (session == null)
        {
            return;
        }
        if (cols == _cols && rows == _rows)
        {
            return;
        }
        _cols = cols;
        _rows = rows;
        session.Resize(cols, rows);
    }

    public void Stop()
    {
        _resizeTimer.Stop();
        _hasPendingResize = false;
        var session = _session;
        _session = null;
        PtyActiveChip.Visibility = Visibility.Collapsed;
        if (session != null)
        {
            session.OutputReceived -= OnOutput;
            try
            {
                session.Dispose();
            }
            catch
            {
                // Terminal teardown is best effort.
            }
        }
    }

    private void OnOutput(string chunk)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_session == null)
            {
                return;
            }
            _emulator.Process(chunk);
            OutputBox.Text = _emulator.GetText(MaxOutputChars);
            OutputBox.SelectionStart = OutputBox.Text.Length;
        });
    }

    private void CloseButton_Click(object sender, RoutedEventArgs e)
    {
        CloseRequested?.Invoke(this, EventArgs.Empty);
    }

    private void InputBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key != VirtualKey.Enter)
        {
            return;
        }
        var line = InputBox.Text;
        InputBox.Text = "";
        var session = _session;
        if (session != null)
        {
            _ = session.WriteAsync(line + "\r\n");
        }
        e.Handled = true;
    }
}

/// <summary>
/// Minimal VT/ANSI line emulator for ConPTY output: consumes CSI/OSC/control sequences and applies
/// CR overwrite semantics so progress output does not render raw escape codes in the dock.
/// </summary>
internal sealed class TerminalEmulator
{
    private enum EscapeState
    {
        Normal,
        Esc,
        Csi,
        Osc,
        OscEsc,
        Charset,
    }

    private readonly List<char> _line = new();
    private readonly List<string> _lines = new();
    private readonly StringBuilder _csi = new();
    private EscapeState _state = EscapeState.Normal;
    private int _cursor;

    public void Reset()
    {
        _line.Clear();
        _lines.Clear();
        _csi.Clear();
        _state = EscapeState.Normal;
        _cursor = 0;
    }

    public void Process(string chunk)
    {
        if (string.IsNullOrEmpty(chunk))
        {
            return;
        }
        foreach (var ch in chunk)
        {
            Handle(ch);
        }
    }

    public string GetText(int maxChars)
    {
        var sb = new StringBuilder();
        foreach (var line in _lines)
        {
            sb.Append(line).Append('\n');
        }
        sb.Append(new string(_line.ToArray()));
        var text = sb.ToString();
        if (text.Length > maxChars)
        {
            text = text[^maxChars..];
            var firstLine = text.IndexOf('\n');
            if (firstLine >= 0 && firstLine < 200)
            {
                text = text[(firstLine + 1)..];
            }
        }
        return text;
    }

    private void Handle(char ch)
    {
        switch (_state)
        {
            case EscapeState.Esc:
                if (ch == '[')
                {
                    _csi.Clear();
                    _state = EscapeState.Csi;
                }
                else if (ch == ']')
                {
                    _state = EscapeState.Osc;
                }
                else if (ch == '(' || ch == ')')
                {
                    _state = EscapeState.Charset;
                }
                else
                {
                    _state = EscapeState.Normal;
                }
                return;
            case EscapeState.Charset:
                _state = EscapeState.Normal;
                return;
            case EscapeState.Csi:
                if (ch >= 0x40 && ch <= 0x7E)
                {
                    // Consume all CSI final bytes (cursor moves, clear, SGR colors, private modes, etc.).
                    _state = EscapeState.Normal;
                    return;
                }
                if (_csi.Length < 64)
                {
                    _csi.Append(ch);
                }
                return;
            case EscapeState.Osc:
                if (ch == '\x07')
                {
                    _state = EscapeState.Normal;
                }
                else if (ch == '\x1b')
                {
                    _state = EscapeState.OscEsc;
                }
                return;
            case EscapeState.OscEsc:
                if (ch == '\\')
                {
                    _state = EscapeState.Normal;
                }
                else if (ch != '\x1b')
                {
                    _state = EscapeState.Osc;
                }
                return;
        }

        if (ch == '\x1b')
        {
            _state = EscapeState.Esc;
            return;
        }
        if (ch == '\r')
        {
            _cursor = 0;
            return;
        }
        if (ch == '\n')
        {
            _lines.Add(new string(_line.ToArray()));
            _line.Clear();
            _cursor = 0;
            if (_lines.Count > 4000)
            {
                _lines.RemoveRange(0, 1000);
            }
            return;
        }
        if (ch == '\b')
        {
            if (_cursor > 0)
            {
                _cursor--;
            }
            return;
        }
        if (ch == '\t')
        {
            var next = ((_cursor / 8) + 1) * 8;
            while (_cursor < next)
            {
                PutChar(' ');
            }
            return;
        }
        if (ch < 0x20 || ch == 0x7f)
        {
            return;
        }
        PutChar(ch);
    }

    private void PutChar(char ch)
    {
        while (_line.Count < _cursor)
        {
            _line.Add(' ');
        }
        if (_cursor < _line.Count)
        {
            _line[_cursor] = ch;
        }
        else
        {
            _line.Add(ch);
        }
        _cursor++;
    }
}
