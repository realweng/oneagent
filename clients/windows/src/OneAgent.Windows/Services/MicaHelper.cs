using System.Runtime.InteropServices;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace OneAgent.Windows.Services;

/// <summary>
/// Applies WinUI Mica backdrop and keeps the DWM title bar / backdrop attributes
/// synchronized with the Daylight Slate (light) and Obsidian Navy (dark) themes.
/// </summary>
public static class MicaHelper
{
    private const int DwmwaUseImmersiveDarkMode = 20;
    private const int DwmwaSystemBackdropType = 38;
    private const int DwmsbtMainWindowMica = 2;

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    public static void Apply(Window window, bool dark)
    {
        try
        {
            window.SystemBackdrop = new MicaBackdrop { Kind = MicaKind.Base };
        }
        catch
        {
            // Mica is unavailable on older Windows 10 builds; token surfaces remain usable.
        }
        try
        {
            var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(window);
            var darkMode = dark ? 1 : 0;
            DwmSetWindowAttribute(hwnd, DwmwaUseImmersiveDarkMode, ref darkMode, sizeof(int));
            var backdropType = DwmsbtMainWindowMica;
            DwmSetWindowAttribute(hwnd, DwmwaSystemBackdropType, ref backdropType, sizeof(int));
        }
        catch
        {
            // DWM attribute tuning is best effort.
        }
    }
}
