using Microsoft.UI.Xaml;
using OneAgent.Windows.Services;

namespace OneAgent.Windows.Models;

public sealed class WorkspaceItem
{
    public string Id { get; init; } = "";
    public string Name { get; init; } = "";
    public string RootPath { get; init; } = "";

    public string DisplayName => string.IsNullOrWhiteSpace(Name) ? RootPath : Name;
}

public sealed class ThreadItem
{
    public string Id { get; init; } = "";
    public string ProjectId { get; init; } = "";
    public string Title { get; init; } = "";
    public string Status { get; init; } = "";
    public string WorkspacePath { get; init; } = "";

    public string DisplayTitle => string.IsNullOrWhiteSpace(Title) ? Localization.Get("NewThreadDefault") : Title;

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
}

public sealed class ApprovalItem
{
    public string Id { get; init; } = "";
    public string ThreadId { get; init; } = "";
    public string ToolName { get; init; } = "";
    public string TargetPath { get; init; } = "";
    public string Command { get; init; } = "";
    public string RiskLevel { get; init; } = "";
    public string ExpiresAt { get; init; } = "";

    public bool IsHighRisk =>
        string.Equals(RiskLevel, "high", StringComparison.OrdinalIgnoreCase) ||
        string.Equals(RiskLevel, "critical", StringComparison.OrdinalIgnoreCase);

    public string RiskLabel => IsHighRisk
        ? Localization.Get("RiskHigh")
        : Localization.Get("RiskReview");

    public string ToolLine
    {
        get
        {
            var tool = string.IsNullOrWhiteSpace(ToolName) ? Localization.Get("ToolFallback") : ToolName;
            return string.IsNullOrWhiteSpace(TargetPath) ? tool : tool + " · " + TargetPath;
        }
    }

    public Visibility CommandVisibility =>
        string.IsNullOrWhiteSpace(Command) ? Visibility.Collapsed : Visibility.Visible;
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

    public Visibility UserVisibility => Kind == "user" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility AssistantVisibility => Kind == "assistant" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility ToolVisibility => Kind == "tool" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility ThoughtVisibility =>
        !string.IsNullOrEmpty(Thought) ? Visibility.Visible : Visibility.Collapsed;
    public Visibility StreamingVisibility => Streaming ? Visibility.Visible : Visibility.Collapsed;

    public string AssistantText => string.IsNullOrEmpty(Text) && !Streaming
        ? Localization.Get("EmptyAssistantText")
        : Text;

    public string ThoughtHeader =>
        Localization.Get("ThinkingPrefix") + "\n" + Thought;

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
