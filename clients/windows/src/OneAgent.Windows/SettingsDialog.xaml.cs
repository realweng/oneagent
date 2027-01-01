using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using OneAgent.Windows.Services;

namespace OneAgent.Windows;

public sealed partial class SettingsDialog : ContentDialog
{
    private bool _initializing;
    private string _themeMode = "dark";
    private string _language = "en-US";

    public event Action<string>? ThemeSelected;
    public event Action<string>? LanguageSelected;
    public event Action<bool>? DebugToggled;

    public SettingsDialog()
    {
        InitializeComponent();
    }

    public void Configure(SettingsStore settings)
    {
        var envOverride = string.Equals(
            Environment.GetEnvironmentVariable("ONEAGENT_DEBUG"), "1", StringComparison.Ordinal);
        _initializing = true;
        DebugToggle.IsOn = settings.EffectiveDebugEnabled;
        DebugToggle.IsEnabled = !envOverride;
        DebugEnvHint.Visibility = envOverride ? Visibility.Visible : Visibility.Collapsed;
        _themeMode = settings.ThemeMode;
        _language = settings.Language;
        UpdateSelection();
        _initializing = false;
    }

    private void UpdateSelection()
    {
        ApplySelected(LightButton, _themeMode == "light");
        ApplySelected(DarkButton, _themeMode != "light");
        ApplySelected(EnglishButton, _language == "en-US");
        ApplySelected(ChineseButton, _language != "en-US");
    }

    private static void ApplySelected(Button button, bool selected)
    {
        if (selected)
        {
            button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        }
        else
        {
            button.ClearValue(Control.StyleProperty);
        }
    }

    private void LightButton_Click(object sender, RoutedEventArgs e)
    {
        _themeMode = "light";
        UpdateSelection();
        ThemeSelected?.Invoke("light");
    }

    private void DarkButton_Click(object sender, RoutedEventArgs e)
    {
        _themeMode = "dark";
        UpdateSelection();
        ThemeSelected?.Invoke("dark");
    }

    private void EnglishButton_Click(object sender, RoutedEventArgs e)
    {
        _language = "en-US";
        UpdateSelection();
        LanguageSelected?.Invoke("en-US");
    }

    private void ChineseButton_Click(object sender, RoutedEventArgs e)
    {
        _language = "zh-CN";
        UpdateSelection();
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
