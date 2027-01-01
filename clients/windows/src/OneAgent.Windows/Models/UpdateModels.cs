using System.Text.Json.Nodes;

namespace OneAgent.Windows.Models;

/// <summary>Sanitized error payload embedded in update Status/CheckResult objects.</summary>
public sealed class UpdateErrorInfo
{
    public string Code { get; init; } = "";
    public string Message { get; init; } = "";
}

/// <summary>Selected platform artifact metadata; clients never see download URLs.</summary>
public sealed class UpdateAssetInfo
{
    public string Name { get; init; } = "";
    public long Size { get; init; }
    public string Sha256 { get; init; } = "";
    public string Kind { get; init; } = "";
}

/// <summary>Result of update.check, matching the daemon JSON contract field-for-field.</summary>
public sealed class UpdateCheckResult
{
    public bool UpdateAvailable { get; init; }
    public string CurrentVersion { get; init; } = "";
    public string LatestVersion { get; init; } = "";
    public string LatestTag { get; init; } = "";
    public string Title { get; init; } = "";
    public string Notes { get; init; } = "";
    public string PublishedAt { get; init; } = "";
    public string ReleaseUrl { get; init; } = "";
    public bool Prerelease { get; init; }
    public UpdateAssetInfo? Asset { get; init; }
    public UpdateErrorInfo? AssetError { get; init; }
    public bool ChecksumVerified { get; init; }
    public bool PublisherVerified { get; init; }
    public string CheckedAt { get; init; } = "";
}

/// <summary>Authoritative async download progress (top-level state is the machine state).</summary>
public sealed class UpdateDownloadStatus
{
    public string Version { get; init; } = "";
    public string AssetName { get; init; } = "";
    public long BytesDownloaded { get; init; }
    public long TotalBytes { get; init; }
    public int Percent { get; init; }
    public string State { get; init; } = "";
}

/// <summary>Downloaded, checksum-verified local artifact.</summary>
public sealed class UpdateStagedArtifact
{
    public string Version { get; init; } = "";
    public string Tag { get; init; } = "";
    public string Name { get; init; } = "";
    public string Path { get; init; } = "";
    public long Size { get; init; }
    public string Sha256 { get; init; } = "";
    public string Kind { get; init; } = "";
    public bool Verified { get; init; }
}

/// <summary>Result of update.install; optional fields are empty when omitted by the daemon.</summary>
public sealed class UpdateInstallResult
{
    public string Status { get; init; } = "";
    public bool ManualInstallRequired { get; init; }
    public bool RestartRequired { get; init; }
    public string ArtifactPath { get; init; } = "";
    public string Version { get; init; } = "";
    public string CommandHint { get; init; } = "";
    public string Message { get; init; } = "";
}

/// <summary>Authoritative update state returned by update.status and update.state pushes.</summary>
public sealed class UpdateStatus
{
    public string CurrentVersion { get; init; } = "";
    public string Platform { get; init; } = "";
    public string Arch { get; init; } = "";
    public string Repository { get; init; } = "";
    public string State { get; init; } = "idle";
    public UpdateCheckResult? Check { get; set; }
    public UpdateDownloadStatus? Download { get; init; }
    public UpdateStagedArtifact? Staged { get; set; }
    public UpdateInstallResult? LastInstall { get; init; }
    public UpdateErrorInfo? Error { get; init; }
}

/// <summary>Explicit snake_case JSON parsers for the shared update RPC schema.</summary>
public static class UpdateModels
{
    public static UpdateStatus? ParseStatus(JsonNode? node)
    {
        if (node is not JsonObject obj)
        {
            return null;
        }
        var state = Str(obj, "state");
        return new UpdateStatus
        {
            CurrentVersion = Str(obj, "current_version"),
            Platform = Str(obj, "platform"),
            Arch = Str(obj, "arch"),
            Repository = Str(obj, "repository"),
            State = string.IsNullOrEmpty(state) ? "idle" : state,
            Check = ParseCheckResult(obj["check"]),
            Download = ParseDownloadStatus(obj["download"]),
            Staged = ParseStagedArtifact(obj["staged"]),
            LastInstall = ParseInstallResult(obj["last_install"]),
            Error = ParseErrorInfo(obj["error"]),
        };
    }

    public static UpdateCheckResult? ParseCheckResult(JsonNode? node)
    {
        if (node is not JsonObject obj)
        {
            return null;
        }
        return new UpdateCheckResult
        {
            UpdateAvailable = Bool(obj, "update_available"),
            CurrentVersion = Str(obj, "current_version"),
            LatestVersion = Str(obj, "latest_version"),
            LatestTag = Str(obj, "latest_tag"),
            Title = Str(obj, "title"),
            Notes = Str(obj, "notes"),
            PublishedAt = Str(obj, "published_at"),
            ReleaseUrl = Str(obj, "release_url"),
            Prerelease = Bool(obj, "prerelease"),
            Asset = ParseAssetInfo(obj["asset"]),
            AssetError = ParseErrorInfo(obj["asset_error"]),
            ChecksumVerified = Bool(obj, "checksum_verified"),
            PublisherVerified = Bool(obj, "publisher_verified"),
            CheckedAt = Str(obj, "checked_at"),
        };
    }

    public static UpdateInstallResult? ParseInstallResult(JsonNode? node)
    {
        if (node is not JsonObject obj)
        {
            return null;
        }
        return new UpdateInstallResult
        {
            Status = Str(obj, "status"),
            ManualInstallRequired = Bool(obj, "manual_install_required"),
            RestartRequired = Bool(obj, "restart_required"),
            ArtifactPath = Str(obj, "artifact_path"),
            Version = Str(obj, "version"),
            CommandHint = Str(obj, "command_hint"),
            Message = Str(obj, "message"),
        };
    }

    private static UpdateAssetInfo? ParseAssetInfo(JsonNode? node)
    {
        if (node is not JsonObject obj)
        {
            return null;
        }
        return new UpdateAssetInfo
        {
            Name = Str(obj, "name"),
            Size = Long(obj, "size"),
            Sha256 = Str(obj, "sha256"),
            Kind = Str(obj, "kind"),
        };
    }

    private static UpdateErrorInfo? ParseErrorInfo(JsonNode? node)
    {
        if (node is not JsonObject obj)
        {
            return null;
        }
        return new UpdateErrorInfo
        {
            Code = Str(obj, "code"),
            Message = Str(obj, "message"),
        };
    }

    private static UpdateDownloadStatus? ParseDownloadStatus(JsonNode? node)
    {
        if (node is not JsonObject obj)
        {
            return null;
        }
        var percent = (int)Math.Clamp(Long(obj, "percent"), 0, 100);
        return new UpdateDownloadStatus
        {
            Version = Str(obj, "version"),
            AssetName = Str(obj, "asset_name"),
            BytesDownloaded = Long(obj, "bytes_downloaded"),
            TotalBytes = Long(obj, "total_bytes"),
            Percent = percent,
            State = Str(obj, "state"),
        };
    }

    private static UpdateStagedArtifact? ParseStagedArtifact(JsonNode? node)
    {
        if (node is not JsonObject obj)
        {
            return null;
        }
        return new UpdateStagedArtifact
        {
            Version = Str(obj, "version"),
            Tag = Str(obj, "tag"),
            Name = Str(obj, "name"),
            Path = Str(obj, "path"),
            Size = Long(obj, "size"),
            Sha256 = Str(obj, "sha256"),
            Kind = Str(obj, "kind"),
            Verified = Bool(obj, "verified"),
        };
    }

    private static string Str(JsonObject obj, string key)
    {
        if (obj[key] is JsonValue value && value.TryGetValue<string>(out var text))
        {
            return text ?? "";
        }
        return "";
    }

    private static bool Bool(JsonObject obj, string key)
    {
        if (obj[key] is JsonValue value && value.TryGetValue<bool>(out var flag))
        {
            return flag;
        }
        return false;
    }

    private static long Long(JsonObject obj, string key)
    {
        if (obj[key] is JsonValue value)
        {
            if (value.TryGetValue<long>(out var asLong))
            {
                return asLong;
            }
            if (value.TryGetValue<int>(out var asInt))
            {
                return asInt;
            }
            if (value.TryGetValue<double>(out var asDouble))
            {
                return (long)asDouble;
            }
        }
        return 0;
    }
}
