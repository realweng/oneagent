using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace OneAgent.Windows.Terminal;

public sealed partial class TerminalView : UserControl
{
    private const int MaxOutputChars = 200_000;
    private ConPtySession? _session;
    private string _workingDirectory = "";

    public event EventHandler? CloseRequested;

    public TerminalView()
    {
        InitializeComponent();
    }

    public void Start(string workingDirectory)
    {
        _workingDirectory = workingDirectory;
        Stop();
        try
        {
            _session = new ConPtySession(workingDirectory, 100, 30);
            _session.OutputReceived += OnOutput;
            OutputBox.Text = "";
        }
        catch
        {
            OutputBox.Text = Services.Localization.Get("TerminalStartFailed");
        }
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
            var combined = OutputBox.Text + chunk;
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
