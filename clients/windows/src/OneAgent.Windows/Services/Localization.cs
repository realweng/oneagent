using System.Globalization;
using Microsoft.Windows.ApplicationModel.Resources;
using Windows.Globalization;
using ResourceLoader = Windows.ApplicationModel.Resources.ResourceLoader;

namespace OneAgent.Windows.Services;

/// <summary>
/// Thin wrapper around WinUI MRT resource loading for the bilingual zh-CN / en-US resources.
/// All visible UI text lives in Strings/{en-US,zh-CN}/Resources.resw.
/// </summary>
public static class Localization
{
    private static ResourceLoader? _loader = SafeGetLoader();
    private static ResourceManager? _manager = SafeGetManager();
    private static ResourceContext? _context = _manager != null ? SafeCreateContext(_manager, "en-US") : null;
    private static string _language = "en-US";

    public static string Language => _language;

    private static ResourceLoader? SafeGetLoader()
    {
        try
        {
            return ResourceLoader.GetForViewIndependentUse();
        }
        catch
        {
            return null;
        }
    }

    private static ResourceManager? SafeGetManager()
    {
        try
        {
            return new ResourceManager();
        }
        catch
        {
            return null;
        }
    }

    private static ResourceContext? SafeCreateContext(ResourceManager manager, string language)
    {
        try
        {
            var context = manager.CreateResourceContext();
            context.QualifierValues["Language"] = language;
            return context;
        }
        catch
        {
            return null;
        }
    }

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
            // Windows App SDK MRT Core exposes the effective language list for unpackaged apps.
            var first = Microsoft.Windows.Globalization.ApplicationLanguages.Languages?.FirstOrDefault();
            if (!string.IsNullOrEmpty(first))
            {
                return NormalizeLanguage(first);
            }
        }
        catch
        {
            // Fall back to the WinRT language list below.
        }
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
        var overriding = false;
        try
        {
            // Unpackaged WinUI 3 apps ignore Windows.Globalization.ApplicationLanguages.PrimaryLanguageOverride;
            // the MRT Core equivalent applies to XAML x:Uid lookups and ResourceManager contexts.
            Microsoft.Windows.Globalization.ApplicationLanguages.PrimaryLanguageOverride = _language;
            overriding = true;
        }
        catch
        {
            // Older Windows App SDK versions may lack the MRT Core override; try the WinRT one.
        }
        if (!overriding)
        {
            try
            {
                ApplicationLanguages.PrimaryLanguageOverride = _language;
            }
            catch
            {
                // Unpackaged runtimes may not allow overriding the language list; resource fallback still applies.
            }
        }
        try
        {
            _loader = ResourceLoader.GetForViewIndependentUse();
        }
        catch
        {
            // ResourceLoader fallback stays on the previous instance.
        }
        if (_manager != null)
        {
            var context = SafeCreateContext(_manager, _language);
            if (context != null)
            {
                _context = context;
            }
        }
    }

    public static string Get(string key)
    {
        if (_manager != null && _context != null)
        {
            // MakePri turns dotted resw keys such as "BrandName.Text" into hierarchical
            // resource names like "Resources/BrandName/Text". Try the literal path first
            // for flat keys, then the slash-normalized path for dotted x:Uid keys.
            var candidates = key.IndexOf('.') >= 0
                ? new[] { "Resources/" + key, "Resources/" + key.Replace('.', '/') }
                : new[] { "Resources/" + key };
            foreach (var candidateName in candidates)
            {
                try
                {
                    var candidate = _manager.MainResourceMap.TryGetValue(candidateName, _context);
                    if (candidate != null)
                    {
                        var value = candidate.ValueAsString;
                        if (!string.IsNullOrEmpty(value))
                        {
                            return value;
                        }
                    }
                }
                catch
                {
                    // Try the next lookup form or the legacy ResourceLoader below.
                }
            }
        }
        try
        {
            var value = _loader?.GetString(key);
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
