using System.Text.Json;
using System.Text.Json.Serialization;

namespace OneAgent.Windows.Services;

public sealed class SettingsStore
{
    public string ThemeMode { get; set; } = "dark";
    public string Language { get; set; } = "en-US";
    public bool DebugEnabled { get; set; }

    [JsonIgnore]
    public bool EffectiveDebugEnabled =>
        DebugEnabled || string.Equals(Environment.GetEnvironmentVariable("ONEAGENT_DEBUG"), "1", StringComparison.Ordinal);

    public static string SettingsPath(string dataDir) => Path.Combine(dataDir, "settings.json");

    public static SettingsStore Load(string dataDir)
    {
        var store = new SettingsStore
        {
            Language = Localization.SystemDefaultLanguage(),
        };
        try
        {
            var path = SettingsPath(dataDir);
            if (File.Exists(path))
            {
                var json = File.ReadAllText(path);
                var loaded = JsonSerializer.Deserialize<SettingsStore>(json, new JsonSerializerOptions
                {
                    PropertyNameCaseInsensitive = true,
                });
                if (loaded != null)
                {
                    store.ThemeMode = string.Equals(loaded.ThemeMode, "light", StringComparison.OrdinalIgnoreCase) ? "light" : "dark";
                    store.Language = Localization.NormalizeLanguage(loaded.Language);
                    store.DebugEnabled = loaded.DebugEnabled;
                }
            }
        }
        catch
        {
            // Corrupt or unreadable settings fall back to defaults.
        }
        if (string.Equals(Environment.GetEnvironmentVariable("ONEAGENT_DEBUG"), "1", StringComparison.Ordinal))
        {
            store.DebugEnabled = true;
        }
        return store;
    }

    public void Save(string dataDir)
    {
        try
        {
            Directory.CreateDirectory(dataDir);
            var path = SettingsPath(dataDir);
            var json = JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(path, json);
        }
        catch
        {
            // Settings persistence is best effort and never blocks the workbench.
        }
    }
}
