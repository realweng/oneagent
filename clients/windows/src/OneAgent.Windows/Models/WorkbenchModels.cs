using System.ComponentModel;
using System.Globalization;
using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using OneAgent.Windows.Services;
using Windows.UI;

namespace OneAgent.Windows.Models;

/// <summary>Theme palette mirrors ThemeTokens.xaml so programmatic highlights follow light/dark.</summary>
public static class UiTheme
{
    public static bool Dark { get; set; } = true;

    public static SolidColorBrush Brush(string hex)
    {
        var text = hex.TrimStart('#');
        byte a = 255, r = 0, g = 0, b = 0;
        if (text.Length == 8)
        {
            a = Convert.ToByte(text[..2], 16);
            r = Convert.ToByte(text.Substring(2, 2), 16);
            g = Convert.ToByte(text.Substring(4, 2), 16);
            b = Convert.ToByte(text.Substring(6, 2), 16);
        }
        else if (text.Length == 6)
        {
            r = Convert.ToByte(text[..2], 16);
            g = Convert.ToByte(text.Substring(2, 2), 16);
            b = Convert.ToByte(text.Substring(4, 2), 16);
        }
        return new SolidColorBrush(Color.FromArgb(a, r, g, b));
    }

    public static SolidColorBrush Accent => Brush(Dark ? "#6366F1" : "#4F46E5");
    public static SolidColorBrush AccentSoft => Brush(Dark ? "#296366F1" : "#1A4F46E5");
    public static SolidColorBrush WellBg => Brush(Dark ? "#070D1A" : "#F3F6FB");
    public static SolidColorBrush SelectedBg => Brush(Dark ? "#17223B" : "#FFFFFF");
    public static SolidColorBrush ElevatedHoverBg => Brush(Dark ? "#1B2640" : "#EDF2F8");
    public static SolidColorBrush Hairline => Brush(Dark ? "#14FFFFFF" : "#160F172A");
    public static SolidColorBrush HairlineStrong => Brush(Dark ? "#24FFFFFF" : "#240F172A");
    public static SolidColorBrush Success => Brush(Dark ? "#34D399" : "#059669");
    public static SolidColorBrush SuccessSoft => Brush(Dark ? "#2434D399" : "#1C059669");
    public static SolidColorBrush Warning => Brush(Dark ? "#FBBF24" : "#B45309");
    public static SolidColorBrush WarningSoft => Brush(Dark ? "#29FBBF24" : "#1FB45309");
    public static SolidColorBrush Danger => Brush(Dark ? "#F87171" : "#DC2626");
    public static SolidColorBrush DangerSoft => Brush(Dark ? "#2EF87171" : "#1ADC2626");
    public static SolidColorBrush TextPrimary => Brush(Dark ? "#F8FAFC" : "#0F172A");
    public static SolidColorBrush TextSecondary => Brush(Dark ? "#CBD5E1" : "#334155");
    public static SolidColorBrush TextMuted => Brush(Dark ? "#8A97B0" : "#5B6B82");
    public static SolidColorBrush Transparent => Brush("#00000000");
}

public abstract class ObservableObject : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    protected void OnPropertyChanged([CallerMemberName] string? name = null)
    {
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    }

    protected bool SetField<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value))
        {
            return false;
        }
        field = value;
        OnPropertyChanged(name);
        return true;
    }
}

public static class DriverLabels
{
    public static string LabelFor(string? driverId)
    {
        return (driverId ?? "").ToLowerInvariant() switch
        {
            "codex" => Localization.Get("DriverCodexLabel"),
            "kimi" => Localization.Get("DriverKimiLabel"),
            _ => Localization.Get("DriverClaudeLabel"),
        };
    }
}

public sealed class WorkspaceItem : ObservableObject
{
    private bool _isActive;

    public string Id { get; init; } = "";
    public string Name { get; init; } = "";
    public string RootPath { get; init; } = "";

    public string DisplayName => string.IsNullOrWhiteSpace(Name) ? RootPath : Name;

    public bool IsActive
    {
        get => _isActive;
        set
        {
            if (SetField(ref _isActive, value))
            {
                OnPropertyChanged(nameof(TagLabel));
                OnPropertyChanged(nameof(TagBrush));
            }
        }
    }

    public string TagLabel => IsActive ? Localization.Get("WorkspaceTagActive") : Localization.Get("WorkspaceTagIdle");
    public SolidColorBrush TagBrush => IsActive ? UiTheme.Success : UiTheme.TextMuted;

    public void RefreshLocalization()
    {
        OnPropertyChanged(nameof(TagLabel));
        OnPropertyChanged(nameof(TagBrush));
    }
}

public sealed class ThreadItem : ObservableObject
{
    public string Id { get; init; } = "";
    public string ProjectId { get; init; } = "";
    public string Title { get; init; } = "";
    public string Status { get; init; } = "";
    public string WorkspacePath { get; init; } = "";
    public string DriverId { get; init; } = "claude";
    public string WorktreeBranch { get; init; } = "";
    public string WorktreePath { get; init; } = "";
    public string Model { get; init; } = "";
    public string ReasoningEffort { get; init; } = "";
    public string PermissionMode { get; init; } = "";
    public string ParentThreadId { get; init; } = "";
    public string Role { get; init; } = "primary";
    public string IsolationMode { get; init; } = "";
    public bool IsSubagent { get; init; }
    public bool HasSubagents { get; init; }
    public int SubagentCount { get; init; }
    private bool _subagentsExpanded = true;
    public bool SubagentsExpanded
    {
        get => _subagentsExpanded;
        set
        {
            if (SetField(ref _subagentsExpanded, value))
            {
                OnPropertyChanged(nameof(TreeChevron));
            }
        }
    }
    public string TreeChevron => SubagentsExpanded ? "▾" : "▸";
    public Visibility TreeToggleVisibility => HasSubagents ? Visibility.Visible : Visibility.Collapsed;
    public Thickness TreeIndent => IsSubagent ? new Thickness(16, 0, 0, 0) : new Thickness(0);

    public string DisplayTitle => (IsSubagent ? "↳ " : "") + (string.IsNullOrWhiteSpace(Title) ? Localization.Get("NewThreadDefault") : Title);
    public string DriverLabel => DriverLabels.LabelFor(DriverId);

    public string StatusLabel
    {
        get
        {
            return Status switch
            {
                "running" => Localization.Get("ThreadStatusRunning"),
                "approval_pending" => Localization.Get("ThreadStatusApprovalPending"),
                "completed" => Localization.Get("ThreadStatusCompleted"),
                "failed" => Localization.Get("ThreadStatusFailed"),
                _ => Localization.Get("ThreadStatusIdle"),
            };
        }
    }

    public SolidColorBrush StatusBrush
    {
        get
        {
            return Status switch
            {
                "running" => UiTheme.Accent,
                "approval_pending" => UiTheme.Warning,
                "completed" => UiTheme.Success,
                "failed" => UiTheme.Danger,
                _ => UiTheme.TextMuted,
            };
        }
    }

    public void RefreshLocalization()
    {
        OnPropertyChanged(nameof(DisplayTitle));
        OnPropertyChanged(nameof(DriverLabel));
        OnPropertyChanged(nameof(StatusLabel));
        OnPropertyChanged(nameof(StatusBrush));
        OnPropertyChanged(nameof(TreeChevron));
    }
}

public sealed class SubagentItem : ObservableObject
{
    public string ThreadId { get; init; } = "";
    public string ParentThreadId { get; init; } = "";
    public string Title { get; init; } = "";
    public string DriverId { get; init; } = "claude";
    public string IsolationMode { get; init; } = "readonly";
    public string Status { get; init; } = "idle";

    public string DriverLabel => DriverLabels.LabelFor(DriverId);
    public string IsolationLabel => IsolationMode == "worktree" ? Localization.Get("SubagentIsolationWorktree") : Localization.Get("SubagentIsolationReadonly");
    public string StatusLabel => Status switch
    {
        "running" => Localization.Get("SubagentStatusRunning"),
        "approval_pending" => Localization.Get("SubagentStatusApprovalPending"),
        "completed" => Localization.Get("SubagentStatusCompleted"),
        "failed" => Localization.Get("SubagentStatusFailed"),
        "interrupted" => Localization.Get("SubagentStatusInterrupted"),
        _ => Localization.Get("SubagentStatusIdle"),
    };
    public SolidColorBrush StatusBrush => Status switch
    {
        "running" => UiTheme.Success,
        "approval_pending" => UiTheme.Warning,
        "completed" => UiTheme.Accent,
        "failed" => UiTheme.Danger,
        _ => UiTheme.TextMuted,
    };
    public Visibility RunningVisibility => (Status == "running" || Status == "approval_pending") ? Visibility.Visible : Visibility.Collapsed;
    public Visibility DoneVisibility => RunningVisibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
    public string CancelLabel => Localization.Get("SubagentCancelButton.Content");
    public string CollectLabel => Localization.Get("SubagentCollectButton.Content");
    public string OpenLabel => Localization.Get("SubagentOpenButton.Content");

    public void RefreshLocalization()
    {
        OnPropertyChanged(nameof(DriverLabel));
        OnPropertyChanged(nameof(IsolationLabel));
        OnPropertyChanged(nameof(StatusLabel));
        OnPropertyChanged(nameof(StatusBrush));
        OnPropertyChanged(nameof(CancelLabel));
        OnPropertyChanged(nameof(CollectLabel));
        OnPropertyChanged(nameof(OpenLabel));
    }
}

public sealed class ApprovalItem : ObservableObject
{
    private DateTimeOffset? _createdAt;
    private DateTimeOffset? _expiresAt;
    private int _remainingSeconds = -1;
    private double _ttlPercent;
    private bool _actionEnabled;

    public string Id { get; init; } = "";
    public string TraceId { get; init; } = "";
    public string ThreadId { get; init; } = "";
    public string TurnId { get; init; } = "";
    public string ToolName { get; init; } = "";
    public string TargetPath { get; init; } = "";
    public string Command { get; init; } = "";
    public string RiskLevel { get; init; } = "";
    public string CreatedAtRaw { get; init; } = "";
    public string ExpiresAtRaw { get; init; } = "";

    public void InitTimestamps()
    {
        _createdAt = ParseRfc3339(CreatedAtRaw);
        _expiresAt = ParseRfc3339(ExpiresAtRaw);
        UpdateCountdown(DateTimeOffset.UtcNow, force: true);
    }

    public static DateTimeOffset? ParseRfc3339(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }
        if (DateTimeOffset.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var parsed))
        {
            return parsed.ToUniversalTime();
        }
        return null;
    }

    public bool IsHighRisk =>
        string.Equals(RiskLevel, "high", StringComparison.OrdinalIgnoreCase) ||
        string.Equals(RiskLevel, "critical", StringComparison.OrdinalIgnoreCase);

    public bool IsRemote
    {
        get
        {
            var haystack = ((ToolName ?? "") + " " + (Command ?? "")).ToLowerInvariant();
            return haystack.Contains("ssh") || haystack.Contains("remote") || haystack.Contains("mcp");
        }
    }

    public string PriorityLabel => IsHighRisk ? Localization.Get("ApprovalPriorityHigh") : Localization.Get("ApprovalRequired");
    public SolidColorBrush PriorityBrush => IsHighRisk ? UiTheme.Danger : UiTheme.Accent;
    public SolidColorBrush PriorityBgBrush => IsHighRisk ? UiTheme.DangerSoft : UiTheme.AccentSoft;
    public SolidColorBrush CardBorderBrush => IsHighRisk ? UiTheme.Danger : UiTheme.HairlineStrong;
    public string ToolDisplay => string.IsNullOrWhiteSpace(ToolName) ? Localization.Get("ApprovalToolFallback") : ToolName;
    public string ToolLine => string.IsNullOrWhiteSpace(TargetPath) ? ToolDisplay : ToolDisplay + " · " + TargetPath;
    public string DenyLabel => Localization.Get("ApprovalDenyButton.Content");
    public string ApproveLabel => Localization.Get("ApprovalApproveButton.Content");
    public string TtlWindowLabel => Localization.Get("ApprovalTtlWindowLabel");
    public string GateModeLabel => IsHighRisk ? Localization.Get("ApprovalGateFailClosed") : Localization.Get("ApprovalGateHuman");

    public string TraceDisplay
    {
        get
        {
            if (!string.IsNullOrEmpty(TraceId))
            {
                return "trace_id: " + TraceId;
            }
            return string.IsNullOrEmpty(Id) ? "" : "id: " + Id;
        }
    }

    public string CommandText => !string.IsNullOrEmpty(Command) ? Command : TargetPath;
    public Visibility CommandVisibility => string.IsNullOrEmpty(CommandText) ? Visibility.Collapsed : Visibility.Visible;

    public string MetaLine
    {
        get
        {
            var parts = new List<string>();
            if (!string.IsNullOrEmpty(TargetPath) && !string.Equals(TargetPath, CommandText, StringComparison.Ordinal))
            {
                parts.Add(TargetPath);
            }
            if (!string.IsNullOrEmpty(ThreadId))
            {
                var shortId = ThreadId.Length > 12 ? ThreadId[..12] : ThreadId;
                parts.Add(Localization.Get("ApprovalThreadPrefix") + " " + shortId);
            }
            return string.Join(" · ", parts);
        }
    }

    public Visibility MetaVisibility => string.IsNullOrEmpty(MetaLine) ? Visibility.Collapsed : Visibility.Visible;

    public int RemainingSeconds => Math.Max(0, _remainingSeconds);
    public bool IsExpired => RemainingSeconds <= 0;
    public double TtlPercent => _ttlPercent;
    public bool ActionEnabled => _actionEnabled;

    public string RemainingLabel => RemainingSeconds > 0
        ? Localization.Format("ApprovalTtlRemainingFormat", RemainingSeconds)
        : Localization.Get("ApprovalExpiredLabel");

    public SolidColorBrush TtlBrush
    {
        get
        {
            var ratio = _ttlPercent / 100.0;
            if (RemainingSeconds <= 0 || ratio <= 0.15)
            {
                return UiTheme.Danger;
            }
            if (ratio <= 0.4)
            {
                return UiTheme.Warning;
            }
            return UiTheme.Accent;
        }
    }

    public string TraceIdForSearch => TraceId;

    public void UpdateCountdown(DateTimeOffset now, bool force = false)
    {
        var remaining = 0;
        var percent = 0.0;
        if (_expiresAt.HasValue)
        {
            var diff = _expiresAt.Value - now;
            remaining = diff.TotalSeconds > 0 ? (int)Math.Ceiling(diff.TotalSeconds) : 0;
            if (_createdAt.HasValue && _expiresAt.Value > _createdAt.Value)
            {
                var total = (_expiresAt.Value - _createdAt.Value).TotalMilliseconds;
                var left = (_expiresAt.Value - now).TotalMilliseconds;
                percent = total > 0 ? Math.Clamp(left / total * 100.0, 0.0, 100.0) : 0.0;
            }
        }
        var enabled = remaining > 0 && !string.IsNullOrEmpty(Id);
        if (!force && remaining == _remainingSeconds && Math.Abs(percent - _ttlPercent) < 0.01 && enabled == _actionEnabled)
        {
            return;
        }
        _remainingSeconds = remaining;
        _ttlPercent = percent;
        _actionEnabled = enabled;
        OnPropertyChanged(nameof(RemainingSeconds));
        OnPropertyChanged(nameof(IsExpired));
        OnPropertyChanged(nameof(TtlPercent));
        OnPropertyChanged(nameof(ActionEnabled));
        OnPropertyChanged(nameof(RemainingLabel));
        OnPropertyChanged(nameof(TtlBrush));
    }

    public void RefreshLocalization()
    {
        foreach (var name in new[]
        {
            nameof(PriorityLabel), nameof(PriorityBrush), nameof(PriorityBgBrush), nameof(CardBorderBrush), nameof(ToolDisplay), nameof(DenyLabel), nameof(ApproveLabel),
            nameof(TtlWindowLabel), nameof(GateModeLabel), nameof(TraceDisplay), nameof(CommandText),
            nameof(CommandVisibility), nameof(MetaLine), nameof(MetaVisibility), nameof(RemainingLabel),
            nameof(TtlBrush),
        })
        {
            OnPropertyChanged(name);
        }
    }
}

public sealed class WorktreeItem : ObservableObject
{
    public string Path { get; init; } = "";
    public string Head { get; init; } = "";
    public string Branch { get; init; } = "";
    public bool IsMain { get; init; }
    public bool Dirty { get; init; }
    public string ThreadId { get; init; } = "";
    public string ThreadTitle { get; init; } = "";
    public string ThreadStatus { get; init; } = "";

    public string BranchDisplay => string.IsNullOrWhiteSpace(Branch) ? Localization.Get("WorktreeDetached") : Branch;
    public string HeadShort => Head.Length > 8 ? Head[..8] : Head;
    public Visibility MainVisibility => IsMain ? Visibility.Visible : Visibility.Collapsed;
    public Visibility DirtyVisibility => Dirty ? Visibility.Visible : Visibility.Collapsed;
    public string MainLabel => Localization.Get("WorktreeMainChip");
    public string DirtyLabel => Localization.Get("WorktreeDirtyChip");
    public Visibility ThreadVisibility => string.IsNullOrEmpty(ThreadId) ? Visibility.Collapsed : Visibility.Visible;
    public string ThreadDisplayTitle => string.IsNullOrWhiteSpace(ThreadTitle) ? ThreadId : ThreadTitle;

    public string ThreadStatusLabel
    {
        get
        {
            return ThreadStatus switch
            {
                "running" => Localization.Get("ThreadStatusRunning"),
                "approval_pending" => Localization.Get("ThreadStatusApprovalPending"),
                "completed" => Localization.Get("ThreadStatusCompleted"),
                "failed" => Localization.Get("ThreadStatusFailed"),
                _ => Localization.Get("ThreadStatusIdle"),
            };
        }
    }

    public Visibility ThreadStatusVisibility => string.IsNullOrEmpty(ThreadStatus) ? Visibility.Collapsed : Visibility.Visible;
    public SolidColorBrush ThreadStatusBrush => ThreadStatus == "running" ? UiTheme.Success : UiTheme.TextMuted;
    public SolidColorBrush ThreadStatusBgBrush => ThreadStatus == "running" ? UiTheme.SuccessSoft : UiTheme.ElevatedHoverBg;
    public Visibility MergeVisibility => IsMain || string.IsNullOrEmpty(ThreadId) ? Visibility.Collapsed : Visibility.Visible;
    public Visibility RemoveVisibility => IsMain || string.IsNullOrEmpty(ThreadId) ? Visibility.Collapsed : Visibility.Visible;
    public string OpenThreadLabel => Localization.Get("WorktreeOpenThreadButton");
    public string MergeLabel => Localization.Get("WorktreeMergeButton");
    public string RemoveLabel => Localization.Get("WorktreeRemoveButton");
    public bool ActionsEnabled => true;

    public void RefreshLocalization()
    {
        foreach (var name in new[]
        {
            nameof(BranchDisplay), nameof(MainLabel), nameof(DirtyLabel), nameof(ThreadStatusLabel),
            nameof(ThreadStatusBrush), nameof(ThreadStatusBgBrush), nameof(OpenThreadLabel),
            nameof(MergeLabel), nameof(RemoveLabel), nameof(ThreadDisplayTitle),
        })
        {
            OnPropertyChanged(name);
        }
    }
}

public sealed class DriverItem : ObservableObject
{
    public string DriverId { get; init; } = "";
    public string Label { get; init; } = "";
    public string Adapter { get; init; } = "";
    public string Source { get; init; } = "";
    public string Status { get; init; } = "";
    public string Protocol { get; init; } = "";
    public string Policy { get; init; } = "";
    public string Detail { get; init; } = "";

    public bool Ready => string.Equals(Status, "ready", StringComparison.OrdinalIgnoreCase);
    public string StatusLabel => Ready ? Localization.Get("DriverReady") : Localization.Get("DriverUnavailable");
    public SolidColorBrush StatusBrush => Ready ? UiTheme.Success : UiTheme.Warning;
    public SolidColorBrush StatusBgBrush => Ready ? UiTheme.SuccessSoft : UiTheme.WarningSoft;

    public void RefreshLocalization()
    {
        OnPropertyChanged(nameof(StatusLabel));
        OnPropertyChanged(nameof(StatusBrush));
        OnPropertyChanged(nameof(StatusBgBrush));
    }
}

public sealed class LeaseItem : ObservableObject
{
    private DateTimeOffset? _expiresAt;
    private int _remainingSeconds = -1;
    private bool _expired;
    private bool _actionEnabled;

    public string Id { get; init; } = "";
    public string TokenMasked { get; init; } = "";
    public string ThreadId { get; init; } = "";
    public string Scope { get; init; } = "read";
    public string IssuedAtRaw { get; init; } = "";
    public string ExpiresAtRaw { get; init; } = "";

    public void InitTimestamps()
    {
        _expiresAt = ApprovalItem.ParseRfc3339(ExpiresAtRaw);
        UpdateCountdown(DateTimeOffset.UtcNow, force: true);
    }

    public int RemainingSeconds => Math.Max(0, _remainingSeconds);
    public bool Expired => _expired;
    public bool ActionEnabled => _actionEnabled;
    public double RowOpacity => _expired ? 0.55 : 1.0;
    public string ScopeLabel => Scope == "write" ? Localization.Get("LeaseScopeWrite") : Localization.Get("LeaseScopeRead");
    public string ThreadLine => string.IsNullOrEmpty(ThreadId)
        ? Localization.Get("LeaseUnboundThread")
        : Localization.Format("LeaseThreadLineFormat", ThreadId);
    public string ScopeThreadLine => ScopeLabel + " · " + ThreadLine;
    public string RemainingLabel => _expired
        ? Localization.Get("LeaseExpiredLabel")
        : Localization.Format("LeaseExpiresFormat", RemainingSeconds);
    public SolidColorBrush RemainingBrush => _expired ? UiTheme.TextMuted : UiTheme.TextSecondary;
    public string RevokeLabel => Localization.Get("LeaseRevokeButton");

    public void UpdateCountdown(DateTimeOffset now, bool force = false)
    {
        var remaining = 0;
        if (_expiresAt.HasValue)
        {
            var diff = _expiresAt.Value - now;
            remaining = diff.TotalSeconds > 0 ? (int)Math.Ceiling(diff.TotalSeconds) : 0;
        }
        var expired = remaining <= 0;
        var enabled = !expired;
        if (!force && remaining == _remainingSeconds && expired == _expired && enabled == _actionEnabled)
        {
            return;
        }
        _remainingSeconds = remaining;
        _expired = expired;
        _actionEnabled = enabled;
        OnPropertyChanged(nameof(RemainingSeconds));
        OnPropertyChanged(nameof(Expired));
        OnPropertyChanged(nameof(ActionEnabled));
        OnPropertyChanged(nameof(RowOpacity));
        OnPropertyChanged(nameof(RemainingLabel));
        OnPropertyChanged(nameof(RemainingBrush));
    }

    public void RefreshLocalization()
    {
        foreach (var name in new[]
        {
            nameof(ScopeLabel), nameof(ThreadLine), nameof(ScopeThreadLine), nameof(RemainingLabel),
            nameof(RemainingBrush), nameof(RevokeLabel), nameof(ActionEnabled), nameof(RowOpacity),
        })
        {
            OnPropertyChanged(name);
        }
    }
}

public sealed class TimelineItem
{
    public string Id { get; init; } = "";
    public string Kind { get; init; } = "assistant";
    public string Text { get; init; } = "";
    public string Thought { get; init; } = "";
    public string ToolTitle { get; init; } = "";
    public string ToolStatus { get; init; } = "";
    public bool Streaming { get; init; }
    public string MetricsSummary { get; init; } = "";
    public string MetricsDetail { get; init; } = "";
    public string CompactionHeader { get; init; } = "";
    public string CompactionSummary { get; init; } = "";
    public string HandoffHeader { get; init; } = "";
    public string HandoffSummary { get; init; } = "";

    public Visibility UserVisibility => Kind == "user" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility AssistantVisibility => Kind == "assistant" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility ToolVisibility => Kind == "tool" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility HandoffVisibility => Kind == "handoff" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility CheckpointVisibility =>
        Kind == "assistant" && Id.StartsWith("stream_", StringComparison.Ordinal) ? Visibility.Visible : Visibility.Collapsed;
    public string CheckpointDiffLabel => Localization.Get("CheckpointDiffButton.Content");
    public string CheckpointRestoreLabel => Localization.Get("CheckpointRestoreButton.Content");
    public Visibility MetricsVisibility =>
        !string.IsNullOrEmpty(MetricsSummary) ? Visibility.Visible : Visibility.Collapsed;
    public Visibility CompactionVisibility =>
        Kind == "compaction" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility ThoughtVisibility =>
        !string.IsNullOrEmpty(Thought) ? Visibility.Visible : Visibility.Collapsed;
    public Visibility StreamingVisibility => Streaming ? Visibility.Visible : Visibility.Collapsed;

    public string AssistantText => string.IsNullOrEmpty(Text) && !Streaming
        ? Localization.Get("EmptyAssistantText")
        : Text;

    public string ThoughtHeader =>
        Localization.Get("ThinkingPrefix") + "\n" + Thought;
    public string StreamingLabel => Localization.Get("GeneratingLabel.Text");

    public string DisplayTitle =>
        string.IsNullOrWhiteSpace(ToolTitle) ? Localization.Get("ToolFallback") : ToolTitle;

    public string DisplayStatus
    {
        get
        {
            return ToolStatus switch
            {
                "completed" => Localization.Get("ToolStatusCompleted"),
                "failed" => Localization.Get("ToolStatusFailed"),
                "running" => Localization.Get("ToolStatusRunning"),
                "pending" => Localization.Get("ToolStatusPending"),
                _ => string.IsNullOrWhiteSpace(ToolStatus)
                    ? Localization.Get("ToolStatusIdle")
                    : ToolStatus,
            };
        }
    }
}

public sealed class DagNodeItem
{
    public string ToolName { get; init; } = "";
    public string ThreadId { get; init; } = "";
    public bool IsHighRisk { get; init; }
    public bool IsMore { get; init; }
    public int MoreCount { get; init; }

    public string Title => IsMore
        ? Localization.Format("DagMorePendingFormat", MoreCount)
        : (string.IsNullOrWhiteSpace(ToolName) ? Localization.Get("DagApprovalGateFallback") : ToolName);
    public string Subtitle => IsMore
        ? ""
        : (string.IsNullOrEmpty(ThreadId) ? Localization.Get("DagAwaitingDecision") : Localization.Format("LeaseThreadLineFormat", ThreadId.Length > 14 ? ThreadId[..14] : ThreadId));
    public Visibility SubtitleVisibility => string.IsNullOrEmpty(Subtitle) ? Visibility.Collapsed : Visibility.Visible;
    public string StatusLabel => IsMore ? "" : Localization.Get("DagPendingLabel");
    public Visibility StatusVisibility => IsMore ? Visibility.Collapsed : Visibility.Visible;
    public SolidColorBrush BorderBrush => IsMore ? UiTheme.HairlineStrong : (IsHighRisk ? UiTheme.Warning : UiTheme.Accent);
    public SolidColorBrush StatusBrush => IsHighRisk ? UiTheme.Warning : UiTheme.Accent;
}
