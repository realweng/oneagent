using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using OneAgent.Windows.Services;

namespace OneAgent.Windows;

public sealed partial class SettingsDialog : ContentDialog
{
    private bool _initializing;

    public event Action<string>? ThemeSelected;
    public event Action<string>? LanguageSelected;
    public event Action<bool>? DebugToggled;

    public SettingsDialog()
    {
        InitializeComponent();
    }

    public void Configure(SettingsStore settings)
    {
        _initializing = true;
        DebugToggle.IsOn = settings.EffectiveDebugEnabled;
        _initializing = false;
    }

    private void LightButton_Click(object sender, RoutedEventArgs e)
    {
        ThemeSelected?.Invoke("light");
    }

    private void DarkButton_Click(object sender, RoutedEventArgs e)
    {
        ThemeSelected?.Invoke("dark");
    }

    private void EnglishButton_Click(object sender, RoutedEventArgs e)
    {
        LanguageSelected?.Invoke("en-US");
    }

    private void ChineseButton_Click(object sender, RoutedEventArgs e)
    {
        LanguageSelected?.Invoke("zh-CN");
    }

    private void DebugToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_initializing)
        {
            return;
        }
        DebugToggled?.Invoke(DebugToggle.IsOn);
    }
}
