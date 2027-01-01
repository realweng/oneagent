#pragma once

#include <QHash>
#include <QJsonObject>
#include <QSet>
#include <QJsonValue>
#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVariantMap>

class DaemonLauncher;
class Diagnostics;
class QTimer;
class QTranslator;
class ThemeTokens;
class UdsIpcClient;
struct IpcError;

/// AppController is the QML-facing state machine for the Linux Qt 6 workbench.
/// All daemon traffic goes through UdsIpcClient (local UDS, 4-byte length prefixed JSON-RPC).
class AppController : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool connected READ connected NOTIFY connectedChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(QVariantList workspaces READ workspaces NOTIFY workspacesChanged)
    Q_PROPERTY(QVariantList threads READ threads NOTIFY threadsChanged)
    Q_PROPERTY(QVariantList timeline READ timeline NOTIFY timelineChanged)
    Q_PROPERTY(QVariantList approvals READ approvals NOTIFY approvalsChanged)
    Q_PROPERTY(QVariantMap daemonInfo READ daemonInfo NOTIFY daemonInfoChanged)
    Q_PROPERTY(QVariantMap skillStatus READ skillStatus NOTIFY skillStatusChanged)
    Q_PROPERTY(QVariantMap updateStatus READ updateStatus NOTIFY updateStatusChanged)
    Q_PROPERTY(bool updateBusy READ updateBusy NOTIFY updateStatusChanged)
    Q_PROPERTY(bool updatePending READ updatePending NOTIFY updateStatusChanged)
    Q_PROPERTY(QString updateErrorText READ updateErrorText NOTIFY updateStatusChanged)
    Q_PROPERTY(QString updateAssetErrorText READ updateAssetErrorText NOTIFY updateStatusChanged)
    Q_PROPERTY(QString activeThreadId READ activeThreadId WRITE setActiveThreadId NOTIFY activeThreadIdChanged)
    Q_PROPERTY(QString activeThreadTitle READ activeThreadTitle NOTIFY activeThreadIdChanged)
    Q_PROPERTY(QString activeWorkspaceId READ activeWorkspaceId NOTIFY activeWorkspaceChanged)
    Q_PROPERTY(QString activeWorkspaceName READ activeWorkspaceName NOTIFY activeWorkspaceChanged)
    Q_PROPERTY(QString activeWorkspacePath READ activeWorkspacePath NOTIFY activeWorkspaceChanged)
    Q_PROPERTY(QString errorBanner READ errorBanner NOTIFY errorBannerChanged)
    Q_PROPERTY(QString statusMessage READ statusMessage NOTIFY statusMessageChanged)
    Q_PROPERTY(QString themeMode READ themeMode WRITE setThemeMode NOTIFY themeModeChanged)
    Q_PROPERTY(QString language READ language WRITE setLanguage NOTIFY languageChanged)
    Q_PROPERTY(bool debugEnabled READ debugEnabled WRITE setDebugEnabled NOTIFY debugEnabledChanged)
    Q_PROPERTY(QString diffText READ diffText NOTIFY diffChanged)
    Q_PROPERTY(QString diffSummary READ diffSummary NOTIFY diffChanged)
    Q_PROPERTY(bool terminalVisible READ terminalVisible NOTIFY terminalVisibleChanged)
    Q_PROPERTY(bool windowMaximized READ windowMaximized NOTIFY windowMaximizedChanged)
    Q_PROPERTY(QString dataDir READ dataDir NOTIFY diagnosticsPathChanged)
    Q_PROPERTY(QString diagnosticsLogPath READ diagnosticsLogPath NOTIFY diagnosticsPathChanged)
    Q_PROPERTY(QString daemonSocketPath READ daemonSocketPath NOTIFY diagnosticsPathChanged)
    Q_PROPERTY(int pendingApprovalCount READ pendingApprovalCount NOTIFY approvalsChanged)
    Q_PROPERTY(QVariantList worktrees READ worktrees NOTIFY worktreesChanged)
    Q_PROPERTY(QString worktreeRepoPath READ worktreeRepoPath NOTIFY worktreesChanged)
    Q_PROPERTY(QString worktreeCurrentBranch READ worktreeCurrentBranch NOTIFY worktreesChanged)
    Q_PROPERTY(QString worktreeError READ worktreeError NOTIFY worktreesChanged)
    Q_PROPERTY(QString worktreeNotice READ worktreeNotice NOTIFY worktreesChanged)
    Q_PROPERTY(QString worktreeBusyKey READ worktreeBusyKey NOTIFY worktreesChanged)
    Q_PROPERTY(int daemonPid READ daemonPid NOTIFY daemonInfoChanged)
    Q_PROPERTY(QString daemonVersion READ daemonVersion NOTIFY daemonInfoChanged)
    Q_PROPERTY(QString appVersion READ appVersion CONSTANT)
    Q_PROPERTY(QVariantList drivers READ drivers NOTIFY driversChanged)
    Q_PROPERTY(QVariantList leases READ leases NOTIFY leasesChanged)
    Q_PROPERTY(QString activeSection READ activeSection WRITE setActiveSection NOTIFY activeSectionChanged)
    Q_PROPERTY(QVariantMap threadConfig READ threadConfig NOTIFY threadConfigChanged)
    Q_PROPERTY(QVariantMap capabilities READ capabilities NOTIFY capabilitiesChanged)
    Q_PROPERTY(QVariantMap contextState READ contextState NOTIFY contextChanged)
    Q_PROPERTY(QVariantList subagents READ subagents NOTIFY subagentsChanged)
    Q_PROPERTY(QVariantMap quotaHandoff READ quotaHandoff NOTIFY quotaHandoffChanged)
    Q_PROPERTY(QVariantMap pendingDriverSwitch READ pendingDriverSwitch NOTIFY driverSwitchChanged)
    Q_PROPERTY(QVariantMap pendingRestoreCheckpoint READ pendingRestoreCheckpoint NOTIFY restoreCheckpointChanged)
    Q_PROPERTY(QVariantList checkpoints READ checkpoints NOTIFY checkpointsChanged)
    Q_PROPERTY(QVariantMap checkpointDiff READ checkpointDiff NOTIFY checkpointDiffChanged)
    Q_PROPERTY(QString wave3Notice READ wave3Notice NOTIFY wave3NoticeChanged)

public:
    explicit AppController(QObject *parent = nullptr);
    ~AppController() override;

    void setTheme(ThemeTokens *theme);
    void initialize();

    bool connected() const { return m_connected; }
    bool busy() const { return m_busy; }
    QVariantList workspaces() const { return m_workspaces; }
    QVariantList threads() const { return m_threads; }
    QVariantList timeline() const { return m_timelineByThread.value(m_activeThreadId); }
    QVariantList approvals() const { return m_approvals; }
    QVariantMap daemonInfo() const { return m_daemonInfo; }
    QVariantMap skillStatus() const { return m_skillStatus; }
    QVariantMap updateStatus() const { return m_updateStatus; }
    bool updateBusy() const;
    bool updatePending() const { return m_updateRpcPending; }
    QString updateErrorText() const;
    QString updateAssetErrorText() const;
    QString activeThreadId() const { return m_activeThreadId; }
    QString activeThreadTitle() const;
    QString activeWorkspaceId() const { return m_activeWorkspaceId; }
    QString activeWorkspaceName() const;
    QString activeWorkspacePath() const;
    QString errorBanner() const { return m_errorBanner; }
    QString statusMessage() const;
    QString themeMode() const { return m_themeMode; }
    QString language() const { return m_language; }
    bool debugEnabled() const { return m_debugEnabled; }
    QString diffText() const { return m_diffText; }
    QString diffSummary() const { return m_diffSummary; }
    bool terminalVisible() const { return m_terminalVisible; }
    bool windowMaximized() const { return m_windowMaximized; }
    QString dataDir() const;
    QString diagnosticsLogPath() const;
    QString daemonSocketPath() const;
    int pendingApprovalCount() const { return m_approvals.size(); }
    QVariantList worktrees() const { return m_worktrees; }
    QString worktreeRepoPath() const { return m_worktreeRepoPath; }
    QString worktreeCurrentBranch() const { return m_worktreeCurrentBranch; }
    QString worktreeError() const { return m_worktreeError; }
    QString worktreeNotice() const { return m_worktreeNotice; }
    QString worktreeBusyKey() const { return m_worktreeBusyKey; }
    int daemonPid() const;
    QString daemonVersion() const;
    QString appVersion() const;
    QVariantList drivers() const { return m_drivers; }
    QVariantList leases() const { return m_leases; }
    QString activeSection() const { return m_activeSection; }
    QVariantMap threadConfig() const;
    QVariantMap capabilities() const;
    QVariantMap contextState() const;
    QVariantList subagents() const { return m_subagentsByParent.value(m_activeThreadId); }
    QVariantMap quotaHandoff() const { return m_quotaByThread.value(m_activeThreadId); }
    QVariantMap pendingDriverSwitch() const { return m_pendingDriverSwitch; }
    QVariantMap pendingRestoreCheckpoint() const { return m_pendingRestoreCheckpoint; }
    QVariantList checkpoints() const { return m_checkpointsByThread.value(m_activeThreadId); }
    QVariantMap checkpointDiff() const { return m_checkpointDiff; }
    QString wave3Notice() const { return m_wave3Notice; }

    Q_INVOKABLE void connectDaemon();
    Q_INVOKABLE void refreshAll();
    Q_INVOKABLE void selectThread(const QString &threadId);
    Q_INVOKABLE void setActiveThreadId(const QString &threadId);
    Q_INVOKABLE void createThread(const QString &title);
    Q_INVOKABLE void createThreadWithOptions(const QString &title,
                                             const QString &driverId,
                                             bool worktreeEnabled,
                                             const QString &branch);
    Q_INVOKABLE void addWorkspace(const QString &path);
    Q_INVOKABLE void selectWorkspace(const QString &workspaceId);
    Q_INVOKABLE void refreshWorktrees();
    Q_INVOKABLE void mergeWorktree(const QString &threadId);
    Q_INVOKABLE void removeWorktree(const QString &threadId, bool force);
    Q_INVOKABLE void clearWorktreeMessages();
    Q_INVOKABLE void refreshDrivers();
    Q_INVOKABLE void issueLease(const QString &threadId, const QString &scope, int ttlSeconds);
    Q_INVOKABLE void revokeLease(const QString &leaseId);
    Q_INVOKABLE void sendPrompt(const QString &prompt);
    Q_INVOKABLE void selectThreadDriver(const QString &driverId);
    Q_INVOKABLE void requestDriverSwitch(const QString &driverId);
    Q_INVOKABLE void confirmDriverSwitch();
    Q_INVOKABLE void cancelDriverSwitch();
    Q_INVOKABLE void relayAfterQuota(const QString &driverId);
    Q_INVOKABLE void dismissQuotaHandoff();
    Q_INVOKABLE void dismissWave3Notice();
    Q_INVOKABLE void cancelSubagent(const QString &parentThreadId, const QString &subagentThreadId);
    Q_INVOKABLE void collectSubagent(const QString &parentThreadId, const QString &subagentThreadId);
    Q_INVOKABLE void showCheckpointDiff(const QString &threadId, const QString &turnId);
    Q_INVOKABLE void dismissCheckpointDiff();
    Q_INVOKABLE void requestRestoreCheckpoint(const QString &threadId, const QString &turnId);
    Q_INVOKABLE void cancelRestoreCheckpoint();
    Q_INVOKABLE void confirmRestoreCheckpoint();
    Q_INVOKABLE void selectThreadModel(const QString &modelId);
    Q_INVOKABLE void selectThreadEffort(const QString &effort);
    Q_INVOKABLE void selectThreadPermissionMode(const QString &mode);
    Q_INVOKABLE void compactActiveThread(const QString &focusNote);
    Q_INVOKABLE QVariantList slashSuggestions(const QString &query) const;
    Q_INVOKABLE QString permissionModeLabel(const QString &id, const QString &fallback) const;
    Q_INVOKABLE QString slashSourceLabel(const QString &source) const;
    Q_INVOKABLE void cancelTurn();
    Q_INVOKABLE void resolveApproval(const QString &approvalId, bool allow);
    Q_INVOKABLE void refreshApprovals();
    Q_INVOKABLE void refreshDiff();
    Q_INVOKABLE void refreshSkillStatus();
    Q_INVOKABLE void lockSkills();
    Q_INVOKABLE void verifySkills();
    Q_INVOKABLE void refreshUpdateStatus();
    Q_INVOKABLE void checkForUpdate();
    Q_INVOKABLE void downloadUpdate();
    Q_INVOKABLE void cancelUpdate();
    Q_INVOKABLE void installUpdate();
    Q_INVOKABLE void setThemeMode(const QString &mode);
    Q_INVOKABLE void setLanguage(const QString &languageCode);
    Q_INVOKABLE void setDebugEnabled(bool enabled);
    Q_INVOKABLE void toggleTerminal();
    Q_INVOKABLE void setTerminalVisible(bool visible);
    Q_INVOKABLE void clearError();
    Q_INVOKABLE void minimizeWindow();
    Q_INVOKABLE void toggleMaximizeWindow();
    Q_INVOKABLE void closeWindow();
    Q_INVOKABLE void startWindowMove();
    Q_INVOKABLE void startWindowResize(int edges);
    void setWindowMaximized(bool maximized);
    void setActiveSection(const QString &section);
    Q_INVOKABLE QString terminalWorkingDirectory() const;

Q_SIGNALS:
    void connectedChanged();
    void busyChanged();
    void workspacesChanged();
    void threadsChanged();
    void timelineChanged();
    void approvalsChanged();
    void daemonInfoChanged();
    void skillStatusChanged();
    void updateStatusChanged();
    void activeThreadIdChanged();
    void activeWorkspaceChanged();
    void errorBannerChanged();
    void statusMessageChanged();
    void themeModeChanged();
    void languageChanged();
    void debugEnabledChanged();
    void diffChanged();
    void terminalVisibleChanged();
    void diagnosticsPathChanged();
    void worktreesChanged();
    void driversChanged();
    void leasesChanged();
    void activeSectionChanged();
    void threadConfigChanged();
    void capabilitiesChanged();
    void contextChanged();
    void subagentsChanged();
    void quotaHandoffChanged();
    void driverSwitchChanged();
    void restoreCheckpointChanged();
    void checkpointsChanged();
    void checkpointDiffChanged();
    void wave3NoticeChanged();
    void terminalVisibilityRequested(bool visible);
    void windowMaximizedChanged();
    void windowMinimizeRequested();
    void windowMaximizeToggleRequested();
    void windowCloseRequested();
    void windowMoveRequested();
    void windowResizeRequested(int edges);

private:
    void setBusy(bool busy);
    void setErrorText(const QString &text);
    void setError(const IpcError &error);
    void setStatusKey(const QString &key);
    void applyThemeMode();
    void applyLanguage();
    void scheduleReconnect(int delayMs);
    void onConnectedChanged(bool connected);
    void onProtocolError(const QString &errorCode, const QString &message);
    void onEventReceived(const QJsonObject &event);
    void refreshWorkspaces();
    void refreshThreads();
    void refreshDaemonStatus();
    void refreshSubscription();
    void refreshCapabilities();
    void replayThread(const QString &threadId);
    void updateThreadStatus(const QString &threadId, const QString &status);
    QVariantMap activeThreadMap() const;
    void updateThreadConfigLocal(const QString &threadId, const QVariantMap &changes);
    void persistThreadConfig(const QString &threadId,
                             const QString &model,
                             const QString &effort,
                             const QString &permissionMode);
    void applyContextUsage(const QString &threadId, const QJsonObject &data);
    void attachUsageMetrics(const QString &threadId,
                            const QString &turnId,
                            const QJsonObject &data,
                            bool approx);
    void attachCompaction(const QString &threadId, const QJsonObject &data, QVariantList *replayList = nullptr);
    void refreshSubagents(const QString &parentThreadId);
    void refreshCheckpoints(const QString &threadId);
    void applyHandoffPayload(const QJsonObject &payload, const QString &threadId);
    void upsertSubagent(const QVariantMap &info, const QString &parentThreadId);
    void performHandoff(const QString &threadId, const QString &toDriverId, const QString &breakpoint);
    QVariantMap checkpointForTurn(const QString &threadId, const QString &turnId) const;
    QString lastUserPrompt(const QString &threadId) const;
    void setWave3Notice(const QString &text);
    void applyUpdateStatus(const QJsonObject &status, bool clearActionError = true);
    void fetchUpdateStatus(bool clearActionError);
    void updateUpdatePollTimer();
    void handleUpdateRpcError(const IpcError &error);
    void clearUpdateActionError();
    QString localizeUpdateError(const QString &code, const QString &fallback) const;
    bool updateStateIsBusy() const;
    QString currentSkillWorkspacePath() const;
    int findTimelineIndex(const QVariantList &list, const QString &id) const;
    void appendDelta(const QString &threadId,
                     const QString &turnId,
                     const QString &text,
                     bool thought);
    void appendToolUpdate(const QString &threadId,
                          const QString &turnId,
                          const QString &toolCallId,
                          const QString &title,
                          const QString &kind,
                          const QString &status);
    static QVariantList jsonArrayToList(const QJsonValue &value);
    static QString displayTimeNow();

    DaemonLauncher *m_launcher = nullptr;
    UdsIpcClient *m_client = nullptr;
    ThemeTokens *m_theme = nullptr;
    QTimer *m_reconnectTimer = nullptr;
    QTimer *m_memoryTimer = nullptr;
    QTimer *m_connectTimeout = nullptr;
    QTimer *m_updatePollTimer = nullptr;
    QTranslator *m_translator = nullptr;

    bool m_connected = false;
    bool m_busy = false;
    QVariantList m_workspaces;
    QVariantList m_threads;
    QVariantList m_approvals;
    QVariantMap m_daemonInfo;
    QVariantMap m_skillStatus;
    QVariantMap m_updateStatus;
    QString m_updateActionErrorCode;
    QString m_updateActionErrorMessage;
    int m_updateActionErrorGeneration = 0;
    bool m_updateRpcPending = false;
    bool m_updateStatusInFlight = false;
    QVariantList m_worktrees;
    QString m_worktreeRepoPath;
    QString m_worktreeCurrentBranch;
    QString m_worktreeError;
    QString m_worktreeNotice;
    QString m_worktreeBusyKey;
    QVariantList m_drivers;
    QVariantList m_leases;
    QHash<QString, QString> m_leaseTokens;
    QString m_activeSection = QStringLiteral("workbench");
    QHash<QString, QVariantList> m_timelineByThread;
    QHash<QString, QString> m_activeTurns;
    QHash<QString, QVariantMap> m_capabilitiesByDriver;
    QHash<QString, QVariantMap> m_contextByThread;
    QHash<QString, QVariantList> m_subagentsByParent;
    QHash<QString, QVariantList> m_checkpointsByThread;
    QHash<QString, QVariantMap> m_quotaByThread;
    QVariantMap m_pendingDriverSwitch;
    QVariantMap m_pendingRestoreCheckpoint;
    QVariantMap m_checkpointDiff;
    QString m_wave3Notice;
    QString m_handoffInFlightThreadId;
    QHash<QString, int> m_configSeq;
    QSet<qint64> m_compactedCardKeys;
    QString m_compactingThreadId;
    QString m_activeThreadId;
    QString m_activeWorkspaceId;
    QString m_errorBanner;
    QString m_statusKey = QStringLiteral("offline");
    QString m_themeMode;
    QString m_language;
    bool m_debugEnabled = false;
    QString m_diffText;
    QString m_diffSummary;
    int m_diffAdded = 0;
    int m_diffRemoved = 0;
    bool m_terminalVisible = false;
    bool m_windowMaximized = false;
    bool m_initialized = false;
    bool m_shuttingDown = false;
};
