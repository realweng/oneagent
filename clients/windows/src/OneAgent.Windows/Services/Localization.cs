using System.Globalization;
using Windows.ApplicationModel.Resources;
using Windows.Globalization;

namespace OneAgent.Windows.Services;

/// <summary>
/// Thin wrapper around WinUI MRT resource loading for the bilingual zh-CN / en-US resources.
/// All visible UI text lives in Strings/{en-US,zh-CN}/Resources.resw.
/// </summary>
public static class Localization
{
    private static ResourceLoader _loader = ResourceLoader.GetForViewIndependentUse();
    private static string _language = "en-US";

    public static string Language => _language;

    public static string NormalizeLanguage(string? language)
    {
        if (string.IsNullOrWhiteSpace(language))
        {
            return "en-US";
        }
        return language.StartsWith("zh", StringComparison.OrdinalIgnoreCase) ? "zh-CN" : "en-US";
    }

    public static string SystemDefaultLanguage()
    {
        try
        {
            var first = ApplicationLanguages.Languages.FirstOrDefault();
            return NormalizeLanguage(first);
        }
        catch
        {
            return "en-US";
        }
    }

    public static void SetLanguage(string? language)
    {
        _language = NormalizeLanguage(language);
        try
        {
            ApplicationLanguages.PrimaryLanguageOverride = _language;
        }
        catch
        {
            // Unpackaged runtimes may not allow overriding the language list; resource fallback still applies.
        }
        _loader = ResourceLoader.GetForViewIndependentUse();
    }

    public static string Get(string key)
    {
        try
        {
            var value = _loader.GetString(key);
            if (!string.IsNullOrEmpty(value))
            {
                return value;
            }
        }
        catch
        {
            // Fall through to the key so missing resources are visible during validation.
        }
        return key;
    }

    public static string Format(string key, params object[] args)
    {
        var template = Get(key);
        try
        {
            return string.Format(CultureInfo.InvariantCulture, template, args);
        }
        catch
        {
            return template;
        }
    }
}
