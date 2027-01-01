using System.Collections.ObjectModel;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using OneAgent.Windows.Models;
using OneAgent.Windows.Services;
using Windows.System;
using Windows.UI.Core;

namespace OneAgent.Windows;

public sealed partial class MainWindow : Window
{
    private static readonly JsonSerializerOptions IndentedJson = new() { WriteIndented = true };

    private readonly NamedPipeIpcClient _ipc = new();
    private readonly DaemonLauncher _launcher = new();
    private readonly ObservableCollection<WorkspaceItem> _workspaces = new();
    private readonly ObservableCollection<ThreadItem> _threads = new();
    private readonly ObservableCollection<ApprovalItem> _approvals = new();
    private readonly ObservableCollection<TimelineItem> _timeline = new();
    private readonly ObservableCollection<string> _driftFiles = new();
    private readonly Dictionary<string, List<TimelineItem>> _timelineByThread = new();
    private readonly Dictionary<string, string> _activeTurns = new();
    private readonly SettingsStore _settings;
    private TrayIcon? _tray;
    private DispatcherTimer? _reconnectTimer;
    private DispatcherTimer? _memoryTimer;
    private bool _shuttingDown;
    private bool _enforcingMinSize;
    private bool _connected;
    private bool _suppressSelectionEvents;
    private string _activeThreadId = "";
    private string _activeWorkspaceId = "";
    private string _activeWorkspacePath = "";
    private string _statusKey = "StatusConnecting";
    private string _diffSummary = "";
    private string _skillState = "";
    private string _skillDetail = "";
    private string _skillLockPath = "";
    private string _skillMessage = "";

    public MainWindow()
    {
        InitializeComponent();
        _settings = SettingsStore.Load(_launcher.Paths.DataDir);
        Diagnostics.Instance.Configure(_settings.EffectiveDebugEnabled, _launcher.Paths.DataDir);
        WorkspacesList.ItemsSource = _workspaces;
        ThreadsList.ItemsSource = _threads;
        ApprovalsItems.ItemsSource = _approvals;
        TimelineList.ItemsSource = _timeline;
        DriftList.ItemsSource = _driftFiles;
        _ipc.ConnectionChanged += OnConnectionChanged;
        _ipc.ProtocolError += OnProtocolError;
        _ipc.EventReceived += OnEventReceived;
        _reconnectTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(3) };
        _reconnectTimer.Tick += (_, _) =>
        {
            if (!_connected && !_shuttingDown)
            {
                _ = SafeAsync(ConnectDaemonAsync);
            }
        };
        _memoryTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(10) };
        _memoryTimer.Tick += (_, _) =>
        {
            if (Diagnostics.Instance.Enabled)
            {
                Diagnostics.Instance.RecordMemorySample(_launcher.DaemonPid, Diagnostics.Instance.NewTraceId());
            }
        };
        Closed += MainWindow_Closed;
        Title = Localization.Get("WindowTitle");
        try
        {
            ExtendsContentIntoTitleBar = true;
            SetTitleBar(AppTitleBar);
            var windowSize = new global::Windows.Graphics.SizeInt32 { Width = 1360, Height = 860 };
            AppWindow.Resize(windowSize);
            AppWindow.Changed += AppWindow_Changed;
        }
        catch
        {
            // Window sizing/title bar integration is best effort.
        }
        ApplyTheme(_settings.ThemeMode);
        InitializeTray();
        RefreshDynamicTexts();
        UpdateMemoryTimer();
        _ = SafeAsync(ConnectDaemonAsync);
    }

    private async Task SafeAsync(Func<Task> action)
    {
        try
        {
            await action();
        }
        catch (IpcCallException ex)
        {
            SetError(DescribeError(ex));
        }
        catch (Exception ex)
        {
            SetError(DescribeError(ex));
        }
    }

    private void InitializeTray()
    {
        try
        {
            var iconPath = Path.Combine(AppContext.BaseDirectory, "Assets", "OneAgent.ico");
            _tray = new TrayIcon(iconPath);
            _tray.ShowRequested += () => DispatcherQueue.TryEnqueue(() =>
            {
                try
                {
                    Activate();
                }
                catch
                {
                    // Activation can fail during shutdown.
                }
            });
            _tray.ExitRequested += () => DispatcherQueue.TryEnqueue(Close);
        }
        catch
        {
            _tray = null;
        }
    }

    private void ApplyTheme(string mode)
    {
        var dark = !string.Equals(mode, "light", StringComparison.OrdinalIgnoreCase);
        RootGrid.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
        MicaHelper.Apply(this, dark);
    }

    private void RefreshDynamicTexts()
    {
        WorkspaceHeaderText.Text = string.IsNullOrEmpty(_activeWorkspacePath)
            ? Localization.Get("WorkspaceHeaderDefault")
            : _activeWorkspacePath;
        if (string.IsNullOrEmpty(_activeThreadId))
        {
            ConversationHeaderText.Text = Localization.Get("ConversationHeaderDefault");
        }
        Title = Localization.Get("WindowTitle");
        var statusText = Localization.Get(_statusKey);
        SidebarStatusText.Text = statusText;
        NoWorkspacesText.Visibility = _workspaces.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        NoThreadsText.Visibility = _threads.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        EmptyTimelineText.Visibility = _timeline.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        UpdatePendingUi();
        DiffSummaryText.Text = _diffSummary;
        SkillWorkspaceText.Text = string.IsNullOrEmpty(_activeWorkspacePath)
            ? Localization.Get("SkillNoWorkspace")
            : Localization.Format("SkillWorkspaceFormat", _activeWorkspacePath);
        SkillStateText.Text = _skillState;
        SkillDetailText.Text = _skillDetail;
        SkillLockPathText.Text = _skillLockPath;
        SkillMessageText.Text = _skillMessage;
        DiagLogPathText.Text = Localization.Format("DiagLogPathFormat", Diagnostics.Instance.LogFilePath);
        DiagDataDirText.Text = Localization.Format("DiagDataDirFormat", _launcher.Paths.DataDir);
        DiagPipeText.Text = Localization.Format("DiagPipeFormat", _launcher.Paths.PipePath);
        DebugToggleButton.Content = Localization.Get(Diagnostics.Instance.Enabled ? "DiagnosticsDebugDisable" : "DiagnosticsDebugEnable");
    }

    private void SetStatusKey(string key)
    {
        _statusKey = key;
        SidebarStatusText.Text = Localization.Get(key);
    }

    private void SetError(string message)
    {
        ErrorText.Text = message ?? "";
        ErrorBanner.Visibility = string.IsNullOrWhiteSpace(message) ? Visibility.Collapsed : Visibility.Visible;
    }

    private void ClearError()
    {
        ErrorText.Text = "";
        ErrorBanner.Visibility = Visibility.Collapsed;
    }

    private static string DescribeError(Exception ex)
    {
        if (ex is IpcCallException call)
        {
            return string.IsNullOrEmpty(call.Error.ErrorCode)
                ? call.Error.Message
                : call.Error.ErrorCode + ": " + call.Error.Message;
        }
        return string.IsNullOrWhiteSpace(ex.Message) ? ex.GetType().Name : ex.Message;
    }

    private void UpdateMemoryTimer()
    {
        if (Diagnostics.Instance.Enabled)
        {
            _memoryTimer?.Start();
        }
        else
        {
            _memoryTimer?.Stop();
        }
    }

    private void AppWindow_Changed(Microsoft.UI.Windowing.AppWindow sender, Microsoft.UI.Windowing.AppWindowChangedEventArgs args)
    {
        if (_enforcingMinSize || !args.DidSizeChange)
        {
            return;
        }
        var size = sender.Size;
        var width = Math.Max(size.Width, 960);
        var height = Math.Max(size.Height, 600);
        if (width == size.Width && height == size.Height)
        {
            return;
        }
        _enforcingMinSize = true;
        try
        {
            sender.Resize(new global::Windows.Graphics.SizeInt32 { Width = width, Height = height });
        }
        catch
        {
            // Minimum-size enforcement is best effort.
        }
        finally
        {
            _enforcingMinSize = false;
        }
    }

    private void OnConnectionChanged(bool connected)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_shuttingDown)
            {
                return;
            }
            _connected = connected;
            if (connected)
            {
                _reconnectTimer?.Stop();
                ClearError();
                SetStatusKey("StatusConnected");
                _ = SafeAsync(RefreshAllAsync);
            }
            else
            {
                SetStatusKey("StatusOffline");
                _reconnectTimer?.Start();
            }
        });
    }

    private void OnProtocolError(string errorCode, string message)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_shuttingDown)
            {
                SetError(Localization.Format("ErrorProtocolFormat", errorCode, message));
            }
        });
    }

    private void OnEventReceived(JsonObject ev)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_shuttingDown)
            {
                return;
            }
            try
            {
                ApplyPushEvent(ev);
            }
            catch
            {
                // Malformed push payloads must not take down the workbench loop.
            }
        });
    }

    private async Task ConnectDaemonAsync()
    {
        if (_shuttingDown || _connected)
        {
            return;
        }
        SetStatusKey("StatusConnecting");
        if (!await _launcher.EnsureRunningAsync(Diagnostics.Instance.Enabled, 5000, CancellationToken.None))
        {
            SetError(Localization.Get("ErrorDaemonUnavailable"));
            SetStatusKey("StatusOffline");
            _reconnectTimer?.Start();
            return;
        }
        if (!_launcher.ReadBootToken(out var token, out var tokenError))
        {
            SetError(tokenError);
            SetStatusKey("StatusOffline");
            _reconnectTimer?.Start();
            return;
        }
        try
        {
            await _ipc.ConnectAsync(_launcher.Paths.PipePath, token, CancellationToken.None);
            token = "";
        }
        catch (Exception ex)
        {
            token = "";
            SetError(DescribeError(ex));
            SetStatusKey("StatusOffline");
            _reconnectTimer?.Start();
        }
    }

    private async Task RefreshAllAsync()
    {
        await RefreshDaemonStatusAsync();
        await RefreshWorkspacesAsync();
        await RefreshThreadsAsync();
        await RefreshApprovalsAsync();
        await _ipc.CallAsync("events.subscribe", new JsonObject());
        await RefreshSkillStatusAsync();
        if (!string.IsNullOrEmpty(_activeThreadId))
        {
            await RefreshDiffAsync();
        }
    }

    private async Task RefreshDaemonStatusAsync()
    {
        var result = await _ipc.CallAsync("daemon.status", new JsonObject());
        DaemonInfoBox.Text = result?.ToJsonString(IndentedJson) ?? "{}";
        if (Diagnostics.Instance.Enabled)
        {
            Diagnostics.Instance.RecordMemorySample(_launcher.DaemonPid, Diagnostics.Instance.NewTraceId());
        }
    }

    private async Task RefreshWorkspacesAsync()
    {
        var result = await _ipc.CallAsync("workspace.list", new JsonObject());
        var items = new List<WorkspaceItem>();
        if (result?["workspaces"] is JsonArray array)
        {
            foreach (var node in array)
            {
                if (node is not JsonObject obj)
                {
                    continue;
                }
                var id = GetString(obj, "id");
                if (string.IsNullOrEmpty(id))
                {
                    continue;
                }
                items.Add(new WorkspaceItem
                {
                    Id = id,
                    Name = GetString(obj, "name"),
                    RootPath = GetString(obj, "root_path"),
                });
            }
        }
        _suppressSelectionEvents = true;
        _workspaces.Clear();
        foreach (var item in items)
        {
            _workspaces.Add(item);
        }
        var selected = _workspaces.FirstOrDefault(w => w.Id == _activeWorkspaceId);
        if (selected == null && _workspaces.Count > 0)
        {
            selected = _workspaces[0];
        }
        if (selected != null)
        {
            _activeWorkspaceId = selected.Id;
            _activeWorkspacePath = selected.RootPath;
            WorkspacesList.SelectedItem = selected;
        }
        else
        {
            _activeWorkspaceId = "";
            _activeWorkspacePath = "";
            WorkspacesList.SelectedItem = null;
        }
        _suppressSelectionEvents = false;
        RefreshDynamicTexts();
    }

    private async Task RefreshThreadsAsync()
    {
        var result = await _ipc.CallAsync("thread.list", new JsonObject());
        var items = new List<ThreadItem>();
        if (result?["threads"] is JsonArray array)
        {
            foreach (var node in array)
            {
                if (node is not JsonObject obj)
                {
                    continue;
                }
                var id = GetString(obj, "id");
                if (string.IsNullOrEmpty(id))
                {
                    continue;
                }
                if (GetBool(obj, "is_archived"))
                {
                    continue;
                }
                items.Add(new ThreadItem
                {
                    Id = id,
                    ProjectId = GetString(obj, "project_id"),
                    Title = GetString(obj, "title"),
                    Status = GetString(obj, "status"),
                    WorkspacePath = GetString(obj, "workspace_path"),
                });
            }
        }
        _suppressSelectionEvents = true;
        _threads.Clear();
        foreach (var item in items)
        {
            _threads.Add(item);
        }
        ThreadItem? selected = _threads.FirstOrDefault(t => t.Id == _activeThreadId);
        var activeMissing = selected == null;
        if (selected == null && _threads.Count > 0)
        {
            selected = _threads[0];
        }
        ThreadsList.SelectedItem = selected;
        _suppressSelectionEvents = false;
        RefreshDynamicTexts();
        if (selected != null && (activeMissing || string.IsNullOrEmpty(_activeThreadId)))
        {
            await SelectThreadInternalAsync(selected.Id);
        }
        else
        {
            UpdateComposerState();
        }
    }

    private async Task RefreshApprovalsAsync()
    {
        var result = await _ipc.CallAsync("approval.list", new JsonObject());
        var items = new List<ApprovalItem>();
        if (result?["pending"] is JsonArray array)
        {
            foreach (var node in array)
            {
                if (node is JsonObject obj)
                {
                    items.Add(ParseApproval(obj, ""));
                }
            }
        }
        _approvals.Clear();
        foreach (var item in items)
        {
            _approvals.Add(item);
        }
        UpdatePendingUi();
    }

    private async Task SelectThreadInternalAsync(string threadId)
    {
        if (string.IsNullOrEmpty(threadId))
        {
            return;
        }
        _activeThreadId = threadId;
        var thread = _threads.FirstOrDefault(t => t.Id == threadId);
        if (thread != null)
        {
            ConversationHeaderText.Text = thread.DisplayTitle;
            if (!string.IsNullOrEmpty(thread.WorkspacePath))
            {
                _activeWorkspacePath = thread.WorkspacePath;
            }
            _suppressSelectionEvents = true;
            var workspace = _workspaces.FirstOrDefault(w => w.Id == thread.ProjectId || w.RootPath == thread.WorkspacePath);
            if (workspace != null)
            {
                _activeWorkspaceId = workspace.Id;
                WorkspacesList.SelectedItem = workspace;
            }
            ThreadsList.SelectedItem = thread;
            _suppressSelectionEvents = false;
        }
        else
        {
            ConversationHeaderText.Text = Localization.Get("ConversationHeaderDefault");
        }
        if (!_timelineByThread.ContainsKey(threadId))
        {
            _timelineByThread[threadId] = new List<TimelineItem>();
        }
        await LoadThreadHistoryAsync(threadId);
        SyncActiveTimelineFromStore(threadId);
        RefreshDynamicTexts();
        await RefreshSkillStatusAsync();
        await RefreshDiffAsync();
        UpdateComposerState();
    }

    private async Task LoadThreadHistoryAsync(string threadId)
    {
        var result = await _ipc.CallAsync("events.replay", new JsonObject
        {
            ["thread_id"] = threadId,
            ["after_seq"] = 0,
            ["limit"] = 500,
        });
        if (!_timelineByThread.TryGetValue(threadId, out var list))
        {
            list = new List<TimelineItem>();
            _timelineByThread[threadId] = list;
        }
        list.Clear();
        if (result?["events"] is JsonArray events)
        {
            foreach (var node in events)
            {
                if (node is not JsonObject record)
                {
                    continue;
                }
                var kind = GetString(record, "kind");
                var data = ExtractPayload(record["payload"]);
                if (data == null)
                {
                    continue;
                }
                ApplyReplayEvent(threadId, list, kind, data, GetLong(record, "seq"));
            }
        }
    }

    private static JsonObject? ExtractPayload(JsonNode? payload)
    {
        if (payload is JsonObject obj)
        {
            return obj;
        }
        if (payload is JsonValue value && value.TryGetValue<string>(out var raw))
        {
            try
            {
                return JsonNode.Parse(raw) as JsonObject;
            }
            catch
            {
                return null;
            }
        }
        return null;
    }

    private void ApplyReplayEvent(string threadId, List<TimelineItem> list, string kind, JsonObject data, long seq)
    {
        switch (kind)
        {
            case "user_message":
            {
                var text = GetString(data, "text");
                var turnId = GetString(data, "turn_id");
                if (!string.IsNullOrEmpty(text))
                {
                    var id = string.IsNullOrEmpty(turnId) ? "user_replay_" + seq : "user_" + turnId;
                    UpsertInList(list, new TimelineItem { Id = id, Kind = "user", Text = text });
                }
                break;
            }
            case "turn.started":
            {
                var turnId = GetString(data, "turn_id");
                if (!string.IsNullOrEmpty(turnId))
                {
                    _activeTurns[threadId] = turnId;
                    var id = "stream_" + turnId;
                    if (list.All(x => x.Id != id))
                    {
                        UpsertInList(list, new TimelineItem { Id = id, Kind = "assistant", Streaming = true });
                    }
                }
                break;
            }
            case "turn.delta":
            {
                var turnId = GetString(data, "turn_id");
                if (string.IsNullOrEmpty(turnId))
                {
                    break;
                }
                var text = GetString(data, "text");
                var thought = GetBool(data, "thought");
                var id = "stream_" + turnId;
                var existing = list.FirstOrDefault(x => x.Id == id);
                var newItem = new TimelineItem
                {
                    Id = id,
                    Kind = "assistant",
                    Text = (existing?.Text ?? "") + (thought ? "" : text),
                    Thought = (existing?.Thought ?? "") + (thought ? text : ""),
                    Streaming = existing?.Streaming ?? true,
                };
                UpsertInList(list, newItem);
                break;
            }
            case "tool.update":
            {
                var toolId = GetString(data, "tool_call_id");
                var title = GetString(data, "title");
                var status = GetString(data, "status");
                var id = "tool_" + (string.IsNullOrEmpty(toolId) ? title : toolId);
                UpsertInList(list, new TimelineItem
                {
                    Id = id,
                    Kind = "tool",
                    ToolTitle = title,
                    ToolStatus = status,
                });
                break;
            }
            case "turn.completed":
            {
                var turnId = GetString(data, "turn_id");
                if (!string.IsNullOrEmpty(turnId))
                {
                    if (_activeTurns.TryGetValue(threadId, out var active) && active == turnId)
                    {
                        _activeTurns.Remove(threadId);
                    }
                    var id = "stream_" + turnId;
                    var existing = list.FirstOrDefault(x => x.Id == id);
                    if (existing != null)
                    {
                        UpsertInList(list, new TimelineItem
                        {
                            Id = existing.Id,
                            Kind = "assistant",
                            Text = existing.Text,
                            Thought = existing.Thought,
                            Streaming = false,
                        });
                    }
                }
                break;
            }
            case "approval.resolved":
            {
                var approvalId = GetString(data, "id");
                RemoveApproval(approvalId);
                break;
            }
        }
    }

    private static void UpsertInList(List<TimelineItem> list, TimelineItem item)
    {
        var index = list.FindIndex(x => x.Id == item.Id);
        if (index >= 0)
        {
            list[index] = item;
        }
        else
        {
            list.Add(item);
        }
    }

    private void SyncActiveTimelineFromStore(string threadId)
    {
        _timeline.Clear();
        if (_timelineByThread.TryGetValue(threadId, out var list))
        {
            foreach (var item in list)
            {
                _timeline.Add(item);
            }
        }
        EmptyTimelineText.Visibility = _timeline.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        ScrollTimelineToEnd();
    }

    private void ScrollTimelineToEnd()
    {
        if (_timeline.Count > 0)
        {
            try
            {
                TimelineList.ScrollIntoView(_timeline[^1]);
            }
            catch
            {
                // Scrolling is best effort before layout completes.
            }
        }
    }

    private void UpsertTimelineItem(string threadId, TimelineItem item)
    {
        if (!_timelineByThread.TryGetValue(threadId, out var list))
        {
            list = new List<TimelineItem>();
            _timelineByThread[threadId] = list;
        }
        UpsertInList(list, item);
        if (threadId == _activeThreadId)
        {
            var index = -1;
            for (var i = 0; i < _timeline.Count; i++)
            {
                if (_timeline[i].Id == item.Id)
                {
                    index = i;
                    break;
                }
            }
            if (index >= 0)
            {
                _timeline[index] = item;
            }
            else
            {
                _timeline.Add(item);
            }
            EmptyTimelineText.Visibility = Visibility.Collapsed;
            ScrollTimelineToEnd();
        }
    }

    private TimelineItem? FindTimelineItem(string threadId, string id)
    {
        if (!_timelineByThread.TryGetValue(threadId, out var list))
        {
            return null;
        }
        return list.FirstOrDefault(x => x.Id == id);
    }

    private void ApplyPushEvent(JsonObject ev)
    {
        var eventName = GetString(ev, "event");
        var threadId = GetString(ev, "thread_id");
        var data = ev["data"] as JsonObject ?? ev;
        switch (eventName)
        {
            case "user_message":
            {
                var turnId = GetString(data, "turn_id");
                var text = GetString(data, "text");
                if (string.IsNullOrEmpty(text))
                {
                    break;
                }
                var id = string.IsNullOrEmpty(turnId) ? "user_" + Guid.NewGuid().ToString("N") : "user_" + turnId;
                var list = GetTimelineStore(threadId);
                if (list.Any(x => x.Kind == "user" && x.Text == text))
                {
                    break;
                }
                UpsertTimelineItem(threadId, new TimelineItem { Id = id, Kind = "user", Text = text });
                break;
            }
            case "turn.started":
            {
                var turnId = GetString(data, "turn_id");
                if (!string.IsNullOrEmpty(turnId))
                {
                    _activeTurns[threadId] = turnId;
                    UpsertTimelineItem(threadId, new TimelineItem { Id = "stream_" + turnId, Kind = "assistant", Streaming = true });
                }
                UpdateThreadLocal(threadId, "running");
                break;
            }
            case "turn.delta":
            {
                var turnId = GetString(data, "turn_id");
                if (string.IsNullOrEmpty(turnId))
                {
                    break;
                }
                var id = "stream_" + turnId;
                var existing = FindTimelineItem(threadId, id);
                var text = GetString(data, "text");
                var thought = GetBool(data, "thought");
                var updated = new TimelineItem
                {
                    Id = id,
                    Kind = "assistant",
                    Text = (existing?.Text ?? "") + (thought ? "" : text),
                    Thought = (existing?.Thought ?? "") + (thought ? text : ""),
                    Streaming = existing?.Streaming ?? true,
                };
                UpsertTimelineItem(threadId, updated);
                break;
            }
            case "tool.update":
            {
                var toolId = GetString(data, "tool_call_id");
                var title = GetString(data, "title");
                var status = GetString(data, "status");
                var id = "tool_" + (string.IsNullOrEmpty(toolId) ? title : toolId);
                var existing = FindTimelineItem(threadId, id);
                UpsertTimelineItem(threadId, new TimelineItem
                {
                    Id = id,
                    Kind = "tool",
                    ToolTitle = string.IsNullOrEmpty(title) ? (existing?.ToolTitle ?? "") : title,
                    ToolStatus = status,
                });
                break;
            }
            case "approval.created":
            {
                var item = ParseApproval(data, threadId);
                if (!string.IsNullOrEmpty(item.Id))
                {
                    var idx = _approvals.ToList().FindIndex(a => a.Id == item.Id);
                    if (idx >= 0)
                    {
                        _approvals[idx] = item;
                    }
                    else
                    {
                        _approvals.Add(item);
                    }
                    UpdatePendingUi();
                    UpdateThreadLocal(item.ThreadId, "approval_pending");
                }
                break;
            }
            case "approval.resolved":
            {
                var approvalId = GetString(data, "id");
                RemoveApproval(approvalId);
                break;
            }
            case "turn.completed":
            {
                var turnId = GetString(data, "turn_id");
                if (!string.IsNullOrEmpty(turnId))
                {
                    _activeTurns.Remove(threadId);
                    var existing = FindTimelineItem(threadId, "stream_" + turnId);
                    if (existing != null)
                    {
                        UpsertTimelineItem(threadId, new TimelineItem
                        {
                            Id = existing.Id,
                            Kind = "assistant",
                            Text = existing.Text,
                            Thought = existing.Thought,
                            Streaming = false,
                        });
                    }
                }
                var state = GetString(data, "state");
                var errorText = GetString(data, "error");
                var errorCode = GetString(data, "error_code");
                UpdateThreadLocal(threadId, state == "failed" ? "failed" : "idle");
                if (state == "failed" && !string.IsNullOrEmpty(errorText))
                {
                    SetError(string.IsNullOrEmpty(errorCode) ? errorText : errorCode + ": " + errorText);
                }
                if (threadId == _activeThreadId)
                {
                    _ = SafeAsync(async () =>
                    {
                        await RefreshApprovalsAsync();
                        await RefreshDiffAsync();
                        await RefreshSkillStatusAsync();
                    });
                }
                break;
            }
            case "thread.updated":
            {
                var threadIdFromData = GetString(data, "id");
                if (string.IsNullOrEmpty(threadIdFromData))
                {
                    threadIdFromData = threadId;
                }
                UpdateThreadLocal(threadIdFromData, GetString(data, "status"), GetString(data, "title"));
                break;
            }
        }
    }

    private List<TimelineItem> GetTimelineStore(string threadId)
    {
        if (string.IsNullOrEmpty(threadId))
        {
            return new List<TimelineItem>();
        }
        if (!_timelineByThread.TryGetValue(threadId, out var list))
        {
            list = new List<TimelineItem>();
            _timelineByThread[threadId] = list;
        }
        return list;
    }

    private static ApprovalItem ParseApproval(JsonObject data, string fallbackThreadId)
    {
        var threadId = GetString(data, "thread_id");
        if (string.IsNullOrEmpty(threadId))
        {
            threadId = fallbackThreadId;
        }
        return new ApprovalItem
        {
            Id = GetString(data, "id"),
            ThreadId = threadId,
            ToolName = GetString(data, "tool_name"),
            TargetPath = GetString(data, "target_path"),
            Command = GetString(data, "command"),
            RiskLevel = GetString(data, "risk_level"),
            ExpiresAt = GetString(data, "expires_at"),
        };
    }

    private void RemoveApproval(string approvalId)
    {
        if (string.IsNullOrEmpty(approvalId))
        {
            return;
        }
        var existing = _approvals.FirstOrDefault(a => a.Id == approvalId);
        if (existing != null)
        {
            _approvals.Remove(existing);
            UpdatePendingUi();
            if (!string.IsNullOrEmpty(existing.ThreadId))
            {
                var thread = _threads.FirstOrDefault(t => t.Id == existing.ThreadId);
                if (thread != null && thread.Status == "approval_pending")
                {
                    UpdateThreadLocal(thread.Id, "running");
                }
            }
        }
    }

    private void UpdatePendingUi()
    {
        var pending = _approvals.Count > 0;
        PendingBadge.Visibility = pending ? Visibility.Visible : Visibility.Collapsed;
        ApprovalsScroll.Visibility = pending ? Visibility.Visible : Visibility.Collapsed;
        PendingBadgeText.Text = Localization.Format("PendingApprovalBadgeFormat", _approvals.Count);
    }

    private void UpdateThreadLocal(string threadId, string status, string? title = null)
    {
        if (string.IsNullOrEmpty(threadId))
        {
            return;
        }
        var index = -1;
        for (var i = 0; i < _threads.Count; i++)
        {
            if (_threads[i].Id == threadId)
            {
                index = i;
                break;
            }
        }
        if (index < 0)
        {
            return;
        }
        var old = _threads[index];
        var updated = new ThreadItem
        {
            Id = old.Id,
            ProjectId = old.ProjectId,
            Title = string.IsNullOrEmpty(title) ? old.Title : title!,
            Status = string.IsNullOrEmpty(status) ? old.Status : status,
            WorkspacePath = old.WorkspacePath,
        };
        _suppressSelectionEvents = true;
        _threads[index] = updated;
        if (_activeThreadId == threadId)
        {
            ThreadsList.SelectedItem = updated;
            ConversationHeaderText.Text = updated.DisplayTitle;
        }
        _suppressSelectionEvents = false;
        UpdateComposerState();
    }

    private void UpdateComposerState()
    {
        var running = false;
        if (!string.IsNullOrEmpty(_activeThreadId))
        {
            var thread = _threads.FirstOrDefault(t => t.Id == _activeThreadId);
            running = _activeTurns.ContainsKey(_activeThreadId) ||
                      (thread != null && (thread.Status == "running" || thread.Status == "approval_pending"));
        }
        SendButton.Visibility = running ? Visibility.Collapsed : Visibility.Visible;
        StopButton.Visibility = running ? Visibility.Visible : Visibility.Collapsed;
    }

    private async Task RefreshSkillStatusAsync()
    {
        await LoadSkillStatusAsync("skill.status");
    }

    private async Task LoadSkillStatusAsync(string method)
    {
        var workspacePath = !string.IsNullOrEmpty(_activeWorkspacePath) ? _activeWorkspacePath : "";
        if (string.IsNullOrEmpty(workspacePath))
        {
            _skillState = Localization.Get("SkillNoWorkspace");
            _skillDetail = "";
            _skillLockPath = "";
            _skillMessage = "";
            _driftFiles.Clear();
            RefreshDynamicTexts();
            return;
        }
        var result = await _ipc.CallAsync(method, new JsonObject { ["workspace_path"] = workspacePath });
        JsonObject? stateObj = result as JsonObject;
        if (method == "skill.lock" && stateObj?["status"] is JsonObject nested)
        {
            stateObj = nested;
        }
        if (stateObj == null)
        {
            return;
        }
        var locked = GetBool(stateObj, "locked");
        var valid = GetBool(stateObj, "valid");
        var fileCount = (int)GetLong(stateObj, "file_count");
        var lockPath = GetString(stateObj, "lock_path");
        var message = GetString(stateObj, "message");
        _skillState = locked
            ? Localization.Get(valid ? "SkillStateLockedValid" : "SkillStateDrifted")
            : Localization.Get("SkillStateUnlocked");
        _skillDetail = locked
            ? Localization.Format("SkillFileCountFormat", fileCount)
            : Localization.Get("SkillUnlockedHint");
        _skillLockPath = string.IsNullOrEmpty(lockPath) ? "" : Localization.Format("SkillLockPathFormat", lockPath);
        _skillMessage = message;
        _driftFiles.Clear();
        if (stateObj["drift_files"] is JsonArray drift)
        {
            foreach (var node in drift)
            {
                if (node is JsonValue value && value.TryGetValue<string>(out var file) && !string.IsNullOrEmpty(file))
                {
                    _driftFiles.Add(file);
                }
            }
        }
        RefreshDynamicTexts();
    }

    private async Task RefreshDiffAsync()
    {
        if (string.IsNullOrEmpty(_activeThreadId))
        {
            _diffSummary = "";
            DiffBox.Text = "";
            DiffSummaryText.Text = "";
            return;
        }
        var result = await _ipc.CallAsync("git.diff", new JsonObject { ["thread_id"] = _activeThreadId });
        var patch = GetString(result as JsonObject, "patch");
        var added = GetLong(result as JsonObject, "added");
        var removed = GetLong(result as JsonObject, "removed");
        DiffBox.Text = patch;
        _diffSummary = Localization.Format("DiffSummaryFormat", added, removed);
        DiffSummaryText.Text = _diffSummary;
    }

    private async Task ResolveApprovalAsync(string approvalId, bool allow)
    {
        if (string.IsNullOrEmpty(approvalId))
        {
            return;
        }
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        var item = _approvals.FirstOrDefault(a => a.Id == approvalId);
        if (allow && item != null && item.IsHighRisk)
        {
            var outcome = await WindowsHelloApprover.VerifyAsync(Localization.Format("HelloApprovalPrompt", item.ToolLine));
            if (outcome != HelloOutcome.Verified)
            {
                var key = outcome switch
                {
                    HelloOutcome.Canceled => "HelloCanceled",
                    HelloOutcome.Unavailable => "HelloUnavailable",
                    HelloOutcome.Denied => "HelloDenied",
                    _ => "HelloFailed",
                };
                SetError(Localization.Get(key));
                return;
            }
        }
        var parameters = new JsonObject
        {
            ["approval_id"] = approvalId,
            ["allow"] = allow,
            ["actor"] = "windows-desktop",
            ["reason"] = allow ? "windows desktop approve" : "windows desktop deny",
        };
        await _ipc.CallAsync("approval.resolve", parameters);
        RemoveApproval(approvalId);
    }

    private async Task AddWorkspaceAsync()
    {
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        var path = WorkspacePathBox.Text.Trim();
        if (string.IsNullOrEmpty(path))
        {
            SetError(Localization.Get("ErrorWorkspacePathRequired"));
            return;
        }
        var trimmed = path.TrimEnd('\\', '/');
        var name = Path.GetFileName(trimmed);
        if (string.IsNullOrEmpty(name))
        {
            name = trimmed;
        }
        await _ipc.CallAsync("workspace.add", new JsonObject { ["name"] = name, ["root_path"] = path });
        WorkspacePathBox.Text = "";
        AddWorkspacePanel.Visibility = Visibility.Collapsed;
        await RefreshWorkspacesAsync();
        await RefreshSkillStatusAsync();
    }

    private async Task CreateThreadAsync()
    {
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        var parameters = new JsonObject
        {
            ["title"] = Localization.Get("NewThreadDefault"),
            ["driver_id"] = "claude",
        };
        if (!string.IsNullOrEmpty(_activeWorkspaceId))
        {
            parameters["project_id"] = _activeWorkspaceId;
        }
        if (!string.IsNullOrEmpty(_activeWorkspacePath))
        {
            parameters["workspace_path"] = _activeWorkspacePath;
        }
        var result = await _ipc.CallAsync("thread.create", parameters);
        var newId = GetString(result as JsonObject, "id");
        await RefreshThreadsAsync();
        if (!string.IsNullOrEmpty(newId))
        {
            await SelectThreadInternalAsync(newId);
        }
    }

    private async Task SendPromptAsync()
    {
        var prompt = PromptBox.Text.Trim();
        if (string.IsNullOrEmpty(prompt))
        {
            return;
        }
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        if (string.IsNullOrEmpty(_activeThreadId))
        {
            SetError(Localization.Get("ErrorSelectThreadFirst"));
            return;
        }
        var threadId = _activeThreadId;
        PromptBox.Text = "";
        UpsertTimelineItem(threadId, new TimelineItem
        {
            Id = "local_user_" + Guid.NewGuid().ToString("N"),
            Kind = "user",
            Text = prompt,
        });
        UpdateThreadLocal(threadId, "running");
        var result = await _ipc.CallAsync("turn.start", new JsonObject
        {
            ["thread_id"] = threadId,
            ["prompt"] = prompt,
            ["driver_id"] = "claude",
        });
        var turnId = GetString(result as JsonObject, "turn_id");
        if (!string.IsNullOrEmpty(turnId))
        {
            _activeTurns[threadId] = turnId;
        }
        UpdateComposerState();
    }

    private async Task CancelTurnAsync()
    {
        if (string.IsNullOrEmpty(_activeThreadId))
        {
            return;
        }
        var threadId = _activeThreadId;
        await _ipc.CallAsync("turn.cancel", new JsonObject { ["thread_id"] = threadId });
        _activeTurns.Remove(threadId);
        UpdateThreadLocal(threadId, "idle");
    }

    private void ShowInspectorPanel(string panel)
    {
        DiffPanel.Visibility = panel == "diff" ? Visibility.Visible : Visibility.Collapsed;
        SkillsPanel.Visibility = panel == "skills" ? Visibility.Visible : Visibility.Collapsed;
        DiagnosticsPanel.Visibility = panel == "diagnostics" ? Visibility.Visible : Visibility.Collapsed;
    }

    private async Task RefreshInspectorAsync()
    {
        if (DiagnosticsPanel.Visibility == Visibility.Visible || DiffPanel.Visibility == Visibility.Collapsed && SkillsPanel.Visibility == Visibility.Collapsed)
        {
            await RefreshDaemonStatusAsync();
            RefreshDynamicTexts();
        }
        else if (SkillsPanel.Visibility == Visibility.Visible)
        {
            await RefreshSkillStatusAsync();
        }
        else
        {
            await RefreshDiffAsync();
        }
    }

    private void ToggleDiagnostics(bool? enable = null)
    {
        var next = enable ?? !Diagnostics.Instance.Enabled;
        _settings.DebugEnabled = next;
        _settings.Save(_launcher.Paths.DataDir);
        Diagnostics.Instance.Configure(_settings.EffectiveDebugEnabled, _launcher.Paths.DataDir);
        UpdateMemoryTimer();
        if (Diagnostics.Instance.Enabled)
        {
            Diagnostics.Instance.RecordMemorySample(_launcher.DaemonPid, Diagnostics.Instance.NewTraceId());
        }
        RefreshDynamicTexts();
    }

    private static string GetString(JsonObject? obj, string key)
    {
        if (obj != null && obj[key] is JsonValue value && value.TryGetValue<string>(out var text))
        {
            return text;
        }
        return "";
    }

    private static bool GetBool(JsonObject? obj, string key)
    {
        if (obj != null && obj[key] is JsonValue value && value.TryGetValue<bool>(out var flag))
        {
            return flag;
        }
        return false;
    }

    private static long GetLong(JsonObject? obj, string key)
    {
        if (obj != null && obj[key] is JsonValue value)
        {
            if (value.TryGetValue<long>(out var asLong))
            {
                return asLong;
            }
            if (value.TryGetValue<int>(out var asInt))
            {
                return asInt;
            }
        }
        return 0;
    }

    // ---- Event handlers ----

    private void TerminalButton_Click(object sender, RoutedEventArgs e)
    {
        if (TerminalHost.Visibility == Visibility.Visible)
        {
            TerminalDrawer.Stop();
            TerminalHost.Visibility = Visibility.Collapsed;
            return;
        }
        TerminalHost.Visibility = Visibility.Visible;
        var cwd = !string.IsNullOrEmpty(_activeWorkspacePath) && Directory.Exists(_activeWorkspacePath)
            ? _activeWorkspacePath
            : Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        TerminalDrawer.Start(cwd);
    }

    private void TerminalDrawer_CloseRequested(object? sender, EventArgs e)
    {
        TerminalDrawer.Stop();
        TerminalHost.Visibility = Visibility.Collapsed;
    }

    private async void RefreshButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(async () =>
        {
            if (!_connected)
            {
                await ConnectDaemonAsync();
            }
            else
            {
                await RefreshAllAsync();
            }
        });
    }

    private async void SettingsButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(async () =>
        {
            var dialog = new SettingsDialog { XamlRoot = RootGrid.XamlRoot, RequestedTheme = RootGrid.RequestedTheme };
            if (dialog.Content is FrameworkElement dialogContent)
            {
                dialogContent.RequestedTheme = RootGrid.RequestedTheme;
            }
            dialog.Configure(_settings);
            dialog.ThemeSelected += mode =>
            {
                _settings.ThemeMode = mode;
                _settings.Save(_launcher.Paths.DataDir);
                ApplyTheme(mode);
                dialog.RequestedTheme = RootGrid.RequestedTheme;
                if (dialog.Content is FrameworkElement content)
                {
                    content.RequestedTheme = RootGrid.RequestedTheme;
                }
            };
            dialog.LanguageSelected += language =>
            {
                _settings.Language = language;
                _settings.Save(_launcher.Paths.DataDir);
                Localization.SetLanguage(language);
                RefreshDynamicTexts();
            };
            dialog.DebugToggled += on => ToggleDiagnostics(on);
            await dialog.ShowAsync();
        });
    }

    private void DismissError_Click(object sender, RoutedEventArgs e)
    {
        ClearError();
    }

    private void ToggleAddWorkspaceButton_Click(object sender, RoutedEventArgs e)
    {
        AddWorkspacePanel.Visibility = AddWorkspacePanel.Visibility == Visibility.Visible
            ? Visibility.Collapsed
            : Visibility.Visible;
    }

    private async void AddWorkspaceButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(AddWorkspaceAsync);
    }

    private void WorkspacesList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressSelectionEvents)
        {
            return;
        }
        if (WorkspacesList.SelectedItem is WorkspaceItem workspace)
        {
            _activeWorkspaceId = workspace.Id;
            _activeWorkspacePath = workspace.RootPath;
            RefreshDynamicTexts();
            if (_connected)
            {
                _ = SafeAsync(RefreshSkillStatusAsync);
            }
        }
    }

    private async void NewThreadButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(CreateThreadAsync);
    }

    private void ThreadsList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressSelectionEvents)
        {
            return;
        }
        if (ThreadsList.SelectedItem is ThreadItem thread && _connected)
        {
            _ = SafeAsync(() => SelectThreadInternalAsync(thread.Id));
        }
    }

    private async void ApprovalDeny_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement element && element.Tag is string approvalId)
        {
            await SafeAsync(() => ResolveApprovalAsync(approvalId, false));
        }
    }

    private async void ApprovalApprove_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement element && element.Tag is string approvalId)
        {
            await SafeAsync(() => ResolveApprovalAsync(approvalId, true));
        }
    }

    private void PromptBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key != VirtualKey.Enter)
        {
            return;
        }
        var state = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control);
        if ((state & CoreVirtualKeyStates.Down) == CoreVirtualKeyStates.Down)
        {
            e.Handled = true;
            _ = SafeAsync(SendPromptAsync);
        }
    }

    private async void SendButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(SendPromptAsync);
    }

    private async void StopButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(CancelTurnAsync);
    }

    private void DiffTabButton_Click(object sender, RoutedEventArgs e)
    {
        ShowInspectorPanel("diff");
        _ = SafeAsync(RefreshDiffAsync);
    }

    private void SkillsTabButton_Click(object sender, RoutedEventArgs e)
    {
        ShowInspectorPanel("skills");
        _ = SafeAsync(RefreshSkillStatusAsync);
    }

    private void DiagnosticsTabButton_Click(object sender, RoutedEventArgs e)
    {
        ShowInspectorPanel("diagnostics");
        RefreshDynamicTexts();
        _ = SafeAsync(RefreshDaemonStatusAsync);
    }

    private async void RefreshInspectorButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(RefreshInspectorAsync);
    }

    private async void LockSkillsButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(() => LoadSkillStatusAsync("skill.lock"));
    }

    private async void VerifySkillsButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(() => LoadSkillStatusAsync("skill.verify"));
    }

    private async void RefreshSkillsButton_Click(object sender, RoutedEventArgs e)
    {
        await SafeAsync(RefreshSkillStatusAsync);
    }

    private void DebugToggleButton_Click(object sender, RoutedEventArgs e)
    {
        ToggleDiagnostics();
    }

    private void MainWindow_Closed(object sender, WindowEventArgs args)
    {
        _shuttingDown = true;
        _reconnectTimer?.Stop();
        _memoryTimer?.Stop();
        try
        {
            TerminalDrawer.Stop();
        }
        catch
        {
            // Ignore terminal teardown races.
        }
        _tray?.Dispose();
        _tray = null;
        _ = _ipc.DisposeAsync().AsTask();
    }
}
