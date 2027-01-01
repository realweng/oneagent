using System.Text.RegularExpressions;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace OneAgent.Windows.Terminal;

public sealed partial class TerminalView : UserControl
{
    private const int MaxOutputChars = 200_000;
    private static readonly Regex AnsiRegex = new(
        @"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\-_])",
        RegexOptions.Compiled);
    private ConPtySession? _session;
    private string _workingDirectory = "";
    private short _cols = 100;
    private short _rows = 30;

    public event EventHandler? CloseRequested;

    public TerminalView()
    {
        InitializeComponent();
        SizeChanged += (_, _) => ApplyTerminalSize(false);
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
            _session = new ConPtySession(workingDirectory, cols, rows);
            _session.OutputReceived += OnOutput;
            OutputBox.Text = "";
            _ = DispatcherQueue.TryEnqueue(() => ApplyTerminalSize(true));
        }
        catch
        {
            OutputBox.Text = Services.Localization.Get("TerminalStartFailed");
        }
    }

    private void ComputeTerminalSize(out short cols, out short rows)
    {
        var width = OutputBox.ActualWidth > 0 ? OutputBox.ActualWidth : Math.Max(ActualWidth, 120);
        var height = OutputBox.ActualHeight > 0 ? OutputBox.ActualHeight : Math.Max(ActualHeight - 66, 80);
        cols = (short)Math.Clamp((int)((width - 4) / 7.4), 20, 240);
        rows = (short)Math.Clamp((int)((height - 4) / 16.0), 4, 80);
    }

    private void ApplyTerminalSize(bool force)
    {
        var session = _session;
        if (session == null)
        {
            return;
        }
        ComputeTerminalSize(out var cols, out var rows);
        if (!force && cols == _cols && rows == _rows)
        {
            return;
        }
        _cols = cols;
        _rows = rows;
        session.Resize(cols, rows);
    }

    private static string SanitizeTerminalOutput(string chunk)
    {
        var clean = AnsiRegex.Replace(chunk, "");
        clean = clean.Replace("\r\n", "\n").Replace("\r", "").Replace("\b", "");
        return clean;
    }

    public void Stop()
    {
        var session = _session;
        _session = null;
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
            var combined = OutputBox.Text + SanitizeTerminalOutput(chunk);
            if (combined.Length > MaxOutputChars)
            {
                combined = combined[^MaxOutputChars..];
            }
            OutputBox.Text = combined;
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
