using Microsoft.UI.Xaml;
using OneAgent.Windows.Services;

namespace OneAgent.Windows;

public partial class App : Application
{
    private Window? _mainWindow;

    public App()
    {
        InitializeComponent();
        var paths = DaemonPaths.Resolve();
        var settings = SettingsStore.Load(paths.DataDir);
        Localization.SetLanguage(settings.Language);
        Diagnostics.Instance.Configure(settings.EffectiveDebugEnabled, paths.DataDir);
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _mainWindow = new MainWindow();
        _mainWindow.Activate();
    }
}
