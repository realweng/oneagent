using System.Collections.ObjectModel;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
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
    private const int MaxUpdateNotesDisplayChars = 2048;

    private readonly NamedPipeIpcClient _ipc = new();
    private readonly DaemonLauncher _launcher = new();
    private readonly ObservableCollection<WorkspaceItem> _workspaces = new();
    private readonly ObservableCollection<WorkspaceItem> _visibleWorkspaces = new();
    private readonly ObservableCollection<ThreadItem> _threads = new();
    private readonly ObservableCollection<ThreadItem> _visibleThreads = new();
    private readonly ObservableCollection<ApprovalItem> _approvals = new();
    private readonly ObservableCollection<ApprovalItem> _approvalHigh = new();
    private readonly ObservableCollection<ApprovalItem> _approvalLeft = new();
    private readonly ObservableCollection<ApprovalItem> _approvalRight = new();
    private readonly ObservableCollection<DagNodeItem> _dagNodes = new();
    private readonly ObservableCollection<WorktreeItem> _worktrees = new();
    private readonly ObservableCollection<WorktreeItem> _visibleWorktrees = new();
    private readonly ObservableCollection<DriverItem> _drivers = new();
    private readonly ObservableCollection<DriverItem> _visibleDrivers = new();
    private readonly ObservableCollection<string> _capabilities = new();
    private readonly ObservableCollection<LeaseItem> _leases = new();
    private readonly ObservableCollection<LeaseItem> _visibleLeases = new();
    private readonly Dictionary<string, string> _leaseTokens = new();
    private readonly ObservableCollection<TimelineItem> _timeline = new();
    private readonly ObservableCollection<string> _driftFiles = new();
    private readonly Dictionary<string, List<TimelineItem>> _timelineByThread = new();
    private readonly Dictionary<string, string> _activeTurns = new();
    private readonly Dictionary<string, DriverCaps> _capsByDriver = new();
    private readonly Dictionary<string, ContextState> _contextByThread = new();
    private readonly HashSet<long> _compactedCardKeys = new();
    private readonly ObservableCollection<SubagentItem> _subagents = new();
    private readonly HashSet<string> _collapsedSubagentParents = new();
    private string _quotaHandoffThreadId = "";
    private string _quotaHandoffMessage = "";
    private List<string> _quotaSuggestedDrivers = new();
    private string _wave3Notice = "";
    private List<SlashCommandOption> _slashSuggestions = new();
    private int _slashIndex;
    private bool _suppressComposerControls;
    private Task _pendingConfigTask = Task.CompletedTask;
    private string _compactingThreadId = "";
    private readonly List<Action> _localizers = new();
    private readonly SettingsStore _settings;
    private TrayIcon? _tray;
    private DispatcherTimer? _reconnectTimer;
    private DispatcherTimer? _memoryTimer;
    private DispatcherTimer? _approvalPollTimer;
    private DispatcherTimer? _countdownTimer;
    private DispatcherTimer? _updatePollTimer;
    private bool _updatePollBusy;
    private bool _updateActionBusy;
    private UpdateStatus? _updateStatus;
    private UpdateInstallResult? _updateLastInstall;
    private string _updateActionErrorCode = "";
    private string _updateActionErrorMessage = "";
    private int _updateActionErrorVersion;
    private bool _shuttingDown;
    private bool _enforcingMinSize;
    private bool _connected;
    private bool _suppressSelectionEvents;
    private bool _suppressSearchEvents;
    private bool _initializingDebugToggle;
    private bool _approvalPollBusy;
    private bool _approvalTwoColumns = true;
    private string _activeThreadId = "";
    private string _activeWorkspaceId = "";
    private string _activeWorkspacePath = "";
    private string _statusKey = "StatusConnecting";
    private string _diffSummary = "";
    private string _skillState = "";
    private string _skillDetail = "";
    private string _skillLockPath = "";
    private string _skillMessage = "";
    private string _page = "workbench";
    private string _settingsPage = "general";
    private string _inspectorPanel = "diff";
    private string _searchQuery = "";
    private string _approvalFilter = "all";
    private string _worktreeError = "";
    private string _worktreeNotice = "";
    private string _worktreeRepoPath = "";
    private string _worktreeCurrentBranch = "";
    private string _worktreeBusyKey = "";
    private bool _worktreeNoRepo;
    private WorktreeItem? _worktreeRemoveTarget;
    private string _newThreadDriver = "claude";
    private string _resolvingApprovalId = "";
    private string _leaseScope = "read";
    private int _daemonPid;
    private string _daemonVersion = "";
    private string _daemonSocketPath = "";
    private string _daemonStatusJson = "{}";

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    /// <summary>Restores and focuses the primary window when a duplicate launch is redirected here.</summary>
    public void BringToForeground()
    {
        try
        {
            var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
            ShowWindow(hwnd, 9);
            SetForegroundWindow(hwnd);
        }
        catch
        {
            // Best-effort foreground activation.
        }
    }

    public MainWindow()
    {
        _initializingDebugToggle = true;
        InitializeComponent();
        _initializingDebugToggle = false;
        _settings = SettingsStore.Load(_launcher.Paths.DataDir);
        UiTheme.Dark = !string.Equals(_settings.ThemeMode, "light", StringComparison.OrdinalIgnoreCase);
        Diagnostics.Instance.Configure(_settings.EffectiveDebugEnabled, _launcher.Paths.DataDir);
        WorkspacesList.ItemsSource = _visibleWorkspaces;
        ThreadsList.ItemsSource = _visibleThreads;
        ApprovalHighItems.ItemsSource = _approvalHigh;
        ApprovalsItems.ItemsSource = _approvalLeft;
        ApprovalRightItems.ItemsSource = _approvalRight;
        DagApprovalItems.ItemsSource = _dagNodes;
        WorktreesItems.ItemsSource = _visibleWorktrees;
        DriversItems.ItemsSource = _visibleDrivers;
        CapabilitiesItems.ItemsSource = _capabilities;
        LeasesItems.ItemsSource = _visibleLeases;
        TimelineList.ItemsSource = _timeline;
        SubagentList.ItemsSource = _subagents;
        DriftList.ItemsSource = _driftFiles;
        RegisterXamlLocalizers();
        TerminalDrawer.CloseRequested += TerminalDrawer_CloseRequested;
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
                Diagnostics.Instance.RecordMemorySample(_daemonPid > 0 ? _daemonPid : _launcher.DaemonPid, Diagnostics.Instance.NewTraceId());
            }
        };
        _approvalPollTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
        _approvalPollTimer.Tick += async (_, _) =>
        {
            if (!_connected || _shuttingDown || _approvalPollBusy)
            {
                return;
            }
            _approvalPollBusy = true;
            try
            {
                await RefreshApprovalsAsync();
            }
            catch (Exception ex)
            {
                SetError(DescribeError(ex));
            }
            finally
            {
                _approvalPollBusy = false;
            }
        };
        _countdownTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _countdownTimer.Tick += (_, _) => UpdateCountdowns();
        _updatePollTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(800) };
        _updatePollTimer.Tick += async (_, _) =>
        {
            if (!_connected || _shuttingDown || _updatePollBusy)
            {
                return;
            }
            _updatePollBusy = true;
            try
            {
                await RefreshUpdateStatusAsync(recordError: false);
            }
            catch
            {
                // Poll failures are non-fatal; connection loss stops the timer via OnConnectionChanged.
            }
            finally
            {
                _updatePollBusy = false;
            }
        };
        ApprovalsContentPanel.SizeChanged += ApprovalsContentPanel_SizeChanged;
        Closed += MainWindow_Closed;
        Title = "OneAgent";
        try
        {
            ExtendsContentIntoTitleBar = true;
            SetTitleBar(AppTitleBar);
            // Hide the system caption buttons so the in-bar 44x44 caption buttons align with the 44px top bar.
            AppWindow.TitleBar.PreferredHeightOption = Microsoft.UI.Windowing.TitleBarHeightOption.Collapsed;
            var workArea = Microsoft.UI.Windowing.DisplayArea.GetFromWindowId(
                AppWindow.Id, Microsoft.UI.Windowing.DisplayAreaFallback.Primary).WorkArea;
            var width = Math.Min(1360, workArea.Width);
            var height = Math.Min(860, workArea.Height);
            var x = workArea.X + Math.Max(0, (workArea.Width - width) / 2);
            var y = workArea.Y + Math.Max(0, (workArea.Height - height) / 2);
            AppWindow.MoveAndResize(new global::Windows.Graphics.RectInt32(x, y, width, height));
            AppWindow.Changed += AppWindow_Changed;
        }
        catch
        {
            // Window sizing/title bar integration is best effort.
        }
        LeaseTtlBox.Text = "900";
        ApplyTheme(_settings.ThemeMode);
        InitializeTray();
        ApplyPageVisibility();
        ApplySettingsPageVisibility();
        RefreshDynamicTexts();
        UpdateMemoryTimer();
        _countdownTimer.Start();
        _ = SafeAsync(ConnectDaemonAsync);
    }

    private void LocalizeText(TextBlock element, string key) => _localizers.Add(() => element.Text = Localization.Get(key));
    private void LocalizeButton(Button element, string key) => _localizers.Add(() => element.Content = Localization.Get(key));
    private void LocalizeTextBox(TextBox element, string key) => _localizers.Add(() => element.PlaceholderText = Localization.Get(key));
    private void LocalizeToggle(ToggleSwitch element, string headerKey, string onKey, string offKey)
    {
        _localizers.Add(() =>
        {
            element.Header = Localization.Get(headerKey);
            element.OnContent = Localization.Get(onKey);
            element.OffContent = Localization.Get(offKey);
        });
    }

    private void RegisterXamlLocalizers()
    {
        LocalizeText(BrandNameText, "BrandName.Text");
        LocalizeButton(NavWorkbenchButton, "NavWorkbenchButton.Content");
        LocalizeButton(NavApprovalsButton, "NavApprovalsButton.Content");
        LocalizeButton(NavWorktreesButton, "NavWorktreesButton.Content");
        LocalizeTextBox(ContextSearchBox, "ContextSearchBox.PlaceholderText");
        LocalizeButton(LocDismissButton, "DismissButton.Content");
        LocalizeText(SidebarProjectsText, "SidebarProjects.Text");
        LocalizeText(SidebarThreadsText, "SidebarThreads.Text");
        LocalizeText(SidebarApprovalInboxText, "SidebarApprovalInbox.Text");
        LocalizeText(ProjectsHeaderText, "ProjectsHeader.Text");
        LocalizeTextBox(WorkspacePathBox, "WorkspacePathBox.PlaceholderText");
        LocalizeButton(AddWorkspaceButton, "AddWorkspaceButton.Content");
        LocalizeText(NoWorkspacesText, "NoWorkspacesText.Text");
        LocalizeText(ParallelThreadsHeaderText, "ParallelThreadsHeader.Text");
        LocalizeText(NoThreadsText, "NoThreadsText.Text");
        LocalizeText(SidebarSettingsText, "SidebarSettings.Text");
        LocalizeText(EmptyStateTitleText, "EmptyStateTitle.Text");
        LocalizeText(EmptyStateHintText, "EmptyStateHint.Text");
        LocalizeButton(EmptyNewThreadButton, "EmptyNewThreadButton.Content");
        LocalizeTextBox(PromptBox, "ComposerInput.PlaceholderText");
        LocalizeText(ComposerHintText, "ComposerHint.Text");
        LocalizeText(QuotaBannerTitle, "QuotaBannerTitle.Text");
        LocalizeButton(SendButton, "SendButton.Content");
        LocalizeButton(StopButton, "StopButton.Content");
        LocalizeButton(DiffTabButton, "DiffTabButton.Content");
        LocalizeButton(SkillsTabButton, "SkillsTabButton.Content");
        LocalizeButton(DiagnosticsTabButton, "DiagnosticsTabButton.Content");
        LocalizeTextBox(DiffBox, "DiffBoxControl.PlaceholderText");
        LocalizeText(LocSkillPinningTitle, "SkillPinningTitle.Text");
        LocalizeButton(LockSkillsButton, "LockSkillsButton.Content");
        LocalizeButton(VerifySkillsButton, "VerifySkillsButton.Content");
        LocalizeButton(RefreshSkillsButton, "RefreshSkillsButton.Content");
        LocalizeText(LocDriftedFilesLabel, "DriftedFilesLabel.Text");
        LocalizeText(LocClientDiagnosticsTitle, "ClientDiagnosticsTitle.Text");
        LocalizeText(LocDiagnosticsHint, "DiagnosticsHint.Text");
        LocalizeText(LocApprovalInboxTitle, "ApprovalInboxTitle.Text");
        LocalizeText(LocFailClosedPolicyChip, "FailClosedPolicyChip.Text");
        LocalizeText(LocTraceOrchestrationTitle, "TraceOrchestrationTitle.Text");
        LocalizeText(LocW3cTraceChip, "W3cTraceChip.Text");
        LocalizeText(LocDagRootPromptLabel, "DagRootPromptLabel.Text");
        LocalizeText(LocDagRootPromptTitle, "DagRootPromptTitle.Text");
        LocalizeText(LocDagSandboxTitle, "DagSandboxTitle.Text");
        LocalizeText(LocDagSandboxGate, "DagSandboxGate.Text");
        LocalizeText(LocDagSandboxChip, "DagSandboxChip.Text");
        LocalizeText(LocWorktreesTitle, "WorktreesTitle.Text");
        LocalizeText(SettingsSidebarTitleText, "SettingsSidebarTitle.Text");
        LocalizeText(SettingsNavGeneralText, "SettingsNavGeneral.Text");
        LocalizeText(SettingsNavAppearanceText, "SettingsNavAppearance.Text");
        LocalizeText(SettingsNavDriversText, "SettingsNavDrivers.Text");
        LocalizeText(SettingsNavOutboundText, "SettingsNavOutbound.Text");
        LocalizeText(SettingsNavSshText, "SettingsNavSsh.Text");
        LocalizeText(SettingsNavDiagnosticsText, "SettingsNavDiagnostics.Text");
        LocalizeText(SettingsNoMatchText, "SettingsNoMatchText.Text");
        LocalizeText(SettingsGeneralTitle, "SettingsNavGeneral.Text");
        LocalizeText(LocGeneralSubtitle, "GeneralSubtitle.Text");
        LocalizeText(LocLanguageLabel, "LanguageLabel.Text");
        LocalizeText(LocLanguageHint, "LanguageHint.Text");
        LocalizeButton(SettingsEnglishButton, "SettingsEnglishButton.Content");
        LocalizeButton(SettingsChineseButton, "SettingsChineseButton.Content");
        LocalizeText(LocWorkspaceLabel, "WorkspaceLabel.Text");
        LocalizeTextBox(SettingsWorkspacePathBox, "WorkspacePathBox.PlaceholderText");
        LocalizeButton(SettingsAddWorkspaceButton, "AddWorkspaceButton.Content");
        LocalizeText(LocLocalDaemonLabel, "LocalDaemonLabel.Text");
        LocalizeText(LocSettingsDaemonZeroTcpNote, "SettingsDaemonZeroTcpNote.Text");
        LocalizeText(LocSettingsUpdateLabel, "SettingsUpdateLabel.Text");
        LocalizeButton(SettingsUpdateCheckButton, "SettingsUpdateCheckButton.Content");
        LocalizeButton(SettingsUpdateDownloadButton, "SettingsUpdateDownloadButton.Content");
        LocalizeButton(SettingsUpdateCancelButton, "SettingsUpdateCancelButton.Content");
        LocalizeButton(SettingsUpdateInstallButton, "SettingsUpdateInstallButton.Content");
        LocalizeText(LocSettingsUpdateHint, "SettingsUpdateHint.Text");
        LocalizeText(SettingsAppearanceTitle, "SettingsNavAppearance.Text");
        LocalizeText(LocAppearanceSubtitle, "AppearanceSubtitle.Text");
        LocalizeText(SettingsLightTitle, "SettingsLightTitle.Text");
        LocalizeText(LocSettingsLightSubtitle, "SettingsLightSubtitle.Text");
        LocalizeText(SettingsDarkTitle, "SettingsDarkTitle.Text");
        LocalizeText(LocSettingsDarkSubtitle, "SettingsDarkSubtitle.Text");
        LocalizeText(SettingsDriversTitle, "DriversTitle.Text");
        LocalizeText(LocDriversSubtitle, "DriversSubtitle.Text");
        LocalizeText(LocLocalFirstSandboxActive, "LocalFirstSandboxActive.Text");
        LocalizeButton(RunDoctorButton, "RunDoctorButton.Content");
        LocalizeText(LocDriversTableTitle, "DriversTableTitle.Text");
        LocalizeText(LocDriversTableSubtitle, "DriversTableSubtitle.Text");
        LocalizeText(LocDriverColumnHeader, "DriverColumnHeader.Text");
        LocalizeText(LocAdapterColumnHeader, "AdapterColumnHeader.Text");
        LocalizeText(LocStatusColumnHeader, "StatusColumnHeader.Text");
        LocalizeText(LocProtocolColumnHeader, "ProtocolColumnHeader.Text");
        LocalizeText(LocPolicyColumnHeader, "PolicyColumnHeader.Text");
        LocalizeText(LocDetailColumnHeader, "DetailColumnHeader.Text");
        LocalizeText(LocCustomAcpProfilesTitle, "CustomAcpProfilesTitle.Text");
        LocalizeText(LocCustomAcpProfilesHint, "CustomAcpProfilesHint.Text");
        LocalizeText(SettingsOutboundTitle, "OutboundTitle.Text");
        LocalizeText(LocOutboundSubtitle, "OutboundSubtitle.Text");
        LocalizeText(LocOutboundCapabilitiesTitle, "OutboundCapabilitiesTitle.Text");
        LocalizeText(LocLocalStdioBridgeTitle, "LocalStdioBridgeTitle.Text");
        LocalizeText(LocLocalStdioBridgeHint, "LocalStdioBridgeHint.Text");
        LocalizeText(SettingsSshTitle, "SshTitle.Text");
        LocalizeText(LocSshSubtitle, "SshSubtitle.Text");
        LocalizeText(LocLeaseIssueTitle, "LeaseIssueTitle.Text");
        LocalizeText(LocLeaseRawTokenHint, "LeaseRawTokenHint.Text");
        LocalizeText(LocLeaseThreadIdLabel, "LeaseThreadIdLabel.Text");
        LocalizeTextBox(LeaseThreadIdBox, "LeaseThreadIdBox.PlaceholderText");
        LocalizeText(LocLeaseScopeLabel, "LeaseScopeLabel.Text");
        LocalizeButton(LeaseScopeReadButton, "LeaseScopeReadButton.Content");
        LocalizeButton(LeaseScopeWriteButton, "LeaseScopeWriteButton.Content");
        LocalizeText(LocLeaseTtlLabel, "LeaseTtlLabel.Text");
        LocalizeTextBox(LeaseTtlBox, "LeaseTtlBox.PlaceholderText");
        LocalizeButton(IssueLeaseButton, "IssueLeaseButton.Content");
        LocalizeText(LocActiveLeasesTitle, "ActiveLeasesTitle.Text");
        LocalizeText(SettingsDiagnosticsTitle, "SettingsNavDiagnostics.Text");
        LocalizeText(LocDiagnosticsSubtitle, "DiagnosticsSubtitle.Text");
        LocalizeToggle(DebugToggle, "SettingsDebugToggle.Header", "SettingsDebugToggle.OnContent", "SettingsDebugToggle.OffContent");
        LocalizeText(LocSettingsDebugHint, "SettingsDebugHint.Text");
        LocalizeText(DebugEnvHint, "SettingsDebugEnvHint.Text");
        LocalizeText(LocDaemonStatusJsonTitle, "DaemonStatusJsonTitle.Text");
        LocalizeText(LocNewThreadDialogTitle, "NewThreadDialogTitle.Text");
        LocalizeText(LocNewThreadTitleLabel, "NewThreadTitleLabel.Text");
        LocalizeTextBox(NewThreadTitleBox, "NewThreadTitleBox.PlaceholderText");
        LocalizeText(LocNewThreadDriverLabel, "NewThreadDriverLabel.Text");
        LocalizeButton(DriverClaudeButton, "DriverClaudeButton.Content");
        LocalizeButton(DriverCodexButton, "DriverCodexButton.Content");
        LocalizeButton(DriverKimiButton, "DriverKimiButton.Content");
        LocalizeText(LocNewThreadWorktreeLabel, "NewThreadWorktreeLabel.Text");
        LocalizeText(LocNewThreadWorktreeHint, "NewThreadWorktreeHint.Text");
        LocalizeTextBox(NewThreadBranchBox, "NewThreadBranchBox.PlaceholderText");
        LocalizeButton(NewThreadCancelButton, "NewThreadCancelButton.Content");
        LocalizeButton(NewThreadCreateButton, "NewThreadCreateButton.Content");
        LocalizeText(LocRemoveWorktreeTitle, "RemoveWorktreeTitle.Text");
        LocalizeText(LocForceRemoveLabel, "ForceRemoveLabel.Text");
        LocalizeText(LocRemoveWorktreeHint, "RemoveWorktreeHint.Text");
        LocalizeButton(RemoveWorktreeCancelButton, "RemoveWorktreeCancelButton.Content");
        LocalizeButton(RemoveWorktreeConfirmButton, "RemoveWorktreeConfirmButton.Content");
    }

    private void ApplyLocalizers()
    {
        foreach (var apply in _localizers)
        {
            apply();
        }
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
        UiTheme.Dark = dark;
        RootGrid.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
        MicaHelper.Apply(this, dark);
        UpdateThemeStyles();
    }

    private void UpdateThemeStyles()
    {
        var lightSelected = string.Equals(_settings.ThemeMode, "light", StringComparison.OrdinalIgnoreCase);
        SettingsLightCard.BorderBrush = lightSelected ? UiTheme.Accent : UiTheme.HairlineStrong;
        SettingsLightCard.BorderThickness = new Thickness(lightSelected ? 2 : 1);
        SettingsDarkCard.BorderBrush = !lightSelected ? UiTheme.Accent : UiTheme.HairlineStrong;
        SettingsDarkCard.BorderThickness = new Thickness(!lightSelected ? 2 : 1);
        SettingsLightCheck.Visibility = lightSelected ? Visibility.Visible : Visibility.Collapsed;
        SettingsDarkCheck.Visibility = !lightSelected ? Visibility.Visible : Visibility.Collapsed;
        UpdateSegmentStyles();
        UpdatePageChrome();
        UpdateStatusTexts();
        UpdateInspectorTabStyles();
        UpdateApprovalFilterButtons();
        UpdateNewThreadDriverButtons();
        UpdateLeaseScopeButtons();
    }

    private void RefreshCollectionBindings()
    {
        foreach (var workspace in _workspaces)
        {
            workspace.RefreshLocalization();
        }
        foreach (var thread in _threads)
        {
            thread.RefreshLocalization();
        }
        foreach (var approval in _approvals)
        {
            approval.RefreshLocalization();
        }
        foreach (var worktree in _worktrees)
        {
            worktree.RefreshLocalization();
        }
        foreach (var driver in _drivers)
        {
            driver.RefreshLocalization();
        }
        foreach (var lease in _leases)
        {
            lease.RefreshLocalization();
        }
        RebuildVisibleWorkspaces();
        RebuildVisibleThreads();
        RefreshApprovalViews();
        RebuildVisibleWorktrees();
        UpdateWorktreeEmptyState();
        UpdateDriversView();
        UpdateLeasesView();
        UpdateCapabilitiesView();
    }

    private void RefreshDynamicTexts()
    {
        ApplyLocalizers();
        TerminalDrawer.ApplyLocalization();
        AutomationProperties.SetName(TerminalButton, Localization.Get("TopTerminalButton.Content"));
        AutomationProperties.SetName(RefreshButton, Localization.Get("TopRefreshButton.Content"));
        AutomationProperties.SetName(SettingsButton, Localization.Get("TopSettingsButton.Content"));
        UpdateCaptionButtons();
        AutomationProperties.SetName(RefreshInspectorButton, Localization.Get("TopRefreshButton.Content"));
        AutomationProperties.SetName(RefreshApprovalsButton, Localization.Get("TopRefreshButton.Content"));
        AutomationProperties.SetName(RefreshWorktreesButton, Localization.Get("TopRefreshButton.Content"));
        AutomationProperties.SetName(NewThreadButton, Localization.Get("NewThreadDialogTitle.Text"));
        UpdateStatusTexts();
        UpdatePageChrome();
        UpdateTerminalButtonState();
        UpdateSearchPlaceholder();
        UpdateWorkspaceSectionTexts();
        UpdateThreadChips();
        UpdatePendingUi();
        UpdateApprovalFilterButtons();
        UpdateApprovalsEmptyState();
        UpdateWorktreeTexts();
        UpdateWorktreeEmptyState();
        UpdateDriversView();
        UpdateLeasesView();
        UpdateCapabilitiesView();
        UpdateDebugToggleState();
        UpdateSettingsChrome();
        UpdateComposerControls();
        UpdateSlashPopup();
        foreach (var sub in _subagents)
        {
            sub.RefreshLocalization();
        }
        UpdateWave3Banners();
        UpdateSettingsSelection();
        UpdateInspectorTabStyles();
        EmptyVisibleStateCheck();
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
        SettingsDiagLogPathText.Text = DiagLogPathText.Text;
        SettingsDiagDataDirText.Text = DiagDataDirText.Text;
        SettingsDiagPipeText.Text = DiagPipeText.Text;
        DaemonInfoBox.Text = _daemonStatusJson;
        SettingsDaemonInfoBox.Text = _daemonStatusJson;
        UpdateUpdateCard();
    }

    private void EmptyVisibleStateCheck()
    {
        WorkbenchEmptyState.Visibility = string.IsNullOrEmpty(_activeThreadId) ? Visibility.Visible : Visibility.Collapsed;
        TimelineList.Visibility = string.IsNullOrEmpty(_activeThreadId) ? Visibility.Collapsed : Visibility.Visible;
    }

    private void UpdateStatusTexts()
    {
        var statusText = _connected
            ? (_daemonPid > 0 ? Localization.Format("DaemonOnlinePidFormat", _daemonPid) : Localization.Get("DaemonOnline"))
            : Localization.Get(_statusKey);
        SidebarStatusText.Text = statusText;
        SettingsStatusText.Text = statusText;
        var dotBrush = _connected ? UiTheme.Success : (_statusKey == "StatusConnecting" ? UiTheme.Warning : UiTheme.Danger);
        SidebarStatusDot.Fill = dotBrush;
        SettingsStatusDot.Fill = dotBrush;
        SidebarStatusText.Foreground = _connected ? UiTheme.TextSecondary : UiTheme.TextMuted;
        SettingsStatusText.Foreground = _connected ? UiTheme.TextSecondary : UiTheme.TextMuted;
        SettingsDaemonStatusChip.Background = _connected ? UiTheme.SuccessSoft : UiTheme.DangerSoft;
        SettingsDaemonStatusChipText.Foreground = _connected ? UiTheme.Success : UiTheme.Danger;
        SettingsDaemonStatusChipText.Text = Localization.Get(_connected ? "SettingsDaemonOnline" : "SettingsDaemonOffline");
        SettingsDaemonVersionText.Text = Localization.Format(
            "SettingsDaemonVersionFormat",
            string.IsNullOrEmpty(_daemonVersion) ? "—" : _daemonVersion,
            _daemonPid > 0 ? _daemonPid.ToString() : "—");
        SettingsDaemonPipeText.Text = Localization.Format("SettingsDaemonPipeFormat", _launcher.Paths.PipePath);
        SettingsSidebarVersionText.Text = Localization.Format(
            "SettingsSidebarVersionFormat",
            string.IsNullOrEmpty(_daemonVersion) ? "—" : _daemonVersion);
        SettingsActiveWorkspaceText.Text = string.IsNullOrEmpty(_activeWorkspacePath)
            ? Localization.Get("SettingsNoWorkspaceSelected")
            : _activeWorkspacePath;
    }

    private void UpdatePageChrome()
    {
        ApplyNavButton(NavWorkbenchButton, _page == "workbench");
        ApplyNavButton(NavApprovalsButton, _page == "approvals");
        ApplyNavButton(NavWorktreesButton, _page == "worktrees");
        SettingsButton.Foreground = _page == "settings" ? UiTheme.Accent : UiTheme.TextSecondary;
        SettingsButton.Background = _page == "settings" ? UiTheme.AccentSoft : UiTheme.Transparent;
        ApplyNavButton(SidebarProjectsButton, _page == "workbench");
        ApplyNavButton(SidebarThreadsButton, _page == "workbench" && !string.IsNullOrEmpty(_activeThreadId));
        ApplyNavButton(SidebarApprovalInboxButton, _page == "approvals");
        ApplyNavButton(SidebarSettingsButton, _page == "settings");
    }

    private static void ApplyNavButton(Button button, bool active)
    {
        button.Background = active ? UiTheme.AccentSoft : UiTheme.Transparent;
        button.Foreground = active ? UiTheme.Accent : UiTheme.TextSecondary;
    }

    private void UpdateSearchPlaceholder()
    {
        var key = _page switch
        {
            "approvals" => "SearchApprovalsPlaceholder",
            "worktrees" => "SearchWorktreesPlaceholder",
            "settings" => "SearchSettingsPlaceholder",
            _ => "SearchWorkbenchPlaceholder",
        };
        ContextSearchBox.PlaceholderText = Localization.Get(key);
    }

    private void UpdateWorkspaceSectionTexts()
    {
        NoWorkspacesText.Text = _workspaces.Count == 0
            ? Localization.Get("NoWorkspacesText.Text")
            : Localization.Get("NoMatchingWorkspaces");
        NoWorkspacesText.Visibility = _visibleWorkspaces.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        NoThreadsText.Text = _threads.Count == 0
            ? Localization.Get("NoThreadsText.Text")
            : Localization.Get("NoMatchingThreads");
        NoThreadsText.Visibility = _visibleThreads.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateThreadChips()
    {
        var thread = string.IsNullOrEmpty(_activeThreadId) ? null : _threads.FirstOrDefault(t => t.Id == _activeThreadId);
        if (thread == null)
        {
            ConversationHeaderText.Text = Localization.Get("ConversationHeaderDefault");
            ThreadDriverChip.Visibility = Visibility.Collapsed;
            ThreadBranchChip.Visibility = Visibility.Collapsed;
            ThreadPendingChip.Visibility = Visibility.Collapsed;
            ComposerDriverChipText.Text = DriverLabels.LabelFor("claude");
            ComposerBranchChipText.Text = Localization.Get("BranchNone");
            ComposerBranchChipText.Foreground = UiTheme.TextMuted;
            UpdateComposerState();
            return;
        }
        ConversationHeaderText.Text = thread.DisplayTitle;
        ThreadDriverChip.Visibility = Visibility.Visible;
        ThreadDriverChipText.Text = thread.DriverLabel;
        ThreadBranchChip.Visibility = Visibility.Visible;
        var hasBranch = !string.IsNullOrWhiteSpace(thread.WorktreeBranch);
        ThreadBranchChipText.Text = hasBranch ? thread.WorktreeBranch : Localization.Get("BranchNone");
        ThreadBranchChip.Background = hasBranch ? UiTheme.AccentSoft : UiTheme.WellBg;
        ThreadBranchChipText.Foreground = hasBranch ? UiTheme.Accent : UiTheme.TextMuted;
        var pendingCount = _approvals.Count(a => string.IsNullOrEmpty(a.ThreadId) || a.ThreadId == thread.Id);
        ThreadPendingChip.Visibility = pendingCount > 0 ? Visibility.Visible : Visibility.Collapsed;
        ThreadPendingChipText.Text = Localization.Format("PendingApprovalBadgeFormat", pendingCount);
        ComposerDriverChipText.Text = thread.DriverLabel;
        ComposerBranchChipText.Text = hasBranch ? thread.WorktreeBranch : Localization.Get("BranchNone");
        ComposerBranchChipText.Foreground = hasBranch ? UiTheme.Accent : UiTheme.TextMuted;
        UpdateComposerState();
    }

    private void UpdatePendingUi()
    {
        var count = _approvals.Count;
        var visible = count > 0 ? Visibility.Visible : Visibility.Collapsed;
        NavApprovalsBadge.Visibility = visible;
        SidebarApprovalBadge.Visibility = visible;
        NavApprovalsBadgeText.Text = count.ToString();
        SidebarApprovalBadgeText.Text = count.ToString();
        UpdateThreadChips();
    }

    private void UpdateApprovalFilterButtons()
    {
        var total = _approvals.Count;
        var remote = _approvals.Count(a => a.IsRemote);
        var local = total - remote;
        ApprovalFilterAllButton.Content = Localization.Format("ApprovalFilterAllFormat", total);
        ApprovalFilterLocalButton.Content = Localization.Format("ApprovalFilterLocalFormat", local);
        ApprovalFilterRemoteButton.Content = Localization.Format("ApprovalFilterRemoteFormat", remote);
        ApplyPillButton(ApprovalFilterAllButton, _approvalFilter == "all");
        ApplyPillButton(ApprovalFilterLocalButton, _approvalFilter == "local");
        ApplyPillButton(ApprovalFilterRemoteButton, _approvalFilter == "remote");
    }

    private static void ApplyPillButton(Button button, bool active)
    {
        button.Background = active ? UiTheme.AccentSoft : UiTheme.WellBg;
        button.Foreground = active ? UiTheme.Accent : UiTheme.TextSecondary;
        button.BorderBrush = active ? UiTheme.Accent : UiTheme.HairlineStrong;
    }

    private void UpdateSegmentStyles()
    {
        var english = Localization.Language == "en-US";
        ApplyPillButton(SettingsEnglishButton, english);
        ApplyPillButton(SettingsChineseButton, !english);
    }

    private void UpdateSettingsSelection()
    {
        UpdateSegmentStyles();
        ApplyNavButton(SettingsNavGeneralButton, _settingsPage == "general");
        ApplyNavButton(SettingsNavAppearanceButton, _settingsPage == "appearance");
        ApplyNavButton(SettingsNavDriversButton, _settingsPage == "drivers");
        ApplyNavButton(SettingsNavOutboundButton, _settingsPage == "outbound");
        ApplyNavButton(SettingsNavSshButton, _settingsPage == "ssh");
        ApplyNavButton(SettingsNavDiagnosticsButton, _settingsPage == "diagnostics");
    }

    private void UpdateSettingsChrome()
    {
        UpdateSettingsSelection();
        UpdateSettingsNavFilter();
    }

    private void UpdateInspectorTabStyles()
    {
        ApplyInspectorTab(DiffTabButton, _inspectorPanel == "diff");
        ApplyInspectorTab(SkillsTabButton, _inspectorPanel == "skills");
        ApplyInspectorTab(DiagnosticsTabButton, _inspectorPanel == "diagnostics");
    }

    private static void ApplyInspectorTab(Button button, bool active)
    {
        button.Background = active ? UiTheme.AccentSoft : UiTheme.Transparent;
        button.Foreground = active ? UiTheme.Accent : UiTheme.TextSecondary;
    }

    private void UpdateDebugToggleState()
    {
        var envOverride = string.Equals(Environment.GetEnvironmentVariable("ONEAGENT_DEBUG"), "1", StringComparison.Ordinal);
        _initializingDebugToggle = true;
        DebugToggle.IsOn = Diagnostics.Instance.Enabled;
        DebugToggle.IsEnabled = !envOverride;
        DebugEnvHint.Visibility = envOverride ? Visibility.Visible : Visibility.Collapsed;
        _initializingDebugToggle = false;
        DebugToggleButton.Content = Localization.Get(Diagnostics.Instance.Enabled ? "DiagnosticsDebugDisable" : "DiagnosticsDebugEnable");
    }

    private void SetStatusKey(string key)
    {
        _statusKey = key;
        UpdateStatusTexts();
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

    private void UpdateCaptionButtons()
    {
        var maximized = false;
        try
        {
            maximized = AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter presenter
                && presenter.State == Microsoft.UI.Windowing.OverlappedPresenterState.Maximized;
        }
        catch
        {
            // Presenter state is best effort.
        }
        CaptionMaximizeIcon.Glyph = maximized ? "\uE923" : "\uE922";
        var minimizeText = Localization.Get("WindowMinimize");
        var maximizeText = Localization.Get(maximized ? "WindowRestore" : "WindowMaximize");
        var closeText = Localization.Get("WindowClose");
        AutomationProperties.SetName(CaptionMinimizeButton, minimizeText);
        ToolTipService.SetToolTip(CaptionMinimizeButton, minimizeText);
        AutomationProperties.SetName(CaptionMaximizeButton, maximizeText);
        ToolTipService.SetToolTip(CaptionMaximizeButton, maximizeText);
        AutomationProperties.SetName(CaptionCloseButton, closeText);
        ToolTipService.SetToolTip(CaptionCloseButton, closeText);
    }

    private void CaptionMinimizeButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            if (AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter presenter)
            {
                presenter.Minimize();
            }
        }
        catch
        {
            // Minimize is best effort.
        }
    }

    private void CaptionMaximizeButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            if (AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter presenter)
            {
                if (presenter.State == Microsoft.UI.Windowing.OverlappedPresenterState.Maximized)
                {
                    presenter.Restore();
                }
                else
                {
                    presenter.Maximize();
                }
            }
        }
        catch
        {
            // Maximize/restore is best effort.
        }
        UpdateCaptionButtons();
    }

    private void CaptionCloseButton_Click(object sender, RoutedEventArgs e) => Close();

    private void AppWindow_Changed(Microsoft.UI.Windowing.AppWindow sender, Microsoft.UI.Windowing.AppWindowChangedEventArgs args)
    {
        UpdateCaptionButtons();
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
                _approvalPollTimer?.Start();
                UpdateUpdateCard();
                _ = SafeAsync(RefreshAllAsync);
            }
            else
            {
                SetStatusKey("StatusOffline");
                _approvalPollTimer?.Stop();
                _updatePollTimer?.Stop();
                _updateActionErrorCode = "";
                _updateActionErrorMessage = "";
                _leases.Clear();
                _visibleLeases.Clear();
                _leaseTokens.Clear();
                UpdateLeasesView();
                UpdateWorktreeEmptyState();
                UpdateUpdateCard();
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
        await TryRefreshStepAsync(RefreshCapabilitiesForActiveWorkspaceAsync);
        await RefreshApprovalsAsync();
        await _ipc.CallAsync("events.subscribe", new JsonObject());
        await TryRefreshStepAsync(RefreshSkillStatusAsync);
        if (!string.IsNullOrEmpty(_activeThreadId))
        {
            await TryRefreshStepAsync(RefreshDiffAsync);
        }
        await TryRefreshStepAsync(RefreshDriversAsync);
        await TryRefreshStepAsync(() => RefreshWorktreesAsync());
        await TryRefreshStepAsync(() => RefreshUpdateStatusAsync(recordError: false));
    }

    private async Task TryRefreshStepAsync(Func<Task> step)
    {
        try
        {
            await step();
        }
        catch (Exception ex)
        {
            SetError(DescribeError(ex));
        }
    }

    private async Task RefreshDaemonStatusAsync()
    {
        var result = await _ipc.CallAsync("daemon.status", new JsonObject());
        var obj = result as JsonObject;
        _daemonStatusJson = result?.ToJsonString(IndentedJson) ?? "{}";
        _daemonPid = (int)GetLong(obj, "pid");
        _daemonVersion = GetString(obj, "version");
        _daemonSocketPath = GetString(obj, "socket_path");
        _capabilities.Clear();
        if (obj?["capabilities"] is JsonArray caps)
        {
            foreach (var node in caps)
            {
                if (node is JsonValue value && value.TryGetValue<string>(out var cap) && !string.IsNullOrEmpty(cap))
                {
                    _capabilities.Add(cap);
                }
            }
        }
        UpdateCapabilitiesView();
        UpdateStatusTexts();
        DaemonInfoBox.Text = _daemonStatusJson;
        SettingsDaemonInfoBox.Text = _daemonStatusJson;
        if (Diagnostics.Instance.Enabled)
        {
            Diagnostics.Instance.RecordMemorySample(_daemonPid > 0 ? _daemonPid : _launcher.DaemonPid, Diagnostics.Instance.NewTraceId());
        }
    }

    private void UpdateCapabilitiesView()
    {
        CapabilitiesItems.Visibility = _capabilities.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        CapabilitiesEmptyText.Visibility = _capabilities.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        CapabilitiesEmptyText.Text = Localization.Get("OutboundCapabilitiesEmpty");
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
        }
        else
        {
            _activeWorkspaceId = "";
            _activeWorkspacePath = "";
        }
        foreach (var workspace in _workspaces)
        {
            workspace.IsActive = workspace.Id == _activeWorkspaceId;
        }
        RebuildVisibleWorkspaces();
        RefreshDynamicTexts();
    }

    private void RebuildVisibleWorkspaces()
    {
        var query = _searchQuery.Trim().ToLowerInvariant();
        _suppressSelectionEvents = true;
        _visibleWorkspaces.Clear();
        foreach (var workspace in _workspaces)
        {
            var haystack = (workspace.DisplayName + " " + workspace.RootPath).ToLowerInvariant();
            if (query.Length == 0 || haystack.Contains(query))
            {
                _visibleWorkspaces.Add(workspace);
            }
        }
        WorkspacesList.SelectedItem = _visibleWorkspaces.FirstOrDefault(w => w.Id == _activeWorkspaceId);
        _suppressSelectionEvents = false;
        UpdateWorkspaceSectionTexts();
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
                if (string.IsNullOrEmpty(id) || GetBool(obj, "is_archived"))
                {
                    continue;
                }
                var parentId = GetString(obj, "parent_thread_id");
                var role = GetString(obj, "role");
                if (string.IsNullOrEmpty(role))
                {
                    role = "primary";
                }
                items.Add(new ThreadItem
                {
                    Id = id,
                    ProjectId = GetString(obj, "project_id"),
                    Title = GetString(obj, "title"),
                    Status = GetString(obj, "status"),
                    WorkspacePath = GetString(obj, "workspace_path"),
                    DriverId = DefaultDriver(GetString(obj, "driver_id")),
                    WorktreeBranch = GetString(obj, "worktree_branch"),
                    WorktreePath = GetString(obj, "worktree_path"),
                    Model = GetString(obj, "model"),
                    ReasoningEffort = GetString(obj, "reasoning_effort"),
                    PermissionMode = GetString(obj, "permission_mode"),
                    ParentThreadId = parentId,
                    Role = role,
                    IsolationMode = GetString(obj, "isolation_mode"),
                    IsSubagent = string.Equals(role, "subagent", StringComparison.OrdinalIgnoreCase) || !string.IsNullOrEmpty(parentId),
                });
            }
        }
        var childCounts = items.Where(t => !string.IsNullOrEmpty(t.ParentThreadId))
            .GroupBy(t => t.ParentThreadId)
            .ToDictionary(g => g.Key, g => g.Count());
        _threads.Clear();
        foreach (var item in items)
        {
            var count = childCounts.TryGetValue(item.Id, out var c) ? c : 0;
            _threads.Add(new ThreadItem
            {
                Id = item.Id,
                ProjectId = item.ProjectId,
                Title = item.Title,
                Status = item.Status,
                WorkspacePath = item.WorkspacePath,
                DriverId = item.DriverId,
                WorktreeBranch = item.WorktreeBranch,
                WorktreePath = item.WorktreePath,
                Model = item.Model,
                ReasoningEffort = item.ReasoningEffort,
                PermissionMode = item.PermissionMode,
                ParentThreadId = item.ParentThreadId,
                Role = item.Role,
                IsolationMode = item.IsolationMode,
                IsSubagent = item.IsSubagent,
                HasSubagents = count > 0,
                SubagentCount = count,
                SubagentsExpanded = !_collapsedSubagentParents.Contains(item.Id),
            });
        }
        var selected = _threads.FirstOrDefault(t => t.Id == _activeThreadId);
        var activeMissing = selected == null;
        if (selected == null && _threads.Count > 0)
        {
            selected = _threads.FirstOrDefault(t => !t.IsSubagent) ?? _threads[0];
        }
        RebuildVisibleThreads(selected?.Id ?? "");
        if (selected != null && (activeMissing || string.IsNullOrEmpty(_activeThreadId)))
        {
            await SelectThreadInternalAsync(selected.Id);
        }
        else if (selected == null)
        {
            _activeThreadId = "";
            _timeline.Clear();
            UpdateThreadChips();
            EmptyVisibleStateCheck();
        }
        else
        {
            UpdateThreadChips();
            UpdatePendingUi();
        }
    }

    private static string DefaultDriver(string driverId)
    {
        return string.IsNullOrWhiteSpace(driverId) ? "claude" : driverId;
    }

    private void RebuildVisibleThreads(string? selectedId = null)
    {
        var query = _searchQuery.Trim().ToLowerInvariant();
        _suppressSelectionEvents = true;
        _visibleThreads.Clear();
        var primaries = _threads.Where(t => !t.IsSubagent).ToList();
        var added = new HashSet<string>();
        foreach (var primary in primaries)
        {
            var parentHaystack = (primary.DisplayTitle + " " + primary.DriverLabel + " " + primary.StatusLabel).ToLowerInvariant();
            var parentMatches = query.Length == 0 || parentHaystack.Contains(query);
            var children = _threads.Where(t => t.ParentThreadId == primary.Id).ToList();
            primary.SubagentsExpanded = !_collapsedSubagentParents.Contains(primary.Id);
            if (parentMatches)
            {
                _visibleThreads.Add(primary);
                added.Add(primary.Id);
            }
            if (!primary.SubagentsExpanded)
            {
                continue;
            }
            foreach (var child in children)
            {
                var childHaystack = (child.DisplayTitle + " " + child.DriverLabel + " " + child.StatusLabel).ToLowerInvariant();
                if (parentMatches || childHaystack.Contains(query))
                {
                    _visibleThreads.Add(child);
                    added.Add(child.Id);
                }
            }
        }
        foreach (var orphan in _threads.Where(t => !added.Contains(t.Id)))
        {
            var haystack = (orphan.DisplayTitle + " " + orphan.DriverLabel + " " + orphan.StatusLabel).ToLowerInvariant();
            if (query.Length == 0 || haystack.Contains(query))
            {
                _visibleThreads.Add(orphan);
            }
        }
        var targetId = selectedId ?? _activeThreadId;
        ThreadsList.SelectedItem = _visibleThreads.FirstOrDefault(t => t.Id == targetId);
        _suppressSelectionEvents = false;
        UpdateWorkspaceSectionTexts();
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
        RefreshApprovalViews();
        UpdatePendingUi();
    }

    private void RefreshApprovalViews()
    {
        var query = _searchQuery.Trim().ToLowerInvariant();
        var visible = new List<ApprovalItem>();
        foreach (var approval in _approvals)
        {
            if (_approvalFilter == "local" && approval.IsRemote)
            {
                continue;
            }
            if (_approvalFilter == "remote" && !approval.IsRemote)
            {
                continue;
            }
            var haystack = string.Join(" ", approval.Command, approval.ToolName, approval.TargetPath, approval.Id, approval.TraceId, approval.ThreadId).ToLowerInvariant();
            if (query.Length == 0 || haystack.Contains(query))
            {
                visible.Add(approval);
            }
        }
        _approvalHigh.Clear();
        _approvalLeft.Clear();
        _approvalRight.Clear();
        var normalIndex = 0;
        foreach (var approval in visible)
        {
            if (approval.IsHighRisk)
            {
                _approvalHigh.Add(approval);
            }
            else if (_approvalTwoColumns && normalIndex % 2 == 1)
            {
                _approvalRight.Add(approval);
                normalIndex++;
            }
            else
            {
                _approvalLeft.Add(approval);
                normalIndex++;
            }
        }
        ApprovalHighItems.Visibility = _approvalHigh.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        ApprovalColumnsGrid.Visibility = _approvalLeft.Count + _approvalRight.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        ApprovalColumnsGrid.ColumnDefinitions[1].Width = _approvalTwoColumns ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        UpdateDag(visible);
        UpdateApprovalsEmptyState(visible.Count);
        UpdateApprovalFilterButtons();
        UpdateThreadChips();
    }

    private void ApprovalsContentPanel_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        var wide = ApprovalsContentPanel.ActualWidth >= 760;
        if (wide == _approvalTwoColumns)
        {
            return;
        }
        _approvalTwoColumns = wide;
        RefreshApprovalViews();
    }

    private void UpdateApprovalsEmptyState(int? visibleCount = null)
    {
        var visible = visibleCount ?? (_approvalHigh.Count + _approvalLeft.Count + _approvalRight.Count);
        if (visible > 0)
        {
            ApprovalsEmptyState.Visibility = Visibility.Collapsed;
            ApprovalsContentPanel.Visibility = Visibility.Visible;
            return;
        }
        ApprovalsEmptyState.Visibility = Visibility.Visible;
        ApprovalsContentPanel.Visibility = Visibility.Collapsed;
        ApprovalsEmptyTitleText.Text = Localization.Get(_approvals.Count == 0 ? "ApprovalsEmptyTitle" : "ApprovalsNoMatchTitle");
        ApprovalsEmptyHintText.Text = Localization.Get(_approvals.Count == 0 ? "ApprovalsEmptyHint" : "ApprovalsNoMatchHint");
    }

    private void UpdateDag(List<ApprovalItem> visible)
    {
        _dagNodes.Clear();
        for (var i = 0; i < visible.Count && i < 3; i++)
        {
            var approval = visible[i];
            _dagNodes.Add(new DagNodeItem
            {
                ToolName = approval.ToolDisplay,
                ThreadId = approval.ThreadId,
                IsHighRisk = approval.IsHighRisk,
            });
        }
        if (visible.Count > 3)
        {
            _dagNodes.Add(new DagNodeItem { IsMore = true, MoreCount = visible.Count - 3 });
        }
        DagMoreText.Visibility = _dagNodes.Count == 0 ? Visibility.Collapsed : Visibility.Collapsed;
        DagTraceIdText.Text = "";
        if (visible.Count > 0)
        {
            var first = visible[0];
            DagTraceIdText.Text = !string.IsNullOrEmpty(first.TraceId)
                ? "trace_id=" + first.TraceId
                : ("approval=" + first.Id);
        }
        var workspace = _workspaces.FirstOrDefault(w => w.Id == _activeWorkspaceId);
        DagWorkspaceText.Text = workspace != null && !string.IsNullOrWhiteSpace(workspace.DisplayName)
            ? workspace.DisplayName
            : Localization.Get("DagWorkspaceFallback");
    }

    private void UpdateCountdowns()
    {
        var now = DateTimeOffset.UtcNow;
        foreach (var approval in _approvals)
        {
            approval.UpdateCountdown(now);
        }
        var revokedExpired = false;
        foreach (var lease in _leases)
        {
            lease.UpdateCountdown(now);
            if (lease.Expired && _leaseTokens.Remove(lease.Id))
            {
                revokedExpired = true;
            }
        }
        if (revokedExpired)
        {
            UpdateLeasesView();
        }
    }

    private void ApplyCurrentFilter()
    {
        switch (_page)
        {
            case "approvals":
                RefreshApprovalViews();
                break;
            case "worktrees":
                RebuildVisibleWorktrees();
                UpdateWorktreeEmptyState();
                break;
            case "settings":
                UpdateSettingsNavFilter();
                UpdateDriversView();
                UpdateLeasesView();
                break;
            default:
                RebuildVisibleWorkspaces();
                RebuildVisibleThreads();
                break;
        }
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
            if (!string.IsNullOrEmpty(thread.WorkspacePath) && thread.WorkspacePath != _activeWorkspacePath)
            {
                _activeWorkspacePath = thread.WorkspacePath;
                var workspace = _workspaces.FirstOrDefault(w => w.Id == thread.ProjectId || w.RootPath == thread.WorkspacePath);
                if (workspace != null)
                {
                    _activeWorkspaceId = workspace.Id;
                    _activeWorkspacePath = workspace.RootPath;
                    foreach (var item in _workspaces)
                    {
                        item.IsActive = item.Id == _activeWorkspaceId;
                    }
                    RebuildVisibleWorkspaces();
                }
            }
            _suppressSelectionEvents = true;
            ThreadsList.SelectedItem = _visibleThreads.FirstOrDefault(t => t.Id == threadId);
            _suppressSelectionEvents = false;
        }
        if (!_timelineByThread.ContainsKey(threadId))
        {
            _timelineByThread[threadId] = new List<TimelineItem>();
        }
        await LoadThreadHistoryAsync(threadId);
        SyncActiveTimelineFromStore(threadId);
        RefreshDynamicTexts();
        EmptyVisibleStateCheck();
        await RefreshSkillStatusAsync();
        await RefreshDiffAsync();
        await TryRefreshStepAsync(RefreshCapabilitiesForActiveWorkspaceAsync);
        await TryRefreshStepAsync(() => RefreshSubagentsAsync(threadId));
        UpdateComposerControls();
        UpdateSlashPopup();
        UpdateComposerState();
        if (_page == "ssh" && string.IsNullOrWhiteSpace(LeaseThreadIdBox.Text))
        {
            LeaseThreadIdBox.Text = threadId;
        }
        else if (_settingsPage == "ssh" && string.IsNullOrWhiteSpace(LeaseThreadIdBox.Text))
        {
            LeaseThreadIdBox.Text = threadId;
        }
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
                    MetricsSummary = existing?.MetricsSummary ?? "",
                    MetricsDetail = existing?.MetricsDetail ?? "",
                };
                UpsertInList(list, newItem);
                break;
            }
            case "context.usage":
            {
                var approximate = GetBool(data, "approx");
                var turnId = GetString(data, "turn_id");
                if (!string.IsNullOrEmpty(turnId))
                {
                    var existing = list.FirstOrDefault(x => x.Id == "stream_" + turnId);
                    if (existing != null || !approximate)
                    {
                        var updated = BuildMetricsTimelineItem(existing, turnId, data, approximate, existing?.Streaming ?? false);
                        if (updated != null)
                        {
                            UpsertInList(list, updated);
                        }
                    }
                }
                ApplyContextUsageState(threadId, data);
                break;
            }
            case "context.compacted":
            {
                var compactedItem = BuildCompactionItem(threadId, data);
                if (compactedItem != null)
                {
                    UpsertInList(list, compactedItem);
                }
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
            case "turn.failed":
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
                        var metricsItem = HasMetricsData(data)
                            ? BuildMetricsTimelineItem(existing, turnId, data, false, false)
                            : null;
                        UpsertInList(list, new TimelineItem
                        {
                            Id = existing.Id,
                            Kind = "assistant",
                            Text = existing.Text,
                            Thought = existing.Thought,
                            Streaming = false,
                            MetricsSummary = metricsItem?.MetricsSummary ?? existing.MetricsSummary,
                            MetricsDetail = metricsItem?.MetricsDetail ?? existing.MetricsDetail,
                        });
                    }
                }
                break;
            }
            case "driver.handoff":
            {
                ApplyHandoffPayload(data, threadId, list);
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
        EmptyVisibleStateCheck();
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
            EmptyVisibleStateCheck();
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
                if (_quotaHandoffThreadId == threadId)
                {
                    _quotaHandoffThreadId = "";
                    _quotaHandoffMessage = "";
                    _quotaSuggestedDrivers = new List<string>();
                    UpdateWave3Banners();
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
                    MetricsSummary = existing?.MetricsSummary ?? "",
                    MetricsDetail = existing?.MetricsDetail ?? "",
                };
                UpsertTimelineItem(threadId, updated);
                break;
            }
            case "context.usage":
            {
                var approximate = GetBool(data, "approx");
                var turnId = GetString(data, "turn_id");
                if (!string.IsNullOrEmpty(turnId))
                {
                    var existing = FindTimelineItem(threadId, "stream_" + turnId);
                    if (existing != null || !approximate)
                    {
                        var updated = BuildMetricsTimelineItem(existing, turnId, data, approximate, existing?.Streaming ?? false);
                        if (updated != null)
                        {
                            UpsertTimelineItem(threadId, updated);
                        }
                    }
                }
                ApplyContextUsageState(threadId, data);
                break;
            }
            case "context.compacted":
            {
                var compactedItem = BuildCompactionItem(threadId, data);
                if (compactedItem != null)
                {
                    UpsertTimelineItem(threadId, compactedItem);
                }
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
                    RefreshApprovalViews();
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
            case "turn.failed":
            {
                var turnId = GetString(data, "turn_id");
                if (!string.IsNullOrEmpty(turnId))
                {
                    _activeTurns.Remove(threadId);
                    var existing = FindTimelineItem(threadId, "stream_" + turnId);
                    if (existing != null)
                    {
                        var metricsItem = HasMetricsData(data)
                            ? BuildMetricsTimelineItem(existing, turnId, data, false, false)
                            : null;
                        UpsertTimelineItem(threadId, new TimelineItem
                        {
                            Id = existing.Id,
                            Kind = "assistant",
                            Text = existing.Text,
                            Thought = existing.Thought,
                            Streaming = false,
                            MetricsSummary = metricsItem?.MetricsSummary ?? existing.MetricsSummary,
                            MetricsDetail = metricsItem?.MetricsDetail ?? existing.MetricsDetail,
                        });
                    }
                }
                var state = GetString(data, "state");
                var errorText = GetString(data, "error");
                var errorCode = GetString(data, "error_code");
                UpdateThreadLocal(threadId, "idle");
                var isLimitFailure = state == "failed_limit_exceeded" ||
                    errorCode == "ERR_DRIVER_QUOTA_EXHAUSTED" || errorCode == "ERR_DRIVER_RATE_LIMITED";
                if (isLimitFailure)
                {
                    _quotaHandoffThreadId = threadId;
                    _quotaHandoffMessage = string.IsNullOrEmpty(errorText) ? state : errorText;
                    _quotaSuggestedDrivers = new List<string>();
                    if (data["suggested_handoff_drivers"] is JsonArray suggested)
                    {
                        foreach (var node in suggested)
                        {
                            if (node is JsonValue value && value.TryGetValue<string>(out var drv) && !string.IsNullOrEmpty(drv))
                            {
                                _quotaSuggestedDrivers.Add(DefaultDriver(drv));
                            }
                        }
                    }
                    UpdateWave3Banners();
                    UpdateComposerControls();
                }
                else if (state == "completed" && _quotaHandoffThreadId == threadId)
                {
                    _quotaHandoffThreadId = "";
                    _quotaHandoffMessage = "";
                    _quotaSuggestedDrivers = new List<string>();
                    UpdateWave3Banners();
                }
                var isFailure = !string.IsNullOrEmpty(state) && state != "completed" && state != "cancelled_by_user" && state != "running";
                if (isFailure && !isLimitFailure)
                {
                    var message = string.IsNullOrEmpty(errorText) ? state : errorText;
                    SetError(string.IsNullOrEmpty(errorCode) ? message : errorCode + ": " + message);
                }
                _ = SafeAsync(async () =>
                {
                    if (threadId == _activeThreadId)
                    {
                        await RefreshApprovalsAsync();
                        await RefreshDiffAsync();
                        await RefreshSkillStatusAsync();
                    }
                    var child = _threads.FirstOrDefault(t => t.Id == threadId);
                    var parentId = child != null && !string.IsNullOrEmpty(child.ParentThreadId) ? child.ParentThreadId : threadId;
                    await RefreshSubagentsAsync(parentId);
                    await RefreshThreadsAsync();
                });
                break;
            }
            case "driver.handoff":
            {
                ApplyHandoffPayload(data, threadId, null);
                var toDriver = DefaultDriver(GetString(data, "to_driver_id"));
                if (!string.IsNullOrEmpty(threadId))
                {
                    UpdateThreadConfigLocal(threadId, "", "", "", toDriver);
                    if (_quotaHandoffThreadId == threadId)
                    {
                        _quotaHandoffThreadId = "";
                        _quotaHandoffMessage = "";
                        _quotaSuggestedDrivers = new List<string>();
                        UpdateWave3Banners();
                    }
                    if (threadId == _activeThreadId)
                    {
                        UpdateComposerControls();
                        _ = SafeAsync(RefreshCapabilitiesForActiveWorkspaceAsync);
                    }
                }
                break;
            }
            case "subagent.spawned":
            {
                if (!string.IsNullOrEmpty(threadId))
                {
                    _ = SafeAsync(async () =>
                    {
                        await RefreshSubagentsAsync(threadId);
                        await RefreshThreadsAsync();
                    });
                }
                break;
            }
            case "checkpoint.updated":
            {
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
                if (data.ContainsKey("model") || data.ContainsKey("reasoning_effort") || data.ContainsKey("permission_mode"))
                {
                    var driver = data.ContainsKey("driver_id") ? DefaultDriver(GetString(data, "driver_id")) : null;
                    UpdateThreadConfigLocal(
                        threadIdFromData,
                        data.ContainsKey("model") ? GetString(data, "model") : null,
                        data.ContainsKey("reasoning_effort") ? GetString(data, "reasoning_effort") : null,
                        data.ContainsKey("permission_mode") ? GetString(data, "permission_mode") : null,
                        driver);
                    if (threadIdFromData == _activeThreadId)
                    {
                        UpdateComposerControls();
                    }
                }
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
        var item = new ApprovalItem
        {
            Id = GetString(data, "id"),
            TraceId = GetString(data, "trace_id"),
            ThreadId = threadId,
            TurnId = GetString(data, "turn_id"),
            ToolName = GetString(data, "tool_name"),
            TargetPath = GetString(data, "target_path"),
            Command = GetString(data, "command"),
            RiskLevel = GetString(data, "risk_level"),
            CreatedAtRaw = GetString(data, "created_at"),
            ExpiresAtRaw = GetString(data, "expires_at"),
        };
        item.InitTimestamps();
        return item;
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
            RefreshApprovalViews();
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
            DriverId = old.DriverId,
            WorktreeBranch = old.WorktreeBranch,
            WorktreePath = old.WorktreePath,
            Model = old.Model,
            ReasoningEffort = old.ReasoningEffort,
            PermissionMode = old.PermissionMode,
            ParentThreadId = old.ParentThreadId,
            Role = old.Role,
            IsolationMode = old.IsolationMode,
            IsSubagent = old.IsSubagent,
            HasSubagents = old.HasSubagents,
            SubagentCount = old.SubagentCount,
            SubagentsExpanded = old.SubagentsExpanded,
        };
        _suppressSelectionEvents = true;
        _threads[index] = updated;
        var visibleIndex = -1;
        for (var i = 0; i < _visibleThreads.Count; i++)
        {
            if (_visibleThreads[i].Id == threadId)
            {
                visibleIndex = i;
                break;
            }
        }
        if (visibleIndex >= 0)
        {
            _visibleThreads[visibleIndex] = updated;
        }
        if (_activeThreadId == threadId)
        {
            ThreadsList.SelectedItem = updated;
        }
        _suppressSelectionEvents = false;
        UpdateThreadChips();
        UpdatePendingUi();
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
        if (string.IsNullOrEmpty(approvalId) || _resolvingApprovalId == approvalId)
        {
            return;
        }
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        var item = _approvals.FirstOrDefault(a => a.Id == approvalId);
        if (item != null && item.IsExpired)
        {
            SetError(Localization.Get("ApprovalExpiredError"));
            return;
        }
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
        _resolvingApprovalId = approvalId;
        try
        {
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
        finally
        {
            _resolvingApprovalId = "";
        }
    }

    private async Task AddWorkspaceCoreAsync(TextBox sourceBox)
    {
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        var path = sourceBox.Text.Trim();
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
        sourceBox.Text = "";
        AddWorkspacePanel.Visibility = Visibility.Collapsed;
        await RefreshWorkspacesAsync();
        await RefreshSkillStatusAsync();
        await RefreshWorktreesAsync();
    }

    private async Task CreateThreadAsync()
    {
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        var title = NewThreadTitleBox.Text.Trim();
        if (string.IsNullOrEmpty(title))
        {
            title = Localization.Get("NewThreadDefault");
        }
        var worktreeEnabled = NewThreadWorktreeCheckBox.IsChecked == true;
        var branch = NewThreadBranchBox.Text.Trim();
        var parameters = new JsonObject
        {
            ["title"] = title,
            ["driver_id"] = _newThreadDriver,
            ["worktree_enabled"] = worktreeEnabled,
            ["branch"] = worktreeEnabled ? branch : "",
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
        NewThreadDialogOverlay.Visibility = Visibility.Collapsed;
        SetPage("workbench");
        await RefreshThreadsAsync();
        if (!string.IsNullOrEmpty(newId))
        {
            await SelectThreadInternalAsync(newId);
        }
        await RefreshWorktreesAsync();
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
        if (prompt == "/compact" || prompt.StartsWith("/compact ", StringComparison.Ordinal))
        {
            var focus = prompt.Length > "/compact".Length ? prompt.Substring("/compact".Length).Trim() : "";
            PromptBox.Text = "";
            await CompactActiveThreadAsync(focus);
            return;
        }
        if (prompt.StartsWith("/model ", StringComparison.Ordinal))
        {
            var requested = prompt.Substring("/model ".Length).Trim();
            var cfgThread = ActiveThreadItem();
            var cfgCaps = cfgThread == null ? null : CapsFor(cfgThread.DriverId);
            if (cfgThread != null && cfgCaps != null && cfgCaps.Models.Any(m => m.Id == requested))
            {
                PromptBox.Text = "";
                var modelOpt = cfgCaps.Models.FirstOrDefault(m => m.Id == requested);
                var nextEffort = modelOpt != null && !modelOpt.SupportsEffort ? "" : cfgThread.ReasoningEffort;
                UpdateThreadConfigLocal(cfgThread.Id, requested, nextEffort, cfgThread.PermissionMode, null);
                PersistThreadConfig(cfgThread.Id, requested, nextEffort, cfgThread.PermissionMode);
                UpdateComposerControls();
                return;
            }
        }
        PromptBox.Text = "";
        UpsertTimelineItem(threadId, new TimelineItem
        {
            Id = "local_user_" + Guid.NewGuid().ToString("N"),
            Kind = "user",
            Text = prompt,
        });
        UpdateThreadLocal(threadId, "running");
        var activeThread = _threads.FirstOrDefault(t => t.Id == threadId);
        var driverId = DefaultDriver(activeThread?.DriverId ?? "claude");
        await _pendingConfigTask;
        var turnParams = new JsonObject
        {
            ["thread_id"] = threadId,
            ["prompt"] = prompt,
            ["driver_id"] = driverId,
        };
        if (activeThread != null)
        {
            if (!string.IsNullOrEmpty(activeThread.Model)) turnParams["model"] = activeThread.Model;
            if (!string.IsNullOrEmpty(activeThread.ReasoningEffort)) turnParams["reasoning_effort"] = activeThread.ReasoningEffort;
            if (!string.IsNullOrEmpty(activeThread.PermissionMode)) turnParams["permission_mode"] = activeThread.PermissionMode;
        }
        var result = await _ipc.CallAsync("turn.start", turnParams);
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
        _inspectorPanel = panel;
        DiffPanel.Visibility = panel == "diff" ? Visibility.Visible : Visibility.Collapsed;
        SkillsPanel.Visibility = panel == "skills" ? Visibility.Visible : Visibility.Collapsed;
        DiagnosticsPanel.Visibility = panel == "diagnostics" ? Visibility.Visible : Visibility.Collapsed;
        UpdateInspectorTabStyles();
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
            Diagnostics.Instance.RecordMemorySample(_daemonPid > 0 ? _daemonPid : _launcher.DaemonPid, Diagnostics.Instance.NewTraceId());
        }
        RefreshDynamicTexts();
    }

    private sealed record ModelOption(string Id, string Label, int ContextWindow, bool SupportsEffort, string DefaultEffort);
    private sealed record PermissionOption(string Id, string Label);
    private sealed record SlashCommandOption(string Name, string Description, string ArgsHint, string Source);
    private sealed record ComboItem(string Id, string Label)
    {
        public override string ToString() => Label;
    }

    private sealed class DriverCaps
    {
        public string DriverId { get; init; } = "";
        public string DefaultModel { get; init; } = "";
        public List<ModelOption> Models { get; init; } = new();
        public List<string> EffortLevels { get; init; } = new();
        public string DefaultEffort { get; init; } = "";
        public List<PermissionOption> PermissionModes { get; init; } = new();
        public string DefaultPermissionMode { get; init; } = "";
        public List<SlashCommandOption> SlashCommands { get; init; } = new();
        public int ContextWindow { get; init; } = 200000;
        public double CompactionThreshold { get; init; } = 0.85;
        public bool SupportsNativeCompact { get; init; }
    }

    private sealed class ContextState
    {
        public int UsedTokens { get; set; }
        public int Window { get; set; } = 200000;
        public double Percent { get; set; }
        public double Threshold { get; set; } = 0.85;
        public bool NeedsCompaction { get; set; }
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
            if (value.TryGetValue<double>(out var asDouble))
            {
                return (long)asDouble;
            }
        }
        return 0;
    }

    private static double GetDouble(JsonObject? obj, string key)
    {
        if (obj != null && obj[key] is JsonValue value)
        {
            if (value.TryGetValue<double>(out var asDouble))
            {
                return asDouble;
            }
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

    // ---- Top bar / navigation / search ----

    private void NavWorkbenchButton_Click(object sender, RoutedEventArgs e) => SetPage("workbench");
    private void NavApprovalsButton_Click(object sender, RoutedEventArgs e) => SetPage("approvals");
    private void NavWorktreesButton_Click(object sender, RoutedEventArgs e) => SetPage("worktrees");
    private void SidebarProjectsButton_Click(object sender, RoutedEventArgs e) => SetPage("workbench");
    private void SidebarThreadsButton_Click(object sender, RoutedEventArgs e) => SetPage("workbench");
    private void SidebarApprovalInboxButton_Click(object sender, RoutedEventArgs e) => SetPage("approvals");
    private void SidebarSettingsButton_Click(object sender, RoutedEventArgs e) => SetPage("settings");
    private void SettingsButton_Click(object sender, RoutedEventArgs e) => SetPage("settings");

    private void SetPage(string page)
    {
        if (page != "workbench" && page != "approvals" && page != "worktrees" && page != "settings")
        {
            return;
        }
        _page = page;
        if (page == "settings" && TerminalHost.Visibility == Visibility.Visible)
        {
            CloseTerminal();
        }
        if (!string.IsNullOrEmpty(_searchQuery) || !string.IsNullOrEmpty(ContextSearchBox.Text))
        {
            _suppressSearchEvents = true;
            ContextSearchBox.Text = "";
            _searchQuery = "";
            _suppressSearchEvents = false;
        }
        ApplyPageVisibility();
        RefreshDynamicTexts();
        ApplyCurrentFilter();
        if (_connected)
        {
            if (page == "approvals")
            {
                _ = SafeAsync(RefreshApprovalsAsync);
            }
            else if (page == "worktrees")
            {
                _ = SafeAsync(() => RefreshWorktreesAsync());
            }
            else if (page == "settings")
            {
                _ = SafeAsync(RefreshDriversAsync);
                _ = SafeAsync(RefreshDaemonStatusAsync);
                _ = SafeAsync(() => RefreshUpdateStatusAsync(recordError: false));
            }
        }
    }

    private void ApplyPageVisibility()
    {
        WorkbenchPageRoot.Visibility = _page == "workbench" ? Visibility.Visible : Visibility.Collapsed;
        ApprovalsPageRoot.Visibility = _page == "approvals" ? Visibility.Visible : Visibility.Collapsed;
        WorktreesPageRoot.Visibility = _page == "worktrees" ? Visibility.Visible : Visibility.Collapsed;
        MainShell.Visibility = _page == "settings" ? Visibility.Collapsed : Visibility.Visible;
        SettingsShell.Visibility = _page == "settings" ? Visibility.Visible : Visibility.Collapsed;
    }

    private void ContextSearchBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (_suppressSearchEvents)
        {
            return;
        }
        _searchQuery = ContextSearchBox.Text ?? "";
        ApplyCurrentFilter();
    }

    private void RefreshButton_Click(object sender, RoutedEventArgs e)
    {
        if (!_connected)
        {
            _ = SafeAsync(ConnectDaemonAsync);
            return;
        }
        _ = SafeAsync(RefreshAllAsync);
    }

    private void DismissError_Click(object sender, RoutedEventArgs e) => ClearError();

    private void TerminalButton_Click(object sender, RoutedEventArgs e)
    {
        if (_page == "settings")
        {
            SetPage("workbench");
        }
        if (TerminalHost.Visibility == Visibility.Visible)
        {
            CloseTerminal();
            return;
        }
        TerminalHost.Visibility = Visibility.Visible;
        var cwd = !string.IsNullOrEmpty(_activeWorkspacePath) ? _activeWorkspacePath : _launcher.Paths.DataDir;
        TerminalDrawer.Start(cwd);
        UpdateTerminalButtonState();
    }

    private void TerminalDrawer_CloseRequested(object sender, EventArgs e) => CloseTerminal();

    private void CloseTerminal()
    {
        TerminalDrawer.Stop();
        TerminalHost.Visibility = Visibility.Collapsed;
        UpdateTerminalButtonState();
    }

    private void UpdateTerminalButtonState()
    {
        var open = TerminalHost.Visibility == Visibility.Visible;
        TerminalButton.Background = open ? UiTheme.AccentSoft : UiTheme.Transparent;
        TerminalButton.Foreground = open ? UiTheme.Accent : UiTheme.TextSecondary;
    }

    // ---- Sidebar workspaces / threads / new thread ----

    private void ToggleAddWorkspaceButton_Click(object sender, RoutedEventArgs e)
    {
        AddWorkspacePanel.Visibility = AddWorkspacePanel.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
        if (AddWorkspacePanel.Visibility == Visibility.Visible)
        {
            WorkspacePathBox.Focus(FocusState.Programmatic);
        }
    }

    private void AddWorkspaceButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(() => AddWorkspaceCoreAsync(WorkspacePathBox));
    }

    private void WorkspacesList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressSelectionEvents)
        {
            return;
        }
        if (WorkspacesList.SelectedItem is not WorkspaceItem workspace)
        {
            return;
        }
        if (workspace.Id == _activeWorkspaceId)
        {
            return;
        }
        _activeWorkspaceId = workspace.Id;
        _activeWorkspacePath = workspace.RootPath;
        foreach (var item in _workspaces)
        {
            item.IsActive = item.Id == _activeWorkspaceId;
        }
        RefreshDynamicTexts();
        if (_connected)
        {
            _ = SafeAsync(async () =>
            {
                await RefreshSkillStatusAsync();
                await RefreshWorktreesAsync();
                await RefreshDriversAsync();
            });
        }
    }

    private void ThreadsList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressSelectionEvents)
        {
            return;
        }
        if (ThreadsList.SelectedItem is not ThreadItem thread)
        {
            return;
        }
        if (thread.Id == _activeThreadId)
        {
            return;
        }
        if (_page != "workbench")
        {
            SetPage("workbench");
        }
        if (_connected)
        {
            _ = SafeAsync(() => SelectThreadInternalAsync(thread.Id));
        }
    }

    private void NewThreadButton_Click(object sender, RoutedEventArgs e) => OpenNewThreadDialog();
    private void EmptyNewThreadButton_Click(object sender, RoutedEventArgs e) => OpenNewThreadDialog();

    private void OpenNewThreadDialog()
    {
        NewThreadTitleBox.Text = "";
        NewThreadBranchBox.Text = "";
        NewThreadWorktreeCheckBox.IsChecked = false;
        NewThreadBranchBox.Visibility = Visibility.Collapsed;
        _newThreadDriver = "claude";
        UpdateNewThreadDriverButtons();
        NewThreadDialogOverlay.Visibility = Visibility.Visible;
        NewThreadTitleBox.Focus(FocusState.Programmatic);
    }

    private void NewThreadCancelButton_Click(object sender, RoutedEventArgs e)
    {
        NewThreadDialogOverlay.Visibility = Visibility.Collapsed;
    }

    private void NewThreadCreateButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(CreateThreadFromDialogAsync);
    }

    private async Task CreateThreadFromDialogAsync()
    {
        try
        {
            await CreateThreadAsync();
        }
        catch (Exception ex)
        {
            NewThreadDialogOverlay.Visibility = Visibility.Collapsed;
            SetError(DescribeError(ex));
        }
    }

    private void DriverClaudeButton_Click(object sender, RoutedEventArgs e) => SelectNewThreadDriver("claude");
    private void DriverCodexButton_Click(object sender, RoutedEventArgs e) => SelectNewThreadDriver("codex");
    private void DriverKimiButton_Click(object sender, RoutedEventArgs e) => SelectNewThreadDriver("kimi");

    private void SelectNewThreadDriver(string driverId)
    {
        _newThreadDriver = driverId;
        UpdateNewThreadDriverButtons();
    }

    private void UpdateNewThreadDriverButtons()
    {
        ApplyPillButton(DriverClaudeButton, _newThreadDriver == "claude");
        ApplyPillButton(DriverCodexButton, _newThreadDriver == "codex");
        ApplyPillButton(DriverKimiButton, _newThreadDriver == "kimi");
    }

    private void NewThreadWorktreeCheckBox_Toggled(object sender, RoutedEventArgs e)
    {
        if (NewThreadBranchBox == null)
        {
            return;
        }
        NewThreadBranchBox.Visibility = NewThreadWorktreeCheckBox.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
    }

    // ---- Wave 2: dynamic capabilities, config, context, slash completion, metrics ----

    private ThreadItem? ActiveThreadItem() =>
        string.IsNullOrEmpty(_activeThreadId) ? null : _threads.FirstOrDefault(t => t.Id == _activeThreadId);

    private DriverCaps? CapsFor(string driverId)
    {
        var id = DefaultDriver(driverId);
        return _capsByDriver.TryGetValue(id, out var caps) ? caps : null;
    }

    private static DriverCaps ParseDriverCaps(string driverId, JsonObject? obj)
    {
        var models = new List<ModelOption>();
        if (obj?["models"] is JsonArray modelArr)
        {
            foreach (var node in modelArr)
            {
                if (node is not JsonObject m) continue;
                var id = GetString(m, "id");
                if (string.IsNullOrEmpty(id)) continue;
                models.Add(new ModelOption(id, GetString(m, "label"), (int)GetLong(m, "context_window"), GetBool(m, "supports_effort"), GetString(m, "default_effort")));
            }
        }
        var levels = new List<string>();
        if (obj?["effort_levels"] is JsonArray levelArr)
        {
            foreach (var node in levelArr)
            {
                if (node is JsonValue value && value.TryGetValue<string>(out var level) && !string.IsNullOrEmpty(level))
                {
                    levels.Add(level);
                }
            }
        }
        var modes = new List<PermissionOption>();
        if (obj?["permission_modes"] is JsonArray modeArr)
        {
            foreach (var node in modeArr)
            {
                if (node is not JsonObject m) continue;
                var id = GetString(m, "id");
                if (!string.IsNullOrEmpty(id))
                {
                    modes.Add(new PermissionOption(id, GetString(m, "label")));
                }
            }
        }
        var commands = new List<SlashCommandOption>();
        if (obj?["slash_commands"] is JsonArray cmdArr)
        {
            foreach (var node in cmdArr)
            {
                if (node is not JsonObject c) continue;
                var name = GetString(c, "name");
                if (!string.IsNullOrEmpty(name))
                {
                    commands.Add(new SlashCommandOption(name, GetString(c, "description"), GetString(c, "args_hint"), GetString(c, "source")));
                }
            }
        }
        var window = (int)GetLong(obj, "context_window");
        var threshold = GetDouble(obj, "compaction_threshold");
        return new DriverCaps
        {
            DriverId = string.IsNullOrEmpty(GetString(obj, "driver_id")) ? driverId : GetString(obj, "driver_id"),
            DefaultModel = GetString(obj, "default_model"),
            Models = models,
            EffortLevels = levels,
            DefaultEffort = GetString(obj, "default_effort"),
            PermissionModes = modes,
            DefaultPermissionMode = GetString(obj, "default_permission_mode"),
            SlashCommands = commands,
            ContextWindow = window > 0 ? window : 200000,
            CompactionThreshold = threshold > 0 ? threshold : 0.85,
            SupportsNativeCompact = GetBool(obj, "supports_native_compact"),
        };
    }

    private async Task RefreshCapabilitiesForActiveWorkspaceAsync()
    {
        if (!_connected)
        {
            return;
        }
        foreach (var driverId in new[] { "claude", "codex", "kimi" })
        {
            try
            {
                var parameters = new JsonObject { ["driver_id"] = driverId };
                if (!string.IsNullOrEmpty(_activeWorkspacePath))
                {
                    parameters["workspace_path"] = _activeWorkspacePath;
                }
                var result = await _ipc.CallAsync("driver.capabilities", parameters);
                if (result is JsonObject capsObj)
                {
                    _capsByDriver[driverId] = ParseDriverCaps(driverId, capsObj);
                }
            }
            catch
            {
                // A missing driver capability must not block the workbench; default controls stay hidden.
            }
        }
        UpdateComposerControls();
        UpdateSlashPopup();
    }

    private string PermissionLabel(string id, string fallback)
    {
        var key = id switch
        {
            "default" => "PermissionModeDefault",
            "plan" => "PermissionModePlan",
            "acceptEdits" => "PermissionModeAcceptEdits",
            "bypassPermissions" => "PermissionModeBypassPermissions",
            "suggest" => "PermissionModeSuggest",
            "auto-edit" => "PermissionModeAutoEdit",
            "full-auto" => "PermissionModeFullAuto",
            "yolo" => "PermissionModeYolo",
            _ => "",
        };
        if (!string.IsNullOrEmpty(key))
        {
            var value = Localization.Get(key);
            if (value != key)
            {
                return value;
            }
        }
        return string.IsNullOrEmpty(fallback) ? id : fallback;
    }

    private void UpdateComposerControls()
    {
        if (_suppressComposerControls || DriverComboBox == null)
        {
            return;
        }
        _suppressComposerControls = true;
        try
        {
            var driverItems = new[] { "claude", "codex", "kimi" }.Select(d => new ComboItem(d, DriverLabels.LabelFor(d))).ToList();
            DriverComboBox.ItemsSource = driverItems;
            var thread = ActiveThreadItem();
            if (thread == null)
            {
                ModelComboBox.ItemsSource = null;
                EffortComboBox.ItemsSource = null;
                PermissionComboBox.ItemsSource = null;
                UpdateContextPill(null);
                return;
            }
            DriverComboBox.SelectedItem = driverItems.FirstOrDefault(i => i.Id == thread.DriverId);
            var caps = CapsFor(thread.DriverId);
            if (caps == null)
            {
                ModelComboBox.ItemsSource = null;
                EffortComboBox.ItemsSource = null;
                PermissionComboBox.ItemsSource = null;
                UpdateContextPill(thread);
                return;
            }
            var modelItems = caps.Models.Select(m => new ComboItem(m.Id, m.Label + " · " + (m.ContextWindow / 1000) + "k")).ToList();
            ModelComboBox.ItemsSource = modelItems;
            var effectiveModel = string.IsNullOrEmpty(thread.Model) ? caps.DefaultModel : thread.Model;
            ModelComboBox.SelectedItem = modelItems.FirstOrDefault(i => i.Id == effectiveModel);
            var modelOpt = caps.Models.FirstOrDefault(m => m.Id == effectiveModel);
            var supportsEffort = caps.EffortLevels.Count > 0 && modelOpt != null && modelOpt.SupportsEffort;
            EffortComboBox.Visibility = supportsEffort ? Visibility.Visible : Visibility.Collapsed;
            if (supportsEffort)
            {
                var effortItems = new List<ComboItem> { new("", Localization.Get("ComposerEffortDefault")) };
                effortItems.AddRange(caps.EffortLevels.Select(l => new ComboItem(l, CultureInfo.InvariantCulture.TextInfo.ToTitleCase(l))));
                EffortComboBox.ItemsSource = effortItems;
                EffortComboBox.SelectedItem = effortItems.FirstOrDefault(i => i.Id == thread.ReasoningEffort) ?? effortItems[0];
            }
            else
            {
                EffortComboBox.ItemsSource = null;
            }
            var permItems = caps.PermissionModes.Select(p => new ComboItem(p.Id, PermissionLabel(p.Id, p.Label))).ToList();
            PermissionComboBox.ItemsSource = permItems;
            var effectivePerm = string.IsNullOrEmpty(thread.PermissionMode) ? caps.DefaultPermissionMode : thread.PermissionMode;
            PermissionComboBox.SelectedItem = permItems.FirstOrDefault(i => i.Id == effectivePerm);
            UpdateContextPill(thread);
        }
        finally
        {
            _suppressComposerControls = false;
        }
    }

    private void UpdateThreadConfigLocal(string threadId, string? model, string? effort, string? mode, string? driverId)
    {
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
            Title = old.Title,
            Status = old.Status,
            WorkspacePath = old.WorkspacePath,
            DriverId = driverId ?? old.DriverId,
            WorktreeBranch = old.WorktreeBranch,
            WorktreePath = old.WorktreePath,
            Model = model ?? old.Model,
            ReasoningEffort = effort ?? old.ReasoningEffort,
            PermissionMode = mode ?? old.PermissionMode,
            ParentThreadId = old.ParentThreadId,
            Role = old.Role,
            IsolationMode = old.IsolationMode,
            IsSubagent = old.IsSubagent,
            HasSubagents = old.HasSubagents,
            SubagentCount = old.SubagentCount,
            SubagentsExpanded = old.SubagentsExpanded,
        };
        _suppressSelectionEvents = true;
        _threads[index] = updated;
        for (var i = 0; i < _visibleThreads.Count; i++)
        {
            if (_visibleThreads[i].Id == threadId)
            {
                _visibleThreads[i] = updated;
                break;
            }
        }
        if (_activeThreadId == threadId)
        {
            ThreadsList.SelectedItem = updated;
        }
        _suppressSelectionEvents = false;
        UpdateThreadChips();
    }

    private void PersistThreadConfig(string threadId, string model, string effort, string mode)
    {
        if (!_connected || string.IsNullOrEmpty(threadId))
        {
            return;
        }
        var previous = _pendingConfigTask;
        _pendingConfigTask = SafeAsync(async () =>
        {
            await previous;
            var result = await _ipc.CallAsync("thread.update_config", new JsonObject
            {
                ["thread_id"] = threadId,
                ["model"] = model ?? "",
                ["reasoning_effort"] = effort ?? "",
                ["permission_mode"] = mode ?? "",
            });
            if (result is JsonObject updated)
            {
                UpdateThreadConfigLocal(
                    threadId,
                    GetString(updated, "model"),
                    GetString(updated, "reasoning_effort"),
                    GetString(updated, "permission_mode"),
                    null);
                if (threadId == _activeThreadId)
                {
                    UpdateComposerControls();
                }
            }
        });
    }

    private void DriverComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressComposerControls || DriverComboBox.SelectedItem is not ComboItem item)
        {
            return;
        }
        var thread = ActiveThreadItem();
        if (thread == null || item.Id == thread.DriverId)
        {
            return;
        }
        // Revert the visual selection until the user confirms the cross-driver handoff dialog.
        UpdateComposerControls();
        _ = SafeAsync(() => ConfirmDriverSwitchAsync(thread, item.Id));
    }

    // ---- Wave 3: Cross-driver handoff, subagent progress, and turn checkpoints ----

    private async Task ConfirmDriverSwitchAsync(ThreadItem thread, string targetDriverId)
    {
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        var dialog = new ContentDialog
        {
            Title = Localization.Get("HandoffConfirmTitle"),
            Content = Localization.Format("HandoffConfirmMessage", DriverLabels.LabelFor(targetDriverId)),
            PrimaryButtonText = Localization.Get("HandoffConfirmAction"),
            CloseButtonText = Localization.Get("CommonCancel"),
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = Content.XamlRoot,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary)
        {
            return;
        }
        await HandoffThreadAsync(thread.Id, targetDriverId, LastUserPrompt(thread.Id));
    }

    private string LastUserPrompt(string threadId)
    {
        if (!_timelineByThread.TryGetValue(threadId, out var list))
        {
            return "";
        }
        var last = list.LastOrDefault(x => x.Kind == "user");
        return last?.Text ?? "";
    }

    private async Task<bool> HandoffThreadAsync(string threadId, string targetDriverId, string breakpoint)
    {
        if (!_connected || string.IsNullOrEmpty(threadId) || string.IsNullOrEmpty(targetDriverId))
        {
            return false;
        }
        try
        {
            var parameters = new JsonObject
            {
                ["thread_id"] = threadId,
                ["to_driver_id"] = targetDriverId,
            };
            if (!string.IsNullOrEmpty(breakpoint))
            {
                parameters["breakpoint"] = breakpoint;
            }
            var result = await _ipc.CallAsync("thread.handoff", parameters);
            if (result is not JsonObject obj)
            {
                return false;
            }
            var fromDriver = DefaultDriver(GetString(obj, "from_driver_id"));
            var toDriver = DefaultDriver(GetString(obj, "to_driver_id"));
            ApplyHandoffPayload(obj, threadId, null);
            UpdateThreadConfigLocal(threadId, "", "", "", toDriver);
            PersistThreadConfig(threadId, "", "", "");
            if (_quotaHandoffThreadId == threadId)
            {
                _quotaHandoffThreadId = "";
                _quotaHandoffMessage = "";
                _quotaSuggestedDrivers = new List<string>();
            }
            ShowWave3Notice(Localization.Format("HandoffDoneNotice", DriverLabels.LabelFor(fromDriver), DriverLabels.LabelFor(toDriver)));
            if (threadId == _activeThreadId)
            {
                UpdateComposerControls();
            }
            await TryRefreshStepAsync(RefreshCapabilitiesForActiveWorkspaceAsync);
            await RefreshThreadsAsync();
            return true;
        }
        catch (Exception ex)
        {
            SetError(DescribeError(ex));
            return false;
        }
    }

    private async Task RelayAfterQuotaAsync(string threadId, string driverId)
    {
        if (string.IsNullOrEmpty(threadId) || string.IsNullOrEmpty(driverId))
        {
            return;
        }
        var ok = await HandoffThreadAsync(threadId, driverId, LastUserPrompt(threadId));
        if (ok)
        {
            _quotaHandoffThreadId = "";
            _quotaHandoffMessage = "";
            _quotaSuggestedDrivers = new List<string>();
            UpdateWave3Banners();
        }
    }

    private void UpdateWave3Banners()
    {
        var hasQuota = !string.IsNullOrEmpty(_quotaHandoffThreadId);
        QuotaBanner.Visibility = hasQuota ? Visibility.Visible : Visibility.Collapsed;
        if (hasQuota)
        {
            QuotaBannerMessage.Text = _quotaHandoffMessage;
            QuotaRelayButtons.Children.Clear();
            foreach (var drv in _quotaSuggestedDrivers)
            {
                var target = drv;
                var btn = new Button
                {
                    Content = Localization.Format("QuotaRelayAction", DriverLabels.LabelFor(target)),
                    Tag = target,
                    FontSize = 11,
                    Padding = new Thickness(8, 3, 8, 3),
                    Background = UiTheme.Transparent,
                    BorderBrush = UiTheme.Warning,
                    Foreground = UiTheme.Warning,
                };
                btn.Click += async (_, _) =>
                {
                    var tid = _quotaHandoffThreadId;
                    await SafeAsync(() => RelayAfterQuotaAsync(tid, target));
                };
                QuotaRelayButtons.Children.Add(btn);
            }
        }
        Wave3NoticeBanner.Visibility = string.IsNullOrEmpty(_wave3Notice) ? Visibility.Collapsed : Visibility.Visible;
        Wave3NoticeText.Text = _wave3Notice;
        var hasSubagents = _subagents.Count > 0;
        SubagentPanel.Visibility = hasSubagents ? Visibility.Visible : Visibility.Collapsed;
        SubagentPanelTitle.Text = Localization.Format("SubagentPanelTitle", _subagents.Count);
    }

    private void ShowWave3Notice(string message)
    {
        _wave3Notice = message ?? "";
        UpdateWave3Banners();
    }

    private void QuotaDismiss_Click(object sender, RoutedEventArgs e)
    {
        _quotaHandoffThreadId = "";
        _quotaHandoffMessage = "";
        _quotaSuggestedDrivers = new List<string>();
        UpdateWave3Banners();
    }

    private void Wave3NoticeDismiss_Click(object sender, RoutedEventArgs e)
    {
        _wave3Notice = "";
        UpdateWave3Banners();
    }

    private void ThreadTreeToggle_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: string parentId } || string.IsNullOrEmpty(parentId))
        {
            return;
        }
        if (_collapsedSubagentParents.Contains(parentId))
        {
            _collapsedSubagentParents.Remove(parentId);
        }
        else
        {
            _collapsedSubagentParents.Add(parentId);
        }
        foreach (var item in _threads.Where(t => t.Id == parentId))
        {
            item.SubagentsExpanded = !_collapsedSubagentParents.Contains(parentId);
        }
        RebuildVisibleThreads(_activeThreadId);
    }

    private async Task RefreshSubagentsAsync(string threadId)
    {
        if (!_connected || string.IsNullOrEmpty(threadId))
        {
            return;
        }
        var thread = _threads.FirstOrDefault(t => t.Id == threadId);
        var parentId = thread != null && !string.IsNullOrEmpty(thread.ParentThreadId) ? thread.ParentThreadId : threadId;
        try
        {
            var result = await _ipc.CallAsync("subagent.list", new JsonObject { ["parent_thread_id"] = parentId });
            var items = new List<SubagentItem>();
            if (result is JsonObject obj && obj["subagents"] is JsonArray array)
            {
                foreach (var node in array)
                {
                    if (node is not JsonObject sub)
                    {
                        continue;
                    }
                    items.Add(new SubagentItem
                    {
                        ThreadId = GetString(sub, "thread_id"),
                        ParentThreadId = GetString(sub, "parent_thread_id"),
                        Title = GetString(sub, "title"),
                        DriverId = DefaultDriver(GetString(sub, "driver_id")),
                        IsolationMode = GetString(sub, "isolation_mode"),
                        Status = GetString(sub, "status"),
                    });
                }
            }
            _subagents.Clear();
            foreach (var item in items)
            {
                _subagents.Add(item);
            }
            UpdateWave3Banners();
        }
        catch (Exception ex)
        {
            SetError(DescribeError(ex));
        }
    }

    private void SubagentOpen_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string childId } && !string.IsNullOrEmpty(childId))
        {
            _ = SafeAsync(() => SelectThreadInternalAsync(childId));
        }
    }

    private void SubagentCancel_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: string childId } || string.IsNullOrEmpty(childId))
        {
            return;
        }
        var active = _threads.FirstOrDefault(t => t.Id == _activeThreadId);
        var parentId = active != null && !string.IsNullOrEmpty(active.ParentThreadId) ? active.ParentThreadId : _activeThreadId;
        _ = SafeAsync(async () =>
        {
            await _ipc.CallAsync("subagent.cancel", new JsonObject
            {
                ["parent_thread_id"] = parentId,
                ["subagent_thread_id"] = childId,
            });
            await RefreshSubagentsAsync(parentId);
            await RefreshThreadsAsync();
        });
    }

    private void SubagentCollect_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: string childId } || string.IsNullOrEmpty(childId))
        {
            return;
        }
        var active = _threads.FirstOrDefault(t => t.Id == _activeThreadId);
        var parentId = active != null && !string.IsNullOrEmpty(active.ParentThreadId) ? active.ParentThreadId : _activeThreadId;
        _ = SafeAsync(async () =>
        {
            var result = await _ipc.CallAsync("subagent.collect", new JsonObject
            {
                ["parent_thread_id"] = parentId,
                ["subagent_thread_id"] = childId,
            });
            if (result is JsonObject obj)
            {
                var output = GetString(obj, "output");
                if (string.IsNullOrWhiteSpace(output))
                {
                    output = Localization.Get("SubagentNoOutput");
                }
                var sub = obj["subagent"] as JsonObject;
                var title = sub != null ? GetString(sub, "title") : childId;
                ShowWave3Notice(title + ": " + output);
            }
        });
    }

    private void CheckpointDiff_Click(object sender, RoutedEventArgs e)
    {
        var turnId = TurnIdFromMessageTag((sender as Button)?.Tag as string);
        if (string.IsNullOrEmpty(turnId) || string.IsNullOrEmpty(_activeThreadId))
        {
            return;
        }
        var threadId = _activeThreadId;
        _ = SafeAsync(async () =>
        {
            try
            {
                var result = await _ipc.CallAsync("checkpoint.diff", new JsonObject
                {
                    ["thread_id"] = threadId,
                    ["turn_id"] = turnId,
                });
                var diff = result is JsonObject obj ? GetString(obj, "diff") : "";
                var text = new TextBlock
                {
                    Text = string.IsNullOrEmpty(diff) ? Localization.Get("CheckpointDiffEmpty") : diff,
                    FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Cascadia Mono, Consolas"),
                    FontSize = 12,
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true,
                };
                var scroller = new ScrollViewer
                {
                    Content = text,
                    MinWidth = 520,
                    MaxHeight = 420,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                };
                var dialog = new ContentDialog
                {
                    Title = Localization.Format("CheckpointDiffSheetTitle", turnId),
                    Content = scroller,
                    CloseButtonText = Localization.Get("CommonClose"),
                    XamlRoot = Content.XamlRoot,
                };
                await dialog.ShowAsync();
            }
            catch (Exception ex)
            {
                SetError(DescribeError(ex));
            }
        });
    }

    private void CheckpointRestore_Click(object sender, RoutedEventArgs e)
    {
        var turnId = TurnIdFromMessageTag((sender as Button)?.Tag as string);
        if (string.IsNullOrEmpty(turnId) || string.IsNullOrEmpty(_activeThreadId))
        {
            return;
        }
        var threadId = _activeThreadId;
        _ = SafeAsync(async () =>
        {
            try
            {
                var confirm = new ContentDialog
                {
                    Title = Localization.Get("CheckpointRestoreConfirmTitle"),
                    Content = Localization.Format("CheckpointRestoreConfirmMessage", turnId),
                    PrimaryButtonText = Localization.Get("CheckpointRestoreAction"),
                    CloseButtonText = Localization.Get("CommonCancel"),
                    DefaultButton = ContentDialogButton.Close,
                    XamlRoot = Content.XamlRoot,
                };
                if (await confirm.ShowAsync() != ContentDialogResult.Primary)
                {
                    return;
                }
                await _ipc.CallAsync("checkpoint.restore", new JsonObject
                {
                    ["thread_id"] = threadId,
                    ["turn_id"] = turnId,
                });
                ShowWave3Notice(Localization.Get("CheckpointRestoredNotice"));
                await RefreshDiffAsync();
                await RefreshThreadsAsync();
            }
            catch (Exception ex)
            {
                SetError(DescribeError(ex));
            }
        });
    }

    private static string TurnIdFromMessageTag(string? tag)
    {
        if (string.IsNullOrEmpty(tag) || !tag.StartsWith("stream_", StringComparison.Ordinal))
        {
            return "";
        }
        return tag.Substring("stream_".Length);
    }

    private TimelineItem? BuildHandoffTimelineItem(JsonObject data)
    {
        var segmentId = GetString(data, "segment_id");
        if (string.IsNullOrEmpty(segmentId))
        {
            segmentId = Guid.NewGuid().ToString("N");
        }
        var fromDriver = GetString(data, "from_driver_id");
        var toDriver = GetString(data, "to_driver_id");
        var capsule = data["capsule"] as JsonObject;
        var bytes = (int)GetLong(data, "capsule_bytes");
        var goal = capsule != null ? GetString(capsule, "original_goal") : "";
        var worktree = capsule?["worktree"] as JsonObject;
        var statusList = new List<string>();
        if (worktree?["git_status"] is JsonArray statusArr)
        {
            foreach (var node in statusArr)
            {
                if (node is JsonValue value && value.TryGetValue<string>(out var line) && !string.IsNullOrEmpty(line))
                {
                    statusList.Add(line);
                }
            }
        }
        var diffStat = worktree != null ? GetString(worktree, "git_diff_stat") : "";
        var decisions = new List<string>();
        if (capsule?["recent_decisions"] is JsonArray decArr)
        {
            foreach (var node in decArr)
            {
                if (node is JsonValue value && value.TryGetValue<string>(out var line) && !string.IsNullOrEmpty(line))
                {
                    decisions.Add(line);
                }
            }
        }
        var comments = new List<string>();
        if (capsule?["unresolved_comments"] is JsonArray cmtArr)
        {
            foreach (var node in cmtArr)
            {
                if (node is not JsonObject cmt)
                {
                    continue;
                }
                comments.Add(GetString(cmt, "file_path") + ":" + GetLong(cmt, "line_number") + " [" + GetString(cmt, "author") + "] " + GetString(cmt, "body"));
            }
        }
        var breakpoint = GetString(data, "breakpoint");
        if (string.IsNullOrEmpty(breakpoint) && capsule != null)
        {
            breakpoint = GetString(capsule, "breakpoint_request");
        }
        var lines = new List<string>
        {
            Localization.Format("HandoffCardHeader", DriverLabels.LabelFor(fromDriver), DriverLabels.LabelFor(toDriver), bytes),
        };
        if (!string.IsNullOrEmpty(breakpoint))
        {
            lines.Add(Localization.Format("HandoffBreakpointLine", breakpoint));
        }
        if (!string.IsNullOrEmpty(goal))
        {
            lines.Add(Localization.Format("HandoffGoalLine", goal));
        }
        if (decisions.Count > 0)
        {
            lines.Add(Localization.Format("HandoffDecisionsLine", string.Join("; ", decisions)));
        }
        lines.Add(Localization.Format("HandoffGitStatusLine", statusList.Count > 0 ? string.Join("; ", statusList) : Localization.Get("HandoffCleanStatus")));
        if (!string.IsNullOrEmpty(diffStat))
        {
            lines.Add(Localization.Format("HandoffDiffStatLine", diffStat));
        }
        lines.Add(Localization.Format("HandoffCommentsLine", comments.Count > 0 ? string.Join("; ", comments) : Localization.Get("HandoffNoComments")));
        return new TimelineItem
        {
            Id = "handoff_" + segmentId,
            Kind = "handoff",
            HandoffHeader = lines[0],
            HandoffSummary = string.Join("\n", lines.Skip(1)),
        };
    }

    private void ApplyHandoffPayload(JsonObject data, string threadId, List<TimelineItem>? replayList)
    {
        if (string.IsNullOrEmpty(threadId))
        {
            return;
        }
        var item = BuildHandoffTimelineItem(data);
        if (item == null)
        {
            return;
        }
        if (replayList != null)
        {
            UpsertInList(replayList, item);
        }
        else
        {
            UpsertTimelineItem(threadId, item);
        }
    }

    private void ModelComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressComposerControls || ModelComboBox.SelectedItem is not ComboItem item)
        {
            return;
        }
        var thread = ActiveThreadItem();
        if (thread == null)
        {
            return;
        }
        var caps = CapsFor(thread.DriverId);
        var modelOpt = caps?.Models.FirstOrDefault(m => m.Id == item.Id);
        var effort = thread.ReasoningEffort;
        if (modelOpt != null && !modelOpt.SupportsEffort)
        {
            effort = "";
        }
        UpdateThreadConfigLocal(thread.Id, item.Id, effort, thread.PermissionMode, null);
        PersistThreadConfig(thread.Id, item.Id, effort, thread.PermissionMode);
        UpdateComposerControls();
    }

    private void EffortComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressComposerControls || EffortComboBox.SelectedItem is not ComboItem item)
        {
            return;
        }
        var thread = ActiveThreadItem();
        if (thread == null || item.Id == thread.ReasoningEffort)
        {
            return;
        }
        UpdateThreadConfigLocal(thread.Id, thread.Model, item.Id, thread.PermissionMode, null);
        PersistThreadConfig(thread.Id, thread.Model, item.Id, thread.PermissionMode);
        UpdateComposerControls();
    }

    private void PermissionComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressComposerControls || PermissionComboBox.SelectedItem is not ComboItem item)
        {
            return;
        }
        var thread = ActiveThreadItem();
        if (thread == null)
        {
            return;
        }
        var caps = CapsFor(thread.DriverId);
        var effective = string.IsNullOrEmpty(thread.PermissionMode) ? caps?.DefaultPermissionMode : thread.PermissionMode;
        if (item.Id == effective)
        {
            return;
        }
        UpdateThreadConfigLocal(thread.Id, thread.Model, thread.ReasoningEffort, item.Id, null);
        PersistThreadConfig(thread.Id, thread.Model, thread.ReasoningEffort, item.Id);
        UpdateComposerControls();
    }

    private void UpdateContextPill(ThreadItem? thread)
    {
        if (ContextPillText == null)
        {
            return;
        }
        if (thread == null)
        {
            ContextPillRing.Text = "";
            ContextPillText.Text = "";
            ContextPillButton.IsEnabled = false;
            return;
        }
        ContextPillButton.IsEnabled = _compactingThreadId != thread.Id;
        _contextByThread.TryGetValue(thread.Id, out var ctx);
        var caps = CapsFor(thread.DriverId);
        var percent = ctx?.Percent ?? 0;
        var used = ctx?.UsedTokens ?? 0;
        var window = ctx?.Window ?? caps?.ContextWindow ?? 200000;
        var warning = percent >= 80.0;
        var compacting = _compactingThreadId == thread.Id;
        ContextPillRing.Text = warning ? "!" : "●";
        ContextPillRing.Foreground = warning ? UiTheme.Warning : UiTheme.Accent;
        ContextPillText.Text = compacting
            ? Localization.Get("ComposerContextCompacting")
            : percent.ToString("0", CultureInfo.InvariantCulture) + "%";
        ContextPillText.Foreground = warning ? UiTheme.Warning : UiTheme.TextPrimary;
        ContextPillButton.Background = warning ? UiTheme.WarningSoft : UiTheme.WellBg;
        ContextPillButton.BorderBrush = warning ? UiTheme.Warning : UiTheme.HairlineStrong;
        var tip = warning
            ? Localization.Format("ComposerContextTooltipWarning", percent, used, window)
            : Localization.Format("ComposerContextTooltip", percent, used, window);
        ToolTipService.SetToolTip(ContextPillButton, tip);
    }

    private void ContextPillButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(() => CompactActiveThreadAsync(""));
    }

    private async Task CompactActiveThreadAsync(string focusNote)
    {
        var thread = ActiveThreadItem();
        if (thread == null || !_connected)
        {
            return;
        }
        var caps = CapsFor(thread.DriverId);
        var effectiveModel = string.IsNullOrEmpty(thread.Model) ? caps?.DefaultModel ?? "" : thread.Model;
        var selectedModel = caps?.Models.FirstOrDefault(m => m.Id == effectiveModel);
        var window = selectedModel != null && selectedModel.ContextWindow > 0
            ? selectedModel.ContextWindow
            : (caps?.ContextWindow ?? 200000);
        var threshold = caps?.CompactionThreshold ?? 0.85;
        _compactingThreadId = thread.Id;
        UpdateContextPill(thread);
        try
        {
            await _pendingConfigTask;
            var parameters = new JsonObject { ["thread_id"] = thread.Id, ["automatic"] = false };
            if (!string.IsNullOrWhiteSpace(focusNote))
            {
                parameters["focus_note"] = focusNote.Trim();
            }
            var result = await _ipc.CallAsync("thread.compact", parameters);
            if (result is JsonObject obj)
            {
                ApplyCompactionResult(thread.Id, obj, window, threshold);
            }
        }
        finally
        {
            _compactingThreadId = "";
            UpdateComposerControls();
        }
    }

    private static string SlashSourceLabel(string source)
    {
        var key = source switch
        {
            "acp_advertised" => "SlashSourceAcp",
            "workspace_skill" => "SlashSourceWorkspace",
            "user_skill" => "SlashSourceUser",
            _ => "SlashSourceCli",
        };
        var value = Localization.Get(key);
        return value == key ? source.ToUpperInvariant() : value;
    }

    private void UpdateSlashPopup()
    {
        if (SlashPopup == null || PromptBox == null)
        {
            return;
        }
        var text = PromptBox.Text ?? "";
        var thread = ActiveThreadItem();
        var caps = thread == null ? null : CapsFor(thread.DriverId);
        _slashSuggestions = new List<SlashCommandOption>();
        if (caps != null && text.StartsWith("/", StringComparison.Ordinal) && !text.Skip(1).Any(char.IsWhiteSpace))
        {
            var query = text.Substring(1).ToLowerInvariant();
            int Score(string name)
            {
                var bare = name.TrimStart('/').ToLowerInvariant();
                if (query.Length == 0) return 0;
                if (bare.StartsWith(query, StringComparison.Ordinal)) return 1;
                if (bare.Contains(query, StringComparison.Ordinal)) return 2;
                var qi = 0;
                foreach (var ch in bare)
                {
                    if (qi < query.Length && ch == query[qi]) qi++;
                }
                return qi == query.Length ? 3 : -1;
            }
            _slashSuggestions = caps.SlashCommands
                .Select((cmd, idx) => (cmd, idx, score: Score(cmd.Name)))
                .Where(x => x.score >= 0)
                .OrderBy(x => x.score)
                .ThenBy(x => x.idx)
                .Select(x => x.cmd)
                .Take(12)
                .ToList();
        }
        if (_slashIndex >= _slashSuggestions.Count)
        {
            _slashIndex = 0;
        }
        SlashPopupList.Children.Clear();
        for (var i = 0; i < _slashSuggestions.Count; i++)
        {
            var idx = i;
            var cmd = _slashSuggestions[i];
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            row.Children.Add(new TextBlock { Text = cmd.Name, FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Cascadia Mono, Consolas"), Foreground = UiTheme.TextPrimary });
            if (!string.IsNullOrEmpty(cmd.ArgsHint))
            {
                row.Children.Add(new TextBlock { Text = cmd.ArgsHint, FontSize = 10.5, FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Cascadia Mono, Consolas"), Foreground = UiTheme.TextMuted });
            }
            if (!string.IsNullOrEmpty(cmd.Description))
            {
                row.Children.Add(new TextBlock { Text = cmd.Description, FontSize = 11, Foreground = UiTheme.TextSecondary, TextTrimming = Microsoft.UI.Xaml.TextTrimming.CharacterEllipsis, MaxWidth = 220 });
            }
            row.Children.Add(new TextBlock { Text = SlashSourceLabel(cmd.Source), FontSize = 9.5, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Cascadia Mono, Consolas"), Foreground = UiTheme.Accent, Margin = new Thickness(4, 0, 0, 0) });
            var button = new Button
            {
                Content = row,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(8, 4, 8, 4),
                Background = idx == _slashIndex ? UiTheme.AccentSoft : UiTheme.Transparent,
                BorderThickness = new Thickness(0),
            };
            button.Click += (_, _) => ApplySlashCommand(cmd);
            SlashPopupList.Children.Add(button);
        }
        SlashPopup.Visibility = _slashSuggestions.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void ApplySlashCommand(SlashCommandOption cmd)
    {
        PromptBox.Text = cmd.Name + " ";
        PromptBox.SelectionStart = PromptBox.Text.Length;
        PromptBox.Focus(FocusState.Programmatic);
        UpdateSlashPopup();
    }

    private void PromptBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        _slashIndex = 0;
        UpdateSlashPopup();
    }

    private static string BuildMetricsSummary(JsonObject data, bool approx)
    {
        var tps = GetDouble(data, "gen_tps");
        var ttft = GetLong(data, "ttft_ms");
        var output = GetLong(data, "output_tokens");
        var prefix = approx ? "~" : "";
        return prefix + tps.ToString("0.0", CultureInfo.InvariantCulture) + " tok/s · "
            + (ttft / 1000.0).ToString("0.0", CultureInfo.InvariantCulture) + "s TTFT · "
            + output.ToString(CultureInfo.InvariantCulture) + " out";
    }

    private static string BuildMetricsDetail(JsonObject data)
    {
        var input = GetLong(data, "input_tokens");
        var output = GetLong(data, "output_tokens");
        var cacheHit = GetDouble(data, "cache_hit_percent");
        var cacheRead = GetLong(data, "cache_read_input_tokens");
        var cacheCreate = GetLong(data, "cache_creation_input_tokens");
        var totalMs = GetLong(data, "total_duration_ms");
        var e2e = GetDouble(data, "e2e_tps");
        var partInput = Localization.Format("ChatMetricsInput", input);
        var partCache = Localization.Format("ChatMetricsCache", cacheHit, cacheRead, cacheCreate);
        var partTotal = Localization.Format("ChatMetricsTotal", totalMs / 1000.0, e2e);
        _ = output;
        return partInput + " · " + partCache + " · " + partTotal;
    }

    private static bool HasMetricsData(JsonObject data)
    {
        return GetLong(data, "input_tokens") > 0 || GetLong(data, "output_tokens") > 0
            || GetDouble(data, "gen_tps") > 0 || GetLong(data, "context_used_tokens") > 0;
    }

    private void ApplyContextUsageState(string threadId, JsonObject data)
    {
        if (GetBool(data, "approx"))
        {
            return;
        }
        var window = (int)GetLong(data, "context_window");
        var compacted = GetBool(data, "compacted");
        if (window <= 0 && !compacted)
        {
            return;
        }
        _contextByThread.TryGetValue(threadId, out var existing);
        var used = (int)GetLong(data, "context_used_tokens");
        var threshold = GetDouble(data, "compaction_threshold");
        if (threshold <= 0)
        {
            threshold = existing?.Threshold ?? 0.85;
        }
        var percent = GetDouble(data, "context_percent");
        if (percent <= 0 && window > 0)
        {
            percent = (double)used / window * 100.0;
        }
        _contextByThread[threadId] = new ContextState
        {
            UsedTokens = used,
            Window = window > 0 ? window : (existing?.Window ?? 200000),
            Percent = percent,
            Threshold = threshold,
            NeedsCompaction = GetBool(data, "needs_compaction") || percent >= threshold * 100.0,
        };
        if (threadId == _activeThreadId)
        {
            UpdateContextPill(ActiveThreadItem());
        }
    }

    private static string BuildCompactionHeader(string method, long before, long after, double percent, bool automatic)
    {
        var methodLabel = method == "native"
            ? Localization.Get("ChatCompactedMethodNative")
            : Localization.Get("ChatCompactedMethodCore");
        var header = Localization.Format("ChatCompactedHeader", methodLabel, before, after, percent);
        if (automatic)
        {
            header += " · " + Localization.Get("ChatCompactedAutomatic");
        }
        return header;
    }

    private TimelineItem? BuildCompactionItem(string threadId, JsonObject data)
    {
        var compactedAt = GetLong(data, "compacted_at_ms");
        if (compactedAt <= 0 || !_compactedCardKeys.Add(compactedAt))
        {
            return null;
        }
        var method = GetString(data, "method");
        var after = (int)GetLong(data, "tokens_after");
        var window = (int)GetLong(data, "context_window");
        var percent = GetDouble(data, "context_percent");
        _contextByThread.TryGetValue(threadId, out var existing);
        _contextByThread[threadId] = new ContextState
        {
            UsedTokens = after,
            Window = window > 0 ? window : (existing?.Window ?? 200000),
            Percent = percent,
            Threshold = existing?.Threshold ?? 0.85,
            NeedsCompaction = false,
        };
        if (threadId == _activeThreadId)
        {
            UpdateContextPill(ActiveThreadItem());
        }
        var header = BuildCompactionHeader(method, GetLong(data, "tokens_before"), after, percent, GetBool(data, "automatic"));
        return new TimelineItem
        {
            Id = "compacted_" + compactedAt.ToString(CultureInfo.InvariantCulture),
            Kind = "compaction",
            CompactionHeader = header,
            CompactionSummary = GetString(data, "summary"),
        };
    }

    private void ApplyCompactionResult(string threadId, JsonObject result, int window, double threshold)
    {
        var after = (int)GetLong(result, "tokens_after");
        var percent = GetDouble(result, "context_percent");
        var compactedAt = GetLong(result, "compacted_at_ms");
        _contextByThread[threadId] = new ContextState
        {
            UsedTokens = after,
            Window = window > 0 ? window : 200000,
            Percent = percent,
            Threshold = threshold,
            NeedsCompaction = false,
        };
        if (compactedAt > 0 && _compactedCardKeys.Add(compactedAt))
        {
            var header = BuildCompactionHeader(GetString(result, "method"), GetLong(result, "tokens_before"), after, percent, GetBool(result, "automatic"));
            UpsertTimelineItem(threadId, new TimelineItem
            {
                Id = "compacted_" + compactedAt.ToString(CultureInfo.InvariantCulture),
                Kind = "compaction",
                CompactionHeader = header,
                CompactionSummary = GetString(result, "summary"),
            });
        }
        UpdateContextPill(ActiveThreadItem());
    }

    private static TimelineItem? BuildMetricsTimelineItem(TimelineItem? existing, string turnId, JsonObject data, bool approx, bool streaming)
    {
        var summary = BuildMetricsSummary(data, approx);
        if (approx && existing != null && !string.IsNullOrEmpty(existing.MetricsSummary) && !existing.MetricsSummary.StartsWith("~", StringComparison.Ordinal))
        {
            return null;
        }
        return new TimelineItem
        {
            Id = "stream_" + turnId,
            Kind = "assistant",
            Text = existing?.Text ?? "",
            Thought = existing?.Thought ?? "",
            Streaming = streaming,
            MetricsSummary = summary,
            MetricsDetail = BuildMetricsDetail(data),
        };
    }

    // ---- Conversation / composer ----

    private void PromptBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        var ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        if (_slashSuggestions.Count > 0 && !ctrl)
        {
            if (e.Key == VirtualKey.Down)
            {
                _slashIndex = Math.Min(_slashIndex + 1, _slashSuggestions.Count - 1);
                UpdateSlashPopup();
                e.Handled = true;
                return;
            }
            if (e.Key == VirtualKey.Up)
            {
                _slashIndex = Math.Max(_slashIndex - 1, 0);
                UpdateSlashPopup();
                e.Handled = true;
                return;
            }
            if (e.Key == VirtualKey.Tab || e.Key == VirtualKey.Enter)
            {
                _slashIndex = Math.Min(Math.Max(_slashIndex, 0), _slashSuggestions.Count - 1);
                ApplySlashCommand(_slashSuggestions[_slashIndex]);
                e.Handled = true;
                return;
            }
        }
        if (e.Key != VirtualKey.Enter)
        {
            return;
        }
        if (!ctrl)
        {
            return;
        }
        e.Handled = true;
        _ = SafeAsync(SendPromptAsync);
    }

    private void SendButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(SendPromptAsync);
    }

    private void StopButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(CancelTurnAsync);
    }

    // ---- Inspector ----

    private void DiffTabButton_Click(object sender, RoutedEventArgs e) => ShowInspectorPanel("diff");
    private void SkillsTabButton_Click(object sender, RoutedEventArgs e) => ShowInspectorPanel("skills");
    private void DiagnosticsTabButton_Click(object sender, RoutedEventArgs e) => ShowInspectorPanel("diagnostics");

    private void RefreshInspectorButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(RefreshInspectorAsync);
    }

    private void DebugToggleButton_Click(object sender, RoutedEventArgs e)
    {
        ToggleDiagnostics();
    }

    private void LockSkillsButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(() => LoadSkillStatusAsync("skill.lock"));
    }

    private void VerifySkillsButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(() => LoadSkillStatusAsync("skill.verify"));
    }

    private void RefreshSkillsButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(RefreshSkillStatusAsync);
    }

    // ---- Approvals ----

    private void ApprovalFilterAllButton_Click(object sender, RoutedEventArgs e) => SetApprovalFilter("all");
    private void ApprovalFilterLocalButton_Click(object sender, RoutedEventArgs e) => SetApprovalFilter("local");
    private void ApprovalFilterRemoteButton_Click(object sender, RoutedEventArgs e) => SetApprovalFilter("remote");

    private void SetApprovalFilter(string filter)
    {
        _approvalFilter = filter;
        RefreshApprovalViews();
    }

    private void RefreshApprovalsButton_Click(object sender, RoutedEventArgs e)
    {
        if (_connected)
        {
            _ = SafeAsync(RefreshApprovalsAsync);
        }
    }

    private void ApprovalApprove_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: string approvalId } && !string.IsNullOrEmpty(approvalId))
        {
            _ = SafeAsync(() => ResolveApprovalAsync(approvalId, true));
        }
    }

    private void ApprovalDeny_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: string approvalId } && !string.IsNullOrEmpty(approvalId))
        {
            _ = SafeAsync(() => ResolveApprovalAsync(approvalId, false));
        }
    }

    // ---- Worktrees ----

    private async Task RefreshWorktreesAsync(bool preserveMessages = false)
    {
        if (!_connected)
        {
            _worktrees.Clear();
            _worktreeNoRepo = false;
            _worktreeRepoPath = _activeWorkspacePath;
            _worktreeCurrentBranch = "";
            if (!preserveMessages)
            {
                _worktreeError = "";
                _worktreeNotice = "";
            }
            RebuildVisibleWorktrees();
            UpdateWorktreeTexts();
            UpdateWorktreeEmptyState();
            return;
        }
        if (string.IsNullOrEmpty(_activeWorkspaceId) && string.IsNullOrEmpty(_activeWorkspacePath))
        {
            _worktrees.Clear();
            _worktreeNoRepo = true;
            _worktreeRepoPath = "";
            _worktreeCurrentBranch = "";
            if (!preserveMessages)
            {
                _worktreeError = "";
                _worktreeNotice = "";
            }
            RebuildVisibleWorktrees();
            UpdateWorktreeTexts();
            UpdateWorktreeEmptyState();
            return;
        }
        var parameters = new JsonObject();
        if (!string.IsNullOrEmpty(_activeWorkspaceId))
        {
            parameters["workspace_id"] = _activeWorkspaceId;
        }
        if (!string.IsNullOrEmpty(_activeWorkspacePath))
        {
            parameters["repo_path"] = _activeWorkspacePath;
        }
        try
        {
            var result = await _ipc.CallAsync("worktree.list", parameters);
            var obj = result as JsonObject;
            _worktrees.Clear();
            if (obj?["worktrees"] is JsonArray array)
            {
                foreach (var node in array)
                {
                    if (node is not JsonObject wt)
                    {
                        continue;
                    }
                    _worktrees.Add(new WorktreeItem
                    {
                        Path = GetString(wt, "path"),
                        Head = GetString(wt, "head"),
                        Branch = GetString(wt, "branch"),
                        IsMain = GetBool(wt, "is_main"),
                        Dirty = GetBool(wt, "dirty"),
                        ThreadId = GetString(wt, "thread_id"),
                        ThreadTitle = GetString(wt, "thread_title"),
                        ThreadStatus = GetString(wt, "thread_status"),
                    });
                }
            }
            _worktreeRepoPath = GetString(obj, "repo_path");
            if (string.IsNullOrEmpty(_worktreeRepoPath))
            {
                _worktreeRepoPath = _activeWorkspacePath;
            }
            _worktreeCurrentBranch = GetString(obj, "current_branch");
            _worktreeNoRepo = false;
            if (!preserveMessages)
            {
                _worktreeError = "";
                _worktreeNotice = "";
            }
        }
        catch (IpcCallException ex)
        {
            _worktrees.Clear();
            _worktreeRepoPath = _activeWorkspacePath;
            _worktreeCurrentBranch = "";
            _worktreeNoRepo = ex.Error.ErrorCode == "ERR_WORKTREE_GIT";
            if (!preserveMessages)
            {
                _worktreeNotice = "";
                _worktreeError = DescribeWorktreeError(ex, listMode: true);
            }
        }
        RebuildVisibleWorktrees();
        UpdateWorktreeTexts();
        UpdateWorktreeEmptyState();
    }

    private static string DescribeWorktreeError(IpcCallException ex, bool listMode)
    {
        var code = ex.Error.ErrorCode;
        var message = ex.Error.Message ?? "";
        var lower = message.ToLowerInvariant();
        if (code == "ERR_WORKTREE_GIT")
        {
            if (listMode && (lower.Contains("not a git repository") || lower.Contains("not a git work tree") || lower.Contains("not a working tree")))
            {
                return Localization.Get("WorktreeNotGitError");
            }
            if (lower.Contains("uncommitted") || lower.Contains("dirty") || lower.Contains("modified"))
            {
                return Localization.Get("WorktreeDirtyConflictError");
            }
            return Localization.Format("WorktreeGitErrorFormat", message) + " " + Localization.Get("WorktreeDirtyHint");
        }
        if (code == "ERR_WORKTREE_CONFLICT" || code == "ERR_CONFLICT")
        {
            if (lower.Contains("uncommitted") || lower.Contains("dirty") || lower.Contains("modified"))
            {
                return Localization.Get("WorktreeDirtyConflictError");
            }
            if (lower.Contains("conflict"))
            {
                return Localization.Format("WorktreeMergeConflictFormat", message);
            }
            return Localization.Get("WorktreeDirtyConflictError");
        }
        if (code == "ERR_TURN_RUNNING")
        {
            return Localization.Get("WorktreeTurnRunningError");
        }
        if (string.IsNullOrEmpty(code))
        {
            return message;
        }
        return code + ": " + message;
    }

    private void RebuildVisibleWorktrees()
    {
        var query = _searchQuery.Trim().ToLowerInvariant();
        _visibleWorktrees.Clear();
        foreach (var worktree in _worktrees)
        {
            var haystack = string.Join(" ", worktree.Path, worktree.Branch, worktree.Head, worktree.ThreadTitle, worktree.ThreadId).ToLowerInvariant();
            if (query.Length == 0 || haystack.Contains(query))
            {
                _visibleWorktrees.Add(worktree);
            }
        }
    }

    private void UpdateWorktreeTexts()
    {
        WorktreeBranchChip.Visibility = string.IsNullOrEmpty(_worktreeCurrentBranch) ? Visibility.Collapsed : Visibility.Visible;
        WorktreeBranchChipText.Text = _worktreeCurrentBranch;
        WorktreeRepoPathText.Text = !string.IsNullOrEmpty(_worktreeRepoPath) ? _worktreeRepoPath : _activeWorkspacePath;
        WorktreeErrorBanner.Visibility = string.IsNullOrEmpty(_worktreeError) ? Visibility.Collapsed : Visibility.Visible;
        WorktreeErrorText.Text = _worktreeError;
        WorktreeNoticeBanner.Visibility = string.IsNullOrEmpty(_worktreeNotice) ? Visibility.Collapsed : Visibility.Visible;
        WorktreeNoticeText.Text = _worktreeNotice;
    }

    private void UpdateWorktreeEmptyState()
    {
        var hasVisible = _visibleWorktrees.Count > 0;
        WorktreesItems.Visibility = hasVisible ? Visibility.Visible : Visibility.Collapsed;
        WorktreesEmptyState.Visibility = hasVisible ? Visibility.Collapsed : Visibility.Visible;
        if (hasVisible)
        {
            return;
        }
        string titleKey;
        string hintKey;
        if (!_connected)
        {
            titleKey = "WorktreesEmptyDisconnectedTitle";
            hintKey = "WorktreesEmptyDisconnectedHint";
        }
        else if (string.IsNullOrEmpty(_activeWorkspacePath) && string.IsNullOrEmpty(_activeWorkspaceId) || _worktreeNoRepo)
        {
            titleKey = "WorktreesEmptyNoRepoTitle";
            hintKey = "WorktreesEmptyNoRepoHint";
        }
        else if (_worktrees.Count > 0)
        {
            titleKey = "WorktreesEmptyFilterTitle";
            hintKey = "WorktreesEmptyFilterHint";
        }
        else
        {
            titleKey = "WorktreesEmptyNoneTitle";
            hintKey = "WorktreesEmptyNoneHint";
        }
        WorktreesEmptyTitleText.Text = Localization.Get(titleKey);
        WorktreesEmptyHintText.Text = Localization.Get(hintKey);
    }

    private void RefreshWorktreesButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(() => RefreshWorktreesAsync());
        if (_connected)
        {
            _ = SafeAsync(RefreshDaemonStatusAsync);
        }
    }

    private void DismissWorktreeError_Click(object sender, RoutedEventArgs e)
    {
        _worktreeError = "";
        UpdateWorktreeTexts();
    }

    private void DismissWorktreeNotice_Click(object sender, RoutedEventArgs e)
    {
        _worktreeNotice = "";
        UpdateWorktreeTexts();
    }

    private void WorktreeOpenThread_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: string threadId } && !string.IsNullOrEmpty(threadId))
        {
            SetPage("workbench");
            _ = SafeAsync(() => SelectThreadInternalAsync(threadId));
        }
    }

    private void WorktreeMerge_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: string threadId } && !string.IsNullOrEmpty(threadId))
        {
            _ = SafeAsync(() => MergeWorktreeAsync(threadId));
        }
    }

    private async Task MergeWorktreeAsync(string threadId)
    {
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        if (!string.IsNullOrEmpty(_worktreeBusyKey))
        {
            return;
        }
        _worktreeBusyKey = "merge:" + threadId;
        _worktreeError = "";
        _worktreeNotice = "";
        UpdateWorktreeTexts();
        try
        {
            var result = await _ipc.CallAsync("worktree.merge", new JsonObject { ["thread_id"] = threadId });
            var obj = result as JsonObject;
            var branch = GetString(obj, "branch");
            var target = GetString(obj, "target_branch");
            await RefreshWorktreesAsync(preserveMessages: true);
            _worktreeError = "";
            _worktreeNotice = Localization.Format("WorktreeMergedFormat", branch, target);
            UpdateWorktreeTexts();
            await RefreshThreadsAsync();
            await RefreshDiffAsync();
        }
        catch (IpcCallException ex)
        {
            _worktreeError = DescribeWorktreeError(ex, listMode: false);
            await RefreshWorktreesAsync(preserveMessages: true);
            UpdateWorktreeTexts();
            UpdateWorktreeEmptyState();
        }
        finally
        {
            _worktreeBusyKey = "";
        }
    }

    private void WorktreeRemove_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { Tag: string threadId } || string.IsNullOrEmpty(threadId))
        {
            return;
        }
        var target = _worktrees.FirstOrDefault(w => w.ThreadId == threadId);
        if (target == null)
        {
            return;
        }
        _worktreeRemoveTarget = target;
        ForceRemoveCheckBox.IsChecked = false;
        RemoveWorktreeMessageText.Text = Localization.Format("RemoveWorktreeMessageFormat", target.BranchDisplay, target.Path);
        RemoveWorktreeOverlay.Visibility = Visibility.Visible;
    }

    private void ForceRemoveCheckBox_Changed(object sender, RoutedEventArgs e)
    {
        // Confirmation button state is evaluated on confirm; no extra UI needed here.
    }

    private void RemoveWorktreeCancel_Click(object sender, RoutedEventArgs e)
    {
        _worktreeRemoveTarget = null;
        RemoveWorktreeOverlay.Visibility = Visibility.Collapsed;
    }

    private void RemoveWorktreeConfirm_Click(object sender, RoutedEventArgs e)
    {
        var target = _worktreeRemoveTarget;
        if (target == null)
        {
            RemoveWorktreeOverlay.Visibility = Visibility.Collapsed;
            return;
        }
        var force = ForceRemoveCheckBox.IsChecked == true;
        _ = SafeAsync(async () =>
        {
            await RemoveWorktreeAsync(target.ThreadId, force);
            if (string.IsNullOrEmpty(_worktreeError))
            {
                _worktreeRemoveTarget = null;
                RemoveWorktreeOverlay.Visibility = Visibility.Collapsed;
            }
        });
    }

    private async Task RemoveWorktreeAsync(string threadId, bool force)
    {
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        if (string.IsNullOrEmpty(threadId) || !string.IsNullOrEmpty(_worktreeBusyKey))
        {
            return;
        }
        _worktreeBusyKey = "remove:" + threadId;
        _worktreeError = "";
        _worktreeNotice = "";
        UpdateWorktreeTexts();
        try
        {
            await _ipc.CallAsync("worktree.remove", new JsonObject
            {
                ["thread_id"] = threadId,
                ["force"] = force,
            });
            if (threadId == _activeThreadId)
            {
                _activeThreadId = "";
                _timeline.Clear();
                UpdateThreadChips();
                EmptyVisibleStateCheck();
            }
            await RefreshWorktreesAsync(preserveMessages: true);
            _worktreeError = "";
            _worktreeNotice = Localization.Get("WorktreeRemovedNotice");
            UpdateWorktreeTexts();
            await RefreshThreadsAsync();
            await RefreshDiffAsync();
        }
        catch (IpcCallException ex)
        {
            _worktreeError = DescribeWorktreeError(ex, listMode: false);
            await RefreshWorktreesAsync(preserveMessages: true);
            UpdateWorktreeTexts();
            UpdateWorktreeEmptyState();
        }
        finally
        {
            _worktreeBusyKey = "";
        }
    }

    // ---- Settings ----

    private void SettingsNavGeneralButton_Click(object sender, RoutedEventArgs e) => SetSettingsPage("general");
    private void SettingsNavAppearanceButton_Click(object sender, RoutedEventArgs e) => SetSettingsPage("appearance");
    private void SettingsNavDriversButton_Click(object sender, RoutedEventArgs e) => SetSettingsPage("drivers");
    private void SettingsNavOutboundButton_Click(object sender, RoutedEventArgs e) => SetSettingsPage("outbound");
    private void SettingsNavSshButton_Click(object sender, RoutedEventArgs e) => SetSettingsPage("ssh");
    private void SettingsNavDiagnosticsButton_Click(object sender, RoutedEventArgs e) => SetSettingsPage("diagnostics");

    private void SetSettingsPage(string page)
    {
        if (page != "general" && page != "appearance" && page != "drivers" && page != "outbound" && page != "ssh" && page != "diagnostics")
        {
            return;
        }
        _settingsPage = page;
        ApplySettingsPageVisibility();
        UpdateSettingsSelection();
        try
        {
            SettingsScroll.ChangeView(null, 0, null, true);
        }
        catch
        {
            // Scroll reset is best effort.
        }
        if (_connected)
        {
            if (page == "drivers")
            {
                _ = SafeAsync(RefreshDriversAsync);
            }
            else if (page == "diagnostics" || page == "outbound" || page == "general")
            {
                _ = SafeAsync(RefreshDaemonStatusAsync);
            }
            if (page == "general")
            {
                _ = SafeAsync(() => RefreshUpdateStatusAsync(recordError: false));
            }
        }
        if (page == "general")
        {
            UpdateUpdateCard();
        }
        if (page == "ssh" && string.IsNullOrWhiteSpace(LeaseThreadIdBox.Text) && !string.IsNullOrEmpty(_activeThreadId))
        {
            LeaseThreadIdBox.Text = _activeThreadId;
        }
    }

    private void ApplySettingsPageVisibility()
    {
        SettingsPanelGeneral.Visibility = _settingsPage == "general" ? Visibility.Visible : Visibility.Collapsed;
        SettingsPanelAppearance.Visibility = _settingsPage == "appearance" ? Visibility.Visible : Visibility.Collapsed;
        SettingsPanelDrivers.Visibility = _settingsPage == "drivers" ? Visibility.Visible : Visibility.Collapsed;
        SettingsPanelOutbound.Visibility = _settingsPage == "outbound" ? Visibility.Visible : Visibility.Collapsed;
        SettingsPanelSsh.Visibility = _settingsPage == "ssh" ? Visibility.Visible : Visibility.Collapsed;
        SettingsPanelDiagnostics.Visibility = _settingsPage == "diagnostics" ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateSettingsNavFilter()
    {
        var query = _searchQuery.Trim().ToLowerInvariant();
        var buttons = new[]
        {
            (SettingsNavGeneralButton, "SettingsNavGeneral.Text"),
            (SettingsNavAppearanceButton, "SettingsNavAppearance.Text"),
            (SettingsNavDriversButton, "SettingsNavDrivers.Text"),
            (SettingsNavOutboundButton, "SettingsNavOutbound.Text"),
            (SettingsNavSshButton, "SettingsNavSsh.Text"),
            (SettingsNavDiagnosticsButton, "SettingsNavDiagnostics.Text"),
        };
        var any = false;
        foreach (var (button, key) in buttons)
        {
            var label = Localization.Get(key);
            var visible = query.Length == 0 || label.ToLowerInvariant().Contains(query);
            button.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
            any |= visible;
        }
        SettingsNoMatchText.Visibility = any ? Visibility.Collapsed : Visibility.Visible;
    }

    private void SettingsEnglishButton_Click(object sender, RoutedEventArgs e) => ApplyLanguage("en-US");
    private void SettingsChineseButton_Click(object sender, RoutedEventArgs e) => ApplyLanguage("zh-CN");

    private void ApplyLanguage(string language)
    {
        var normalized = Localization.NormalizeLanguage(language);
        if (string.Equals(_settings.Language, normalized, StringComparison.OrdinalIgnoreCase) && string.Equals(Localization.Language, normalized, StringComparison.OrdinalIgnoreCase))
        {
            return;
        }
        _settings.Language = normalized;
        _settings.Save(_launcher.Paths.DataDir);
        Localization.SetLanguage(normalized);
        RefreshCollectionBindings();
        RefreshDynamicTexts();
        if (!string.IsNullOrEmpty(_activeThreadId))
        {
            SyncActiveTimelineFromStore(_activeThreadId);
        }
    }

    private void SettingsLightCard_Click(object sender, RoutedEventArgs e) => ApplyThemeMode("light");
    private void SettingsDarkCard_Click(object sender, RoutedEventArgs e) => ApplyThemeMode("dark");

    private void ApplyThemeMode(string mode)
    {
        _settings.ThemeMode = string.Equals(mode, "light", StringComparison.OrdinalIgnoreCase) ? "light" : "dark";
        _settings.Save(_launcher.Paths.DataDir);
        ApplyTheme(_settings.ThemeMode);
        RefreshCollectionBindings();
        RefreshDynamicTexts();
    }

    private void SettingsAddWorkspaceButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(() => AddWorkspaceCoreAsync(SettingsWorkspacePathBox));
    }

    private async Task RefreshDriversAsync()
    {
        if (!_connected)
        {
            UpdateDriversView();
            return;
        }
        var parameters = new JsonObject();
        if (!string.IsNullOrEmpty(_activeWorkspacePath))
        {
            parameters["workspace_path"] = _activeWorkspacePath;
        }
        var result = await _ipc.CallAsync("driver.list", parameters);
        _drivers.Clear();
        if (result?["drivers"] is JsonArray array)
        {
            foreach (var node in array)
            {
                if (node is not JsonObject driver)
                {
                    continue;
                }
                var driverId = GetString(driver, "driver_id");
                var label = GetString(driver, "label");
                if (string.IsNullOrWhiteSpace(label))
                {
                    label = DriverLabels.LabelFor(driverId);
                }
                _drivers.Add(new DriverItem
                {
                    DriverId = driverId,
                    Label = label,
                    Adapter = GetString(driver, "adapter"),
                    Source = GetString(driver, "source"),
                    Status = GetString(driver, "status"),
                    Protocol = GetString(driver, "protocol"),
                    Policy = GetString(driver, "policy"),
                    Detail = GetString(driver, "detail"),
                });
            }
        }
        UpdateDriversView();
    }

    private void UpdateDriversView()
    {
        var query = _searchQuery.Trim().ToLowerInvariant();
        _visibleDrivers.Clear();
        foreach (var driver in _drivers)
        {
            var haystack = string.Join(" ", driver.Label, driver.DriverId, driver.Adapter, driver.Status, driver.Protocol, driver.Policy, driver.Detail).ToLowerInvariant();
            if (query.Length == 0 || haystack.Contains(query))
            {
                _visibleDrivers.Add(driver);
            }
        }
        DriversItems.Visibility = _visibleDrivers.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        DriversEmptyText.Visibility = _visibleDrivers.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (_visibleDrivers.Count == 0)
        {
            string key;
            if (!_connected)
            {
                key = "DriversEmptyOffline";
            }
            else if (_drivers.Count == 0)
            {
                key = "DriversEmptyConnect";
            }
            else
            {
                key = "DriversEmptyFilter";
            }
            DriversEmptyText.Text = Localization.Get(key);
        }
        DriversCheckedText.Text = Localization.Format("DriversCheckedFormat", _drivers.Count);
    }

    private void RefreshDriversButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(RefreshDriversAsync);
    }

    private void RunDoctorButton_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(async () =>
        {
            await RefreshDriversAsync();
            await RefreshDaemonStatusAsync();
            RefreshDynamicTexts();
        });
    }

    // ---- Outbound / leases ----

    private void LeaseScopeReadButton_Click(object sender, RoutedEventArgs e)
    {
        _leaseScope = "read";
        UpdateLeaseScopeButtons();
    }

    private void LeaseScopeWriteButton_Click(object sender, RoutedEventArgs e)
    {
        _leaseScope = "write";
        UpdateLeaseScopeButtons();
    }

    private void UpdateLeaseScopeButtons()
    {
        ApplyPillButton(LeaseScopeReadButton, _leaseScope == "read");
        ApplyPillButton(LeaseScopeWriteButton, _leaseScope == "write");
    }

    private void IssueLease_Click(object sender, RoutedEventArgs e)
    {
        _ = SafeAsync(IssueLeaseAsync);
    }

    private async Task IssueLeaseAsync()
    {
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        var threadId = LeaseThreadIdBox.Text.Trim();
        if (string.IsNullOrEmpty(threadId))
        {
            SetError(Localization.Get("LeaseIssueThreadRequired"));
            return;
        }
        if (!int.TryParse(LeaseTtlBox.Text.Trim(), out var ttl) || ttl < 30 || ttl > 86400)
        {
            SetError(Localization.Get("LeaseTtlInvalid"));
            return;
        }
        var result = await _ipc.CallAsync("token.issue", new JsonObject
        {
            ["thread_id"] = threadId,
            ["scope"] = _leaseScope,
            ["ttl_seconds"] = ttl,
        });
        var obj = result as JsonObject;
        var rawToken = GetString(obj, "token");
        if (string.IsNullOrEmpty(rawToken))
        {
            SetError(Localization.Get("LeaseIssueFailed"));
            return;
        }
        var leaseId = Guid.NewGuid().ToString("N");
        _leaseTokens[leaseId] = rawToken;
        rawToken = "";
        var stored = _leaseTokens[leaseId];
        var masked = stored.Length <= 8 ? "••••••••" : stored[..4] + "…" + stored[^4..];
        var issuedThread = GetString(obj, "thread_id");
        var issuedScope = GetString(obj, "scope");
        var item = new LeaseItem
        {
            Id = leaseId,
            TokenMasked = masked,
            ThreadId = string.IsNullOrEmpty(issuedThread) ? threadId : issuedThread,
            Scope = string.IsNullOrEmpty(issuedScope) ? _leaseScope : issuedScope,
            IssuedAtRaw = GetString(obj, "issued_at"),
            ExpiresAtRaw = GetString(obj, "expires_at"),
        };
        item.InitTimestamps();
        _leases.Insert(0, item);
        UpdateLeasesView();
    }

    private void LeaseRevoke_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: string leaseId } && !string.IsNullOrEmpty(leaseId))
        {
            _ = SafeAsync(() => RevokeLeaseAsync(leaseId));
        }
    }

    private async Task RevokeLeaseAsync(string leaseId)
    {
        if (!_connected)
        {
            SetError(Localization.Get("ErrorNotConnected"));
            return;
        }
        if (!_leaseTokens.TryGetValue(leaseId, out var rawToken) || string.IsNullOrEmpty(rawToken))
        {
            return;
        }
        await _ipc.CallAsync("token.revoke", new JsonObject { ["token"] = rawToken });
        rawToken = "";
        _leaseTokens.Remove(leaseId);
        var existing = _leases.FirstOrDefault(l => l.Id == leaseId);
        if (existing != null)
        {
            _leases.Remove(existing);
        }
        UpdateLeasesView();
    }

    private void UpdateLeasesView()
    {
        var query = _searchQuery.Trim().ToLowerInvariant();
        _visibleLeases.Clear();
        foreach (var lease in _leases)
        {
            var haystack = (lease.TokenMasked + " " + lease.ThreadId + " " + lease.Scope + " " + lease.ScopeLabel).ToLowerInvariant();
            if (query.Length == 0 || haystack.Contains(query))
            {
                _visibleLeases.Add(lease);
            }
        }
        LeasesItems.Visibility = _visibleLeases.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        LeasesEmptyText.Visibility = _visibleLeases.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        LeasesEmptyText.Text = Localization.Get(_leases.Count == 0 ? "LeasesEmpty" : "LeasesNoMatch");
        LeasesCountText.Text = Localization.Format("LeasesSessionCountFormat", _leases.Count);
    }

    // ---- Diagnostics toggle ----

    private void DebugToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_initializingDebugToggle)
        {
            return;
        }
        ToggleDiagnostics(DebugToggle.IsOn);
    }

    // ---- Update ----

    private void SettingsUpdateCheckButton_Click(object sender, RoutedEventArgs e)
    {
        _ = RunUpdateCheckAsync();
    }

    private void SettingsUpdateDownloadButton_Click(object sender, RoutedEventArgs e)
    {
        _ = RunUpdateDownloadAsync();
    }

    private void SettingsUpdateCancelButton_Click(object sender, RoutedEventArgs e)
    {
        _ = RunUpdateCancelAsync();
    }

    private void SettingsUpdateInstallButton_Click(object sender, RoutedEventArgs e)
    {
        _ = RunUpdateInstallAsync();
    }

    private Task RunUpdateCheckAsync() => RunUpdateActionAsync(async () =>
    {
        var result = await _ipc.CallAsync("update.check", new JsonObject { ["include_prerelease"] = false });
        var check = UpdateModels.ParseCheckResult(result);
        if (check != null)
        {
            if (_updateStatus == null)
            {
                _updateStatus = new UpdateStatus { Check = check, State = "idle" };
            }
            else
            {
                _updateStatus.Check = check;
            }
        }
    });

    private Task RunUpdateDownloadAsync() => RunUpdateActionAsync(async () =>
    {
        var result = await _ipc.CallAsync("update.download", new JsonObject());
        var status = UpdateModels.ParseStatus(result);
        if (status != null)
        {
            ApplyUpdateStatus(status);
        }
    });

    private Task RunUpdateCancelAsync() => RunUpdateActionAsync(async () =>
    {
        var result = await _ipc.CallAsync("update.cancel", new JsonObject());
        var status = UpdateModels.ParseStatus(result);
        if (status != null)
        {
            ApplyUpdateStatus(status);
        }
    });

    private Task RunUpdateInstallAsync() => RunUpdateActionAsync(async () =>
    {
        var result = await _ipc.CallAsync("update.install", new JsonObject());
        var install = UpdateModels.ParseInstallResult(result);
        if (install != null)
        {
            _updateLastInstall = install;
            if (_updateStatus != null)
            {
                _updateStatus.Staged = null;
            }
        }
    });

    private async Task RunUpdateActionAsync(Func<Task> action)
    {
        if (!_connected)
        {
            _updateActionErrorCode = "ERR_NOT_CONNECTED";
            _updateActionErrorMessage = "";
            _updateActionErrorVersion++;
            UpdateUpdateCard();
            return;
        }
        if (_updateActionBusy)
        {
            return;
        }
        _updateActionBusy = true;
        _updateActionErrorCode = "";
        _updateActionErrorMessage = "";
        UpdateUpdateCard();
        UpdateUpdatePolling();
        var succeeded = false;
        try
        {
            await action();
            succeeded = true;
        }
        catch (IpcCallException ex)
        {
            if (_connected && !_shuttingDown)
            {
                _updateActionErrorCode = ex.Error.ErrorCode;
                _updateActionErrorMessage = ex.Error.Message;
                _updateActionErrorVersion++;
            }
        }
        catch (Exception ex)
        {
            if (_connected && !_shuttingDown)
            {
                _updateActionErrorMessage = string.IsNullOrWhiteSpace(ex.Message) ? ex.GetType().Name : ex.Message;
                _updateActionErrorVersion++;
            }
        }
        finally
        {
            _updateActionBusy = false;
        }
        if (succeeded)
        {
            _updateActionErrorCode = "";
            _updateActionErrorMessage = "";
            UpdateUpdateCard();
            await RefreshUpdateStatusAsync(recordError: true);
        }
        else
        {
            UpdateUpdateCard();
            UpdateUpdatePolling();
            await RefreshUpdateStatusAsync(recordError: false, clearLocalError: false);
        }
    }

    private void ApplyUpdateStatus(UpdateStatus status, bool clearLocalError = true)
    {
        _updateStatus = status;
        _updateLastInstall = status.LastInstall;
        if (clearLocalError)
        {
            _updateActionErrorCode = "";
            _updateActionErrorMessage = "";
        }
        UpdateUpdateCard();
        UpdateUpdatePolling();
    }

    private async Task RefreshUpdateStatusAsync(bool recordError = true, bool clearLocalError = true)
    {
        if (!_connected || _shuttingDown)
        {
            UpdateUpdateCard();
            UpdateUpdatePolling();
            return;
        }
        var errorVersion = _updateActionErrorVersion;
        try
        {
            var result = await _ipc.CallAsync("update.status", new JsonObject());
            if (_shuttingDown)
            {
                return;
            }
            var status = UpdateModels.ParseStatus(result);
            if (status != null)
            {
                _updateStatus = status;
                _updateLastInstall = status.LastInstall;
                // Do not let a status response that was in flight before a
                // fresh action/refresh error clear that error.
                if (clearLocalError && errorVersion == _updateActionErrorVersion)
                {
                    _updateActionErrorCode = "";
                    _updateActionErrorMessage = "";
                }
            }
            UpdateUpdateCard();
        }
        catch (IpcCallException ex)
        {
            if (!_shuttingDown && recordError && _connected && string.IsNullOrEmpty(_updateActionErrorCode) && string.IsNullOrEmpty(_updateActionErrorMessage))
            {
                _updateActionErrorCode = ex.Error.ErrorCode;
                _updateActionErrorMessage = ex.Error.Message;
                _updateActionErrorVersion++;
            }
            UpdateUpdateCard();
        }
        finally
        {
            UpdateUpdatePolling();
        }
    }

    private bool UpdateNeedsPolling()
    {
        if (!_connected || _shuttingDown)
        {
            return false;
        }
        if (_updateActionBusy)
        {
            return true;
        }
        var state = _updateStatus?.State ?? "";
        var downloadState = _updateStatus?.Download?.State ?? "";
        return state == "downloading" || state == "checking" || state == "installing"
            || downloadState == "downloading" || downloadState == "verifying";
    }

    private void UpdateUpdatePolling()
    {
        if (_updatePollTimer == null)
        {
            return;
        }
        if (UpdateNeedsPolling())
        {
            if (!_updatePollTimer.IsEnabled)
            {
                _updatePollTimer.Start();
            }
        }
        else
        {
            _updatePollTimer.Stop();
        }
    }

    private void UpdateUpdateCard()
    {
        var status = _updateStatus;
        var connected = _connected && !_shuttingDown;
        var state = status?.State ?? "";
        var check = status?.Check;
        var download = status?.Download;
        var staged = status?.Staged;

        var currentVersion = status != null && !string.IsNullOrEmpty(status.CurrentVersion) ? status.CurrentVersion : "—";
        SettingsUpdateCurrentVersionText.Text = Localization.Format("UpdateCurrentVersionFormat", currentVersion);

        var stateKey = state switch
        {
            "idle" => "UpdateStateIdle",
            "checking" => "UpdateStateChecking",
            "downloading" => "UpdateStateDownloading",
            "ready" => "UpdateStateReady",
            "installing" => "UpdateStateInstalling",
            "error" => "UpdateStateError",
            _ => "UpdateStateUnknown",
        };
        SettingsUpdateStateChipText.Text = Localization.Get(stateKey);
        if (state == "ready")
        {
            SettingsUpdateStateChip.Background = UiTheme.SuccessSoft;
            SettingsUpdateStateChipText.Foreground = UiTheme.Success;
        }
        else if (state == "error")
        {
            SettingsUpdateStateChip.Background = UiTheme.DangerSoft;
            SettingsUpdateStateChipText.Foreground = UiTheme.Danger;
        }
        else if (state == "checking" || state == "downloading" || state == "installing")
        {
            SettingsUpdateStateChip.Background = UiTheme.AccentSoft;
            SettingsUpdateStateChipText.Foreground = UiTheme.Accent;
        }
        else
        {
            SettingsUpdateStateChip.Background = UiTheme.WellBg;
            SettingsUpdateStateChipText.Foreground = UiTheme.TextMuted;
        }

        if (!connected)
        {
            SettingsUpdateStateText.Text = Localization.Get("UpdateDisconnectedLabel");
        }
        else if (status == null)
        {
            SettingsUpdateStateText.Text = Localization.Get("UpdateStatusUnavailable");
        }
        else
        {
            var detailKey = state switch
            {
                "idle" => "UpdateStateIdleDetail",
                "checking" => "UpdateStateCheckingDetail",
                "downloading" => "UpdateStateDownloadingDetail",
                "ready" => "UpdateStateReadyDetail",
                "installing" => "UpdateStateInstallingDetail",
                "error" => "UpdateStateErrorDetail",
                _ => "UpdateStateUnknownDetail",
            };
            SettingsUpdateStateText.Text = Localization.Get(detailKey);
        }

        if (check != null)
        {
            var latest = !string.IsNullOrEmpty(check.LatestTag) ? check.LatestTag : check.LatestVersion;
            if (string.IsNullOrEmpty(latest))
            {
                latest = "—";
            }
            SettingsUpdateLatestVersionText.Text = check.UpdateAvailable
                ? Localization.Format("UpdateLatestAvailableFormat", latest)
                : Localization.Format("UpdateUpToDateFormat", latest);
            SettingsUpdateLatestVersionText.Foreground = check.UpdateAvailable ? UiTheme.Accent : UiTheme.TextSecondary;
            SettingsUpdateLatestVersionText.Visibility = Visibility.Visible;
        }
        else
        {
            SettingsUpdateLatestVersionText.Text = "";
            SettingsUpdateLatestVersionText.Visibility = Visibility.Collapsed;
        }

        var notesText = "";
        if (check != null)
        {
            var builder = new StringBuilder();
            if (!string.IsNullOrWhiteSpace(check.Title))
            {
                builder.Append(check.Title.Trim());
            }
            if (!string.IsNullOrWhiteSpace(check.Notes))
            {
                if (builder.Length > 0)
                {
                    builder.Append('\n');
                }
                builder.Append(check.Notes.Trim());
            }
            notesText = builder.ToString();
            if (notesText.Length > MaxUpdateNotesDisplayChars)
            {
                notesText = notesText[..MaxUpdateNotesDisplayChars] + "…";
            }
        }
        SettingsUpdateNotesText.Text = notesText;
        SettingsUpdateNotesText.Visibility = string.IsNullOrEmpty(notesText) ? Visibility.Collapsed : Visibility.Visible;

        var assetError = check?.AssetError;
        if (assetError != null)
        {
            var assetErrorText = DescribeUpdateError(assetError.Code, assetError.Message);
            SettingsUpdateAssetErrorText.Text = Localization.Format("UpdateAssetErrorFormat", assetErrorText);
            SettingsUpdateAssetErrorText.Visibility = Visibility.Visible;
        }
        else
        {
            SettingsUpdateAssetErrorText.Text = "";
            SettingsUpdateAssetErrorText.Visibility = Visibility.Collapsed;
        }

        var showPublisherNotice = check != null && !check.PublisherVerified;
        var publisherNoticeKey = check?.ChecksumVerified == true
            ? "UpdatePublisherUnverifiedNotice"
            : "UpdatePublisherUnverifiedNoChecksumNotice";
        SettingsUpdatePublisherNoticeText.Text = showPublisherNotice
            ? Localization.Get(publisherNoticeKey)
            : "";
        SettingsUpdatePublisherNoticeText.Visibility = showPublisherNotice ? Visibility.Visible : Visibility.Collapsed;

        var showProgress = connected && download != null && (state == "downloading" || download.State == "downloading" || download.State == "verifying");
        if (showProgress && download != null)
        {
            var percent = Math.Clamp(download.Percent, 0, 100);
            SettingsUpdateProgressText.Text = Localization.Format("UpdateProgressFormat", percent, FormatByteCount(download.BytesDownloaded), FormatByteCount(download.TotalBytes));
            SettingsUpdateProgressText.Visibility = Visibility.Visible;
        }
        else
        {
            SettingsUpdateProgressText.Text = "";
            SettingsUpdateProgressText.Visibility = Visibility.Collapsed;
        }

        var errorText = "";
        if (!string.IsNullOrEmpty(_updateActionErrorCode) || !string.IsNullOrEmpty(_updateActionErrorMessage))
        {
            errorText = DescribeUpdateError(_updateActionErrorCode, _updateActionErrorMessage);
        }
        else
        {
            var statusError = status?.Error;
            if (statusError != null)
            {
                errorText = DescribeUpdateError(statusError.Code, statusError.Message);
            }
        }
        SettingsUpdateErrorText.Text = errorText;
        SettingsUpdateErrorText.Visibility = string.IsNullOrEmpty(errorText) ? Visibility.Collapsed : Visibility.Visible;

        var lastInstall = status?.LastInstall ?? _updateLastInstall;
        if (lastInstall != null)
        {
            SettingsUpdateLastInstallText.Text = Localization.Get("UpdateLastInstallHeader") + "\n" + FormatInstallResult(lastInstall);
            SettingsUpdateLastInstallText.Visibility = Visibility.Visible;
        }
        else
        {
            SettingsUpdateLastInstallText.Text = "";
            SettingsUpdateLastInstallText.Visibility = Visibility.Collapsed;
        }

        var busyState = state == "checking" || state == "downloading" || state == "installing";
        var checkVisible = state == "" || state == "idle" || state == "ready" || state == "error";
        SettingsUpdateCheckButton.Visibility = checkVisible ? Visibility.Visible : Visibility.Collapsed;
        SettingsUpdateCheckButton.IsEnabled = connected && !_updateActionBusy && !busyState && checkVisible;

        var hasAsset = check != null && check.UpdateAvailable && check.Asset != null;
        var downloadVisible = hasAsset && !busyState;
        SettingsUpdateDownloadButton.Visibility = downloadVisible ? Visibility.Visible : Visibility.Collapsed;
        SettingsUpdateDownloadButton.IsEnabled = connected && !_updateActionBusy && downloadVisible;

        var cancelVisible = state == "downloading";
        SettingsUpdateCancelButton.Visibility = cancelVisible ? Visibility.Visible : Visibility.Collapsed;
        SettingsUpdateCancelButton.IsEnabled = connected && !_updateActionBusy && cancelVisible;

        var installVisible = staged != null && staged.Verified;
        var installAllowed = state == "idle" || state == "ready" || state == "error";
        SettingsUpdateInstallButton.Visibility = installVisible ? Visibility.Visible : Visibility.Collapsed;
        SettingsUpdateInstallButton.IsEnabled = connected && !_updateActionBusy && installVisible && installAllowed && !busyState;
    }

    private static string LocalizeUpdateErrorCode(string? code)
    {
        return (code ?? "") switch
        {
            "ERR_UPDATE_CHECK_FAILED" => Localization.Get("error.ERR_UPDATE_CHECK_FAILED"),
            "ERR_UPDATE_NO_ASSET" => Localization.Get("error.ERR_UPDATE_NO_ASSET"),
            "ERR_UPDATE_NO_CHECKSUM" => Localization.Get("error.ERR_UPDATE_NO_CHECKSUM"),
            "ERR_UPDATE_NOT_CHECKED" => Localization.Get("error.ERR_UPDATE_NOT_CHECKED"),
            "ERR_UPDATE_NOT_AVAILABLE" => Localization.Get("error.ERR_UPDATE_NOT_AVAILABLE"),
            "ERR_UPDATE_DOWNLOAD_FAILED" => Localization.Get("error.ERR_UPDATE_DOWNLOAD_FAILED"),
            "ERR_UPDATE_CHECKSUM_MISMATCH" => Localization.Get("error.ERR_UPDATE_CHECKSUM_MISMATCH"),
            "ERR_UPDATE_BUSY" => Localization.Get("error.ERR_UPDATE_BUSY"),
            "ERR_UPDATE_NOT_STAGED" => Localization.Get("error.ERR_UPDATE_NOT_STAGED"),
            "ERR_UPDATE_UNSUPPORTED" => Localization.Get("error.ERR_UPDATE_UNSUPPORTED"),
            "ERR_UPDATE_INSTALL_FAILED" => Localization.Get("error.ERR_UPDATE_INSTALL_FAILED"),
            "ERR_CANCELLED" => Localization.Get("error.ERR_CANCELLED"),
            "ERR_NOT_CONNECTED" => Localization.Get("ErrorNotConnected"),
            _ => "",
        };
    }

    private static string DescribeUpdateError(string? code, string? message)
    {
        var localized = LocalizeUpdateErrorCode(code);
        if (!string.IsNullOrEmpty(localized))
        {
            return localized;
        }
        if (!string.IsNullOrWhiteSpace(message))
        {
            return message;
        }
        return code ?? "";
    }

    private static string FormatInstallResult(UpdateInstallResult result)
    {
        var version = string.IsNullOrWhiteSpace(result.Version) ? "—" : result.Version;
        string main;
        switch (result.Status)
        {
            case "installer_launched":
                main = Localization.Format("UpdateInstallLaunchedFormat", version);
                break;
            case "staged":
                main = Localization.Format("UpdateInstallStagedFormat", version);
                break;
            case "installed":
                main = Localization.Format("UpdateInstallCompletedFormat", version);
                break;
            default:
                main = string.IsNullOrWhiteSpace(result.Message)
                    ? Localization.Format("UpdateInstallOtherFormat", version)
                    : result.Message;
                break;
        }
        var parts = new List<string> { main };
        if (result.ManualInstallRequired)
        {
            parts.Add(Localization.Get("UpdateInstallManualRequired"));
        }
        if (result.RestartRequired)
        {
            parts.Add(Localization.Get("UpdateInstallRestartRequired"));
        }
        if (!string.IsNullOrWhiteSpace(result.CommandHint))
        {
            parts.Add(Localization.Format("UpdateInstallCommandHintFormat", result.CommandHint));
        }
        return string.Join("\n", parts);
    }

    private static string FormatByteCount(long bytes)
    {
        if (bytes < 0)
        {
            bytes = 0;
        }
        const double unit = 1024.0;
        if (bytes < 1024)
        {
            return bytes.ToString(CultureInfo.InvariantCulture) + " B";
        }
        if (bytes < 1024 * 1024)
        {
            return (bytes / unit).ToString("0.0", CultureInfo.InvariantCulture) + " KB";
        }
        return (bytes / (unit * unit)).ToString("0.0", CultureInfo.InvariantCulture) + " MB";
    }

    // ---- Shutdown ----

    private void MainWindow_Closed(object sender, WindowEventArgs args)
    {
        _shuttingDown = true;
        _reconnectTimer?.Stop();
        _memoryTimer?.Stop();
        _approvalPollTimer?.Stop();
        _countdownTimer?.Stop();
        _updatePollTimer?.Stop();
        _leaseTokens.Clear();
        try
        {
            TerminalDrawer.Stop();
        }
        catch
        {
            // Terminal shutdown is best effort.
        }
        try
        {
            _tray?.Dispose();
        }
        catch
        {
            // Tray disposal is best effort.
        }
        try
        {
            _ = _ipc.DisconnectAsync();
        }
        catch
        {
            // Pipe shutdown is best effort.
        }
    }
}
