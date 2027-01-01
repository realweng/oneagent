#include "AppController.h"

#include "DaemonLauncher.h"
#include "Diagnostics.h"
#include "ThemeTokens.h"
#include "UdsIpcClient.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QSettings>
#include <QTimer>
#include <QTranslator>
#include <QUuid>

namespace {
constexpr int kReconnectDelayMs = 3000;
constexpr int kConnectTimeoutMs = 5000;
constexpr int kMemorySampleIntervalMs = 10000;
constexpr int kUpdatePollIntervalMs = 800;
constexpr int kReplayLimit = 500;

// The daemon omits empty optional fields (Go omitempty); normalize the status
// contract into a deterministic map so QML never dereferences missing keys.
QVariantMap normalizeUpdateCheck(const QJsonObject &check) {
    QVariantMap out;
    out.insert(QStringLiteral("update_available"),
               check.value(QStringLiteral("update_available")).toBool());
    out.insert(QStringLiteral("latest_version"),
               check.value(QStringLiteral("latest_version")).toString());
    out.insert(QStringLiteral("latest_tag"), check.value(QStringLiteral("latest_tag")).toString());
    out.insert(QStringLiteral("title"), check.value(QStringLiteral("title")).toString());
    out.insert(QStringLiteral("notes"), check.value(QStringLiteral("notes")).toString());
    out.insert(QStringLiteral("publisher_verified"),
               check.value(QStringLiteral("publisher_verified")).toBool());
    out.insert(QStringLiteral("checksum_verified"),
               check.value(QStringLiteral("checksum_verified")).toBool());
    const QJsonObject asset = check.value(QStringLiteral("asset")).toObject();
    QVariantMap assetMap;
    if (!asset.isEmpty()) {
        assetMap.insert(QStringLiteral("name"), asset.value(QStringLiteral("name")).toString());
        assetMap.insert(QStringLiteral("kind"), asset.value(QStringLiteral("kind")).toString());
        assetMap.insert(QStringLiteral("size"), asset.value(QStringLiteral("size")).toDouble(0));
    }
    out.insert(QStringLiteral("asset"), assetMap);
    const QJsonObject assetError = check.value(QStringLiteral("asset_error")).toObject();
    QVariantMap assetErrorMap;
    if (!assetError.isEmpty()) {
        assetErrorMap.insert(QStringLiteral("code"),
                             assetError.value(QStringLiteral("code")).toString());
        assetErrorMap.insert(QStringLiteral("message"),
                             assetError.value(QStringLiteral("message")).toString());
    }
    out.insert(QStringLiteral("asset_error"), assetErrorMap);
    return out;
}

QVariantMap normalizeUpdateDownload(const QJsonObject &download) {
    QVariantMap out;
    out.insert(QStringLiteral("percent"), download.value(QStringLiteral("percent")).toInt(0));
    out.insert(QStringLiteral("state"), download.value(QStringLiteral("state")).toString());
    out.insert(QStringLiteral("bytes_downloaded"),
               download.value(QStringLiteral("bytes_downloaded")).toDouble(0));
    out.insert(QStringLiteral("total_bytes"),
               download.value(QStringLiteral("total_bytes")).toDouble(0));
    return out;
}

QVariantMap normalizeUpdateStaged(const QJsonObject &staged) {
    QVariantMap out;
    out.insert(QStringLiteral("verified"), staged.value(QStringLiteral("verified")).toBool());
    out.insert(QStringLiteral("version"), staged.value(QStringLiteral("version")).toString());
    out.insert(QStringLiteral("name"), staged.value(QStringLiteral("name")).toString());
    out.insert(QStringLiteral("kind"), staged.value(QStringLiteral("kind")).toString());
    out.insert(QStringLiteral("size"), staged.value(QStringLiteral("size")).toDouble(0));
    return out;
}

QVariantMap normalizeUpdateInstall(const QJsonObject &install) {
    QVariantMap out;
    out.insert(QStringLiteral("status"), install.value(QStringLiteral("status")).toString());
    out.insert(QStringLiteral("manual_install_required"),
               install.value(QStringLiteral("manual_install_required")).toBool());
    out.insert(QStringLiteral("restart_required"),
               install.value(QStringLiteral("restart_required")).toBool());
    out.insert(QStringLiteral("version"), install.value(QStringLiteral("version")).toString());
    out.insert(QStringLiteral("command_hint"),
               install.value(QStringLiteral("command_hint")).toString());
    out.insert(QStringLiteral("message"), install.value(QStringLiteral("message")).toString());
    return out;
}

QVariantMap normalizeUpdateErrorInfo(const QJsonObject &error) {
    QVariantMap out;
    out.insert(QStringLiteral("code"), error.value(QStringLiteral("code")).toString());
    out.insert(QStringLiteral("message"), error.value(QStringLiteral("message")).toString());
    return out;
}

QVariantMap normalizeUpdateStatus(const QJsonObject &status) {
    QVariantMap out;
    out.insert(QStringLiteral("state"), status.value(QStringLiteral("state")).toString());
    out.insert(QStringLiteral("current_version"),
               status.value(QStringLiteral("current_version")).toString());
    out.insert(QStringLiteral("platform"), status.value(QStringLiteral("platform")).toString());
    out.insert(QStringLiteral("arch"), status.value(QStringLiteral("arch")).toString());
    out.insert(QStringLiteral("repository"), status.value(QStringLiteral("repository")).toString());
    const QJsonObject check = status.value(QStringLiteral("check")).toObject();
    out.insert(QStringLiteral("check"),
               check.isEmpty() ? QVariantMap() : normalizeUpdateCheck(check));
    const QJsonObject download = status.value(QStringLiteral("download")).toObject();
    out.insert(QStringLiteral("download"),
               download.isEmpty() ? QVariantMap() : normalizeUpdateDownload(download));
    const QJsonObject staged = status.value(QStringLiteral("staged")).toObject();
    out.insert(QStringLiteral("staged"),
               staged.isEmpty() ? QVariantMap() : normalizeUpdateStaged(staged));
    const QJsonObject lastInstall = status.value(QStringLiteral("last_install")).toObject();
    out.insert(QStringLiteral("last_install"),
               lastInstall.isEmpty() ? QVariantMap() : normalizeUpdateInstall(lastInstall));
    const QJsonObject error = status.value(QStringLiteral("error")).toObject();
    out.insert(QStringLiteral("error"),
               error.isEmpty() ? QVariantMap() : normalizeUpdateErrorInfo(error));
    return out;
}
} // namespace

AppController::AppController(QObject *parent) : QObject(parent) {
    m_launcher = new DaemonLauncher(this);
    m_client = new UdsIpcClient(this);
    m_reconnectTimer = new QTimer(this);
    m_reconnectTimer->setSingleShot(true);
    m_memoryTimer = new QTimer(this);
    m_memoryTimer->setInterval(kMemorySampleIntervalMs);
    m_connectTimeout = new QTimer(this);
    m_connectTimeout->setSingleShot(true);
    m_updatePollTimer = new QTimer(this);
    m_updatePollTimer->setInterval(kUpdatePollIntervalMs);
    m_updateStatus = normalizeUpdateStatus(QJsonObject());

    QSettings settings(QStringLiteral("OneAgent"), QStringLiteral("OneAgentLinux"));
    m_themeMode = settings.value(QStringLiteral("ui/theme"), QStringLiteral("dark")).toString();
    if (m_themeMode != QLatin1String("light") && m_themeMode != QLatin1String("dark")) {
        m_themeMode = QStringLiteral("dark");
    }
    m_language = settings.value(QStringLiteral("ui/language"), QStringLiteral("en_US")).toString();
    if (m_language != QLatin1String("zh_CN") && m_language != QLatin1String("en_US")) {
        m_language = QStringLiteral("en_US");
    }
    const bool envDebug = qEnvironmentVariable("ONEAGENT_DEBUG") == QLatin1String("1");
    m_debugEnabled = envDebug || settings.value(QStringLiteral("ui/debug"), false).toBool();

    connect(m_client, &UdsIpcClient::connectionChanged, this, &AppController::onConnectedChanged);
    connect(m_client, &UdsIpcClient::protocolError, this, &AppController::onProtocolError);
    connect(m_client, &UdsIpcClient::eventReceived, this, &AppController::onEventReceived);
    connect(m_reconnectTimer, &QTimer::timeout, this, &AppController::connectDaemon);
    connect(m_connectTimeout, &QTimer::timeout, this, [this]() {
        if (!m_connected) {
            m_client->disconnectFromDaemon();
            setBusy(false);
            setErrorText(tr("Timed out connecting to the local daemon."));
            setStatusKey(QStringLiteral("offline"));
            scheduleReconnect(kReconnectDelayMs);
        }
    });
    connect(m_memoryTimer, &QTimer::timeout, this, [this]() {
        if (m_debugEnabled) {
            Diagnostics::instance()->recordMemorySample(m_launcher ? m_launcher->pid() : 0);
        }
    });
    connect(m_updatePollTimer, &QTimer::timeout, this, &AppController::refreshUpdateStatus);
}

AppController::~AppController() {
    m_shuttingDown = true;
    if (m_reconnectTimer) {
        m_reconnectTimer->stop();
    }
    if (m_memoryTimer) {
        m_memoryTimer->stop();
    }
    if (m_updatePollTimer) {
        m_updatePollTimer->stop();
    }
    if (m_client) {
        m_client->disconnectFromDaemon();
    }
    if (m_translator) {
        QCoreApplication::removeTranslator(m_translator);
        m_translator = nullptr;
    }
}

void AppController::setTheme(ThemeTokens *theme) {
    m_theme = theme;
    applyThemeMode();
}

void AppController::initialize() {
    if (m_initialized) {
        return;
    }
    m_initialized = true;
    Diagnostics::instance()->configure(m_debugEnabled, dataDir());
    applyLanguage();
    applyThemeMode();
    if (m_debugEnabled) {
        m_memoryTimer->start();
        Diagnostics::instance()->recordMemorySample(m_launcher ? m_launcher->pid() : 0);
    }
    Q_EMIT diagnosticsPathChanged();
    connectDaemon();
}

QString AppController::activeThreadTitle() const {
    for (const QVariant &item : m_threads) {
        const QVariantMap thread = item.toMap();
        if (thread.value(QStringLiteral("id")).toString() == m_activeThreadId) {
            const QString title = thread.value(QStringLiteral("title")).toString();
            if (!title.isEmpty()) {
                return title;
            }
        }
    }
    return tr("New Thread");
}

QString AppController::activeWorkspaceName() const {
    const QString path = activeWorkspacePath();
    if (!path.isEmpty()) {
        const QString name = QFileInfo(path).fileName();
        if (!name.isEmpty()) {
            return name;
        }
        return path;
    }
    for (const QVariant &item : m_workspaces) {
        const QVariantMap ws = item.toMap();
        if (ws.value(QStringLiteral("id")).toString() == m_activeWorkspaceId) {
            return ws.value(QStringLiteral("name")).toString();
        }
    }
    return QString();
}

QString AppController::activeWorkspacePath() const {
    for (const QVariant &item : m_workspaces) {
        const QVariantMap ws = item.toMap();
        if (ws.value(QStringLiteral("id")).toString() == m_activeWorkspaceId) {
            const QString rootPath = ws.value(QStringLiteral("root_path")).toString();
            if (!rootPath.isEmpty()) {
                return rootPath;
            }
        }
    }
    for (const QVariant &item : m_threads) {
        const QVariantMap thread = item.toMap();
        if (thread.value(QStringLiteral("id")).toString() == m_activeThreadId) {
            return thread.value(QStringLiteral("workspace_path")).toString();
        }
    }
    if (!m_workspaces.isEmpty()) {
        return m_workspaces.first().toMap().value(QStringLiteral("root_path")).toString();
    }
    return QString();
}

QString AppController::dataDir() const {
    return m_launcher ? m_launcher->paths().dataDir : QString();
}

QString AppController::diagnosticsLogPath() const {
    return Diagnostics::instance()->logFilePath();
}

QString AppController::daemonSocketPath() const {
    return m_launcher ? m_launcher->paths().socketPath : QString();
}

int AppController::daemonPid() const {
    const int pid = m_daemonInfo.value(QStringLiteral("pid")).toInt();
    if (pid > 0) {
        return pid;
    }
    return m_launcher ? static_cast<int>(m_launcher->pid()) : 0;
}

QString AppController::daemonVersion() const {
    return m_daemonInfo.value(QStringLiteral("version")).toString();
}

QString AppController::appVersion() const {
    return QStringLiteral(ONEAGENT_LINUX_VERSION);
}

QString AppController::currentSkillWorkspacePath() const {
    const QString wsPath = activeWorkspacePath();
    if (!wsPath.isEmpty()) {
        return wsPath;
    }
    return QDir::homePath();
}

void AppController::setBusy(bool busy) {
    if (m_busy == busy) {
        return;
    }
    m_busy = busy;
    Q_EMIT busyChanged();
}

void AppController::setErrorText(const QString &text) {
    if (m_errorBanner == text) {
        return;
    }
    m_errorBanner = text;
    Q_EMIT errorBannerChanged();
}

void AppController::setError(const IpcError &error) {
    if (error.ok()) {
        return;
    }
    const QString code = error.errorCode.isEmpty()
                             ? QStringLiteral("ERR_RPC_%1").arg(error.code)
                             : error.errorCode;
    const QString message = error.message.isEmpty() ? code : error.message;
    setErrorText(code + QStringLiteral(": ") + message);
}

QString AppController::statusMessage() const {
    if (m_statusKey == QLatin1String("connected")) {
        return tr("Connected");
    }
    if (m_statusKey == QLatin1String("connecting")) {
        return tr("Connecting to daemon…");
    }
    return tr("Daemon offline");
}

void AppController::setStatusKey(const QString &key) {
    if (m_statusKey == key) {
        return;
    }
    m_statusKey = key;
    Q_EMIT statusMessageChanged();
}

void AppController::applyThemeMode() {
    if (m_theme) {
        m_theme->setDark(m_themeMode == QLatin1String("dark"));
    }
}

void AppController::applyLanguage() {
    if (m_translator) {
        QCoreApplication::removeTranslator(m_translator);
        delete m_translator;
        m_translator = nullptr;
    }
    m_translator = new QTranslator(this);
    const QString normalized = (m_language == QLatin1String("zh_CN")) ? QStringLiteral("zh_CN")
                                                                      : QStringLiteral("en_US");
    const QString path = QStringLiteral(":/i18n/oneagent_%1.qm").arg(normalized);
    if (m_translator->load(path)) {
        QCoreApplication::installTranslator(m_translator);
        qCDebug(oaApp) << "installed Qt translation" << normalized;
    } else {
        qCWarning(oaApp) << "failed to load Qt translation" << path;
        delete m_translator;
        m_translator = nullptr;
    }
}

void AppController::scheduleReconnect(int delayMs) {
    if (m_shuttingDown || m_connected) {
        return;
    }
    if (!m_reconnectTimer->isActive()) {
        m_reconnectTimer->start(delayMs);
    }
}

void AppController::connectDaemon() {
    if (m_shuttingDown || m_connected) {
        return;
    }
    m_reconnectTimer->stop();
    setBusy(true);
    setStatusKey(QStringLiteral("connecting"));
    QString error;
    if (!m_launcher->ensureRunning(m_debugEnabled, kConnectTimeoutMs, &error)) {
        setBusy(false);
        setErrorText(error);
        setStatusKey(QStringLiteral("offline"));
        scheduleReconnect(kReconnectDelayMs);
        return;
    }
    QString token;
    if (!m_launcher->readBootToken(&token, &error)) {
        token.clear();
        setBusy(false);
        setErrorText(error);
        setStatusKey(QStringLiteral("offline"));
        scheduleReconnect(kReconnectDelayMs);
        return;
    }
    m_connectTimeout->start(kConnectTimeoutMs);
    if (OA_DIAG_ENABLED) {
        QJsonObject extra;
        extra.insert(QStringLiteral("socket"), m_launcher->paths().socketPath);
        Diagnostics::instance()->recordEvent(QStringLiteral("linux.app"),
                                             QStringLiteral("daemon.connect"),
                                             Diagnostics::instance()->newTraceId(), 0, 0, 0,
                                             QString(), extra);
    }
    m_client->connectToDaemon(m_launcher->paths().socketPath, token);
    token.clear();
}

void AppController::onConnectedChanged(bool connectedNow) {
    m_connected = connectedNow;
    Q_EMIT connectedChanged();
    if (connectedNow) {
        m_connectTimeout->stop();
        setBusy(false);
        setErrorText(QString());
        setStatusKey(QStringLiteral("connected"));
        if (OA_DIAG_ENABLED) {
            Diagnostics::instance()->recordMemorySample(m_launcher ? m_launcher->pid() : 0);
        }
        refreshAll();
    } else {
        m_connectTimeout->stop();
        setBusy(false);
        setStatusKey(QStringLiteral("offline"));
        m_activeTurns.clear();
        m_leases.clear();
        m_leaseTokens.clear();
        Q_EMIT leasesChanged();
        m_updateRpcPending = false;
        m_updateStatusInFlight = false;
        clearUpdateActionError();
        if (m_updatePollTimer) {
            m_updatePollTimer->stop();
        }
        Q_EMIT updateStatusChanged();
        scheduleReconnect(kReconnectDelayMs);
    }
}

void AppController::onProtocolError(const QString &errorCode, const QString &message) {
    if (m_shuttingDown) {
        return;
    }
    setErrorText(errorCode.isEmpty() ? message : (errorCode + QStringLiteral(": ") + message));
    if (!m_connected) {
        m_connectTimeout->stop();
        setBusy(false);
        setStatusKey(QStringLiteral("offline"));
        scheduleReconnect(kReconnectDelayMs);
    }
}

QVariantList AppController::jsonArrayToList(const QJsonValue &value) {
    QVariantList list;
    const QJsonArray array = value.toArray();
    list.reserve(array.size());
    for (const QJsonValue &entry : array) {
        list.append(entry.toObject().toVariantMap());
    }
    return list;
}

QString AppController::displayTimeNow() {
    return QDateTime::currentDateTime().toString(QStringLiteral("HH:mm"));
}

void AppController::refreshAll() {
    if (!m_connected) {
        return;
    }
    refreshDaemonStatus();
    refreshWorkspaces();
    refreshThreads();
    refreshApprovals();
    refreshWorktrees();
    refreshSubscription();
    refreshUpdateStatus();
}

void AppController::refreshDaemonStatus() {
    m_client->call(
        QStringLiteral("daemon.status"), QJsonObject(),
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            m_daemonInfo = result.toObject().toVariantMap();
            Q_EMIT daemonInfoChanged();
        });
}

void AppController::refreshWorkspaces() {
    m_client->call(
        QStringLiteral("workspace.list"), QJsonObject(),
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            const QJsonObject obj = result.toObject();
            m_workspaces = jsonArrayToList(obj.value(QStringLiteral("workspaces")));
            if (m_activeWorkspaceId.isEmpty() && !m_workspaces.isEmpty()) {
                m_activeWorkspaceId =
                    m_workspaces.first().toMap().value(QStringLiteral("id")).toString();
            }
            Q_EMIT workspacesChanged();
            Q_EMIT activeWorkspaceChanged();
            refreshSkillStatus();
        });
}

void AppController::refreshThreads() {
    QJsonObject params;
    params.insert(QStringLiteral("include_archived"), false);
    m_client->call(
        QStringLiteral("thread.list"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            const QJsonObject obj = result.toObject();
            m_threads = jsonArrayToList(obj.value(QStringLiteral("threads")));
            if (m_activeThreadId.isEmpty() && !m_threads.isEmpty()) {
                const QString firstId =
                    m_threads.first().toMap().value(QStringLiteral("id")).toString();
                Q_EMIT threadsChanged();
                if (!firstId.isEmpty()) {
                    selectThread(firstId);
                }
                return;
            }
            Q_EMIT threadsChanged();
            Q_EMIT activeThreadIdChanged();
            Q_EMIT activeWorkspaceChanged();
        });
}

void AppController::refreshApprovals() {
    m_client->call(
        QStringLiteral("approval.list"), QJsonObject(),
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            m_approvals = jsonArrayToList(result.toObject().value(QStringLiteral("pending")));
            Q_EMIT approvalsChanged();
        });
}

void AppController::refreshSubscription() {
    QJsonObject params;
    m_client->call(QStringLiteral("events.subscribe"), params,
                   [this](const QJsonValue &, const IpcError &error) {
                       if (!error.ok()) {
                           setError(error);
                       }
                   });
}

void AppController::setActiveThreadId(const QString &threadId) {
    selectThread(threadId);
}

void AppController::selectThread(const QString &threadId) {
    if (threadId.isEmpty() || threadId == m_activeThreadId) {
        return;
    }
    m_activeThreadId = threadId;
    Q_EMIT activeThreadIdChanged();
    Q_EMIT timelineChanged();
    Q_EMIT activeWorkspaceChanged();
    m_diffText.clear();
    m_diffSummary.clear();
    Q_EMIT diffChanged();
    if (m_connected) {
        replayThread(threadId);
        refreshDiff();
        refreshApprovals();
    }
}

void AppController::replayThread(const QString &threadId) {
    if (threadId.isEmpty()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("thread_id"), threadId);
    params.insert(QStringLiteral("after_seq"), 0);
    params.insert(QStringLiteral("limit"), kReplayLimit);
    m_client->call(
        QStringLiteral("events.replay"), params,
        [this, threadId](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                return;
            }
            const QJsonArray events = result.toObject().value(QStringLiteral("events")).toArray();
            if (events.isEmpty()) {
                return;
            }
            QVariantList replayed;
            for (const QJsonValue &eventValue : events) {
                const QJsonObject record = eventValue.toObject();
                const QString kind = record.value(QStringLiteral("kind")).toString();
                const QString turnId = record.value(QStringLiteral("turn_id")).toString();
                const QJsonObject payload = record.value(QStringLiteral("payload")).toObject();
                if (kind == QLatin1String("turn.delta")) {
                    const QString delta = payload.value(QStringLiteral("text")).toString();
                    const bool isThought = payload.value(QStringLiteral("thought")).toBool();
                    if (delta.isEmpty()) {
                        continue;
                    }
                    const QString id = QStringLiteral("stream_") + turnId;
                    int idx = findTimelineIndex(replayed, id);
                    if (idx < 0) {
                        QVariantMap msg;
                        msg.insert(QStringLiteral("id"), id);
                        msg.insert(QStringLiteral("kind"), QStringLiteral("assistant"));
                        msg.insert(QStringLiteral("text"), QString());
                        msg.insert(QStringLiteral("thought"), QString());
                        msg.insert(QStringLiteral("streaming"), false);
                        msg.insert(QStringLiteral("time"), QString());
                        replayed.append(msg);
                        idx = replayed.size() - 1;
                    }
                    QVariantMap msg = replayed.at(idx).toMap();
                    if (isThought) {
                        msg.insert(QStringLiteral("thought"),
                                   msg.value(QStringLiteral("thought")).toString() + delta);
                    } else {
                        msg.insert(QStringLiteral("text"),
                                   msg.value(QStringLiteral("text")).toString() + delta);
                    }
                    replayed[idx] = msg;
                } else if (kind == QLatin1String("tool.update")) {
                    const QString toolId = payload.value(QStringLiteral("tool_call_id")).toString();
                    if (toolId.isEmpty()) {
                        continue;
                    }
                    const QString id = QStringLiteral("tool_") + toolId;
                    QVariantMap tool;
                    tool.insert(QStringLiteral("id"), id);
                    tool.insert(QStringLiteral("kind"), QStringLiteral("tool"));
                    tool.insert(QStringLiteral("tool_call_id"), toolId);
                    tool.insert(QStringLiteral("title"), payload.value(QStringLiteral("title")).toString());
                    tool.insert(QStringLiteral("tool_kind"), payload.value(QStringLiteral("kind")).toString());
                    tool.insert(QStringLiteral("status"), payload.value(QStringLiteral("status")).toString());
                    tool.insert(QStringLiteral("time"), QString());
                    const int idx = findTimelineIndex(replayed, id);
                    if (idx >= 0) {
                        replayed[idx] = tool;
                    } else {
                        replayed.append(tool);
                    }
                } else if (kind == QLatin1String("user_message")) {
                    const QString text = payload.value(QStringLiteral("text")).toString();
                    if (text.isEmpty()) {
                        continue;
                    }
                    const QString id = QStringLiteral("user_") + turnId;
                    if (findTimelineIndex(replayed, id) < 0) {
                        QVariantMap msg;
                        msg.insert(QStringLiteral("id"), id);
                        msg.insert(QStringLiteral("kind"), QStringLiteral("user"));
                        msg.insert(QStringLiteral("text"), text);
                        msg.insert(QStringLiteral("time"), QString());
                        replayed.append(msg);
                    }
                }
            }
            if (!replayed.isEmpty()) {
                m_timelineByThread.insert(threadId, replayed);
                if (threadId == m_activeThreadId) {
                    Q_EMIT timelineChanged();
                }
            }
        });
}

int AppController::findTimelineIndex(const QVariantList &list, const QString &id) const {
    for (int i = 0; i < list.size(); ++i) {
        if (list.at(i).toMap().value(QStringLiteral("id")).toString() == id) {
            return i;
        }
    }
    return -1;
}

void AppController::createThread(const QString &title) {
    createThreadWithOptions(title, QStringLiteral("claude"), false, QString());
}

void AppController::createThreadWithOptions(const QString &title,
                                            const QString &driverId,
                                            bool worktreeEnabled,
                                            const QString &branch) {
    if (!m_connected) {
        setErrorText(tr("Not connected to the local daemon."));
        return;
    }
    QString trimmed = title.trimmed();
    if (trimmed.isEmpty()) {
        trimmed = tr("New Thread");
    }
    QString driver = driverId.trimmed();
    if (driver.isEmpty()) {
        driver = QStringLiteral("claude");
    }
    QJsonObject params;
    params.insert(QStringLiteral("title"), trimmed);
    if (!m_activeWorkspaceId.isEmpty()) {
        params.insert(QStringLiteral("project_id"), m_activeWorkspaceId);
    } else if (!activeWorkspacePath().isEmpty()) {
        params.insert(QStringLiteral("workspace_path"), activeWorkspacePath());
    }
    params.insert(QStringLiteral("driver_id"), driver);
    if (worktreeEnabled) {
        params.insert(QStringLiteral("worktree_enabled"), true);
        const QString branchName = branch.trimmed();
        if (!branchName.isEmpty()) {
            params.insert(QStringLiteral("branch"), branchName);
        }
    }
    m_client->call(
        QStringLiteral("thread.create"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            const QString createdId =
                result.toObject().value(QStringLiteral("id")).toString();
            refreshThreads();
            refreshWorktrees();
            if (!createdId.isEmpty()) {
                selectThread(createdId);
            }
        });
}

void AppController::addWorkspace(const QString &path) {
    const QString trimmed = path.trimmed();
    if (trimmed.isEmpty()) {
        return;
    }
    if (!m_connected) {
        setErrorText(tr("Not connected to the local daemon."));
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("name"), QFileInfo(trimmed).fileName());
    params.insert(QStringLiteral("root_path"), trimmed);
    m_client->call(
        QStringLiteral("workspace.add"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            const QString id = result.toObject().value(QStringLiteral("id")).toString();
            if (!id.isEmpty()) {
                m_activeWorkspaceId = id;
                Q_EMIT activeWorkspaceChanged();
            }
            refreshWorkspaces();
        });
}

void AppController::selectWorkspace(const QString &workspaceId) {
    if (workspaceId.isEmpty() || workspaceId == m_activeWorkspaceId) {
        return;
    }
    m_activeWorkspaceId = workspaceId;
    Q_EMIT activeWorkspaceChanged();
    refreshSkillStatus();
    m_diffText.clear();
    m_diffSummary.clear();
    Q_EMIT diffChanged();
    if (m_connected) {
        refreshWorktrees();
        refreshDiff();
    }
}

void AppController::refreshWorktrees() {
    if (!m_connected) {
        return;
    }
    QJsonObject params;
    const QString workspacePath = activeWorkspacePath();
    if (!m_activeWorkspaceId.isEmpty()) {
        params.insert(QStringLiteral("workspace_id"), m_activeWorkspaceId);
    }
    if (!workspacePath.isEmpty()) {
        params.insert(QStringLiteral("repo_path"), workspacePath);
    }
    if (params.isEmpty()) {
        m_worktrees.clear();
        m_worktreeRepoPath.clear();
        m_worktreeCurrentBranch.clear();
        m_worktreeError.clear();
        Q_EMIT worktreesChanged();
        return;
    }
    m_client->call(
        QStringLiteral("worktree.list"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                if (error.errorCode == QLatin1String("ERR_WORKTREE_GIT")) {
                    m_worktreeError = tr("The active workspace is not a git repository.");
                } else {
                    m_worktreeError = error.errorCode.isEmpty()
                                          ? tr("Failed to load worktrees.")
                                          : error.errorCode + QStringLiteral(": ") + error.message;
                }
                m_worktrees.clear();
                m_worktreeRepoPath = activeWorkspacePath();
                m_worktreeCurrentBranch.clear();
                Q_EMIT worktreesChanged();
                return;
            }
            const QJsonObject obj = result.toObject();
            m_worktrees = jsonArrayToList(obj.value(QStringLiteral("worktrees")));
            m_worktreeRepoPath = obj.value(QStringLiteral("repo_path")).toString();
            if (m_worktreeRepoPath.isEmpty()) {
                m_worktreeRepoPath = activeWorkspacePath();
            }
            m_worktreeCurrentBranch = obj.value(QStringLiteral("current_branch")).toString();
            m_worktreeError.clear();
            Q_EMIT worktreesChanged();
        });
}

void AppController::mergeWorktree(const QString &threadId) {
    if (!m_connected || threadId.isEmpty() || !m_worktreeBusyKey.isEmpty()) {
        return;
    }
    m_worktreeBusyKey = QStringLiteral("merge:") + threadId;
    m_worktreeError.clear();
    m_worktreeNotice.clear();
    Q_EMIT worktreesChanged();
    QJsonObject params;
    params.insert(QStringLiteral("thread_id"), threadId);
    m_client->call(
        QStringLiteral("worktree.merge"), params,
        [this, threadId](const QJsonValue &result, const IpcError &error) {
            if (threadId == m_worktreeBusyKey.mid(6)) {
                m_worktreeBusyKey.clear();
            }
            if (!error.ok()) {
                m_worktreeError = error.errorCode.isEmpty()
                                      ? tr("Merge failed.")
                                      : error.errorCode + QStringLiteral(": ") + error.message;
                refreshWorktrees();
                Q_EMIT worktreesChanged();
                return;
            }
            const QJsonObject obj = result.toObject();
            m_worktreeNotice = tr("Merged %1 into %2")
                                   .arg(obj.value(QStringLiteral("branch")).toString(),
                                        obj.value(QStringLiteral("target_branch")).toString());
            refreshWorktrees();
            refreshThreads();
            refreshDiff();
            Q_EMIT worktreesChanged();
        });
}

void AppController::removeWorktree(const QString &threadId, bool force) {
    if (!m_connected || threadId.isEmpty() || !m_worktreeBusyKey.isEmpty()) {
        return;
    }
    m_worktreeBusyKey = QStringLiteral("remove:") + threadId;
    m_worktreeError.clear();
    m_worktreeNotice.clear();
    Q_EMIT worktreesChanged();
    QJsonObject params;
    params.insert(QStringLiteral("thread_id"), threadId);
    params.insert(QStringLiteral("force"), force);
    m_client->call(
        QStringLiteral("worktree.remove"), params,
        [this, threadId, force](const QJsonValue &, const IpcError &error) {
            if (threadId == m_worktreeBusyKey.mid(7)) {
                m_worktreeBusyKey.clear();
            }
            if (!error.ok()) {
                if (!force && (error.errorCode == QLatin1String("ERR_CONFLICT") ||
                               error.errorCode == QLatin1String("ERR_WORKTREE_CONFLICT"))) {
                    m_worktreeError = tr("The worktree has uncommitted changes. Remove it with force to discard them.");
                } else {
                    m_worktreeError = error.errorCode.isEmpty()
                                          ? tr("Remove failed.")
                                          : error.errorCode + QStringLiteral(": ") + error.message;
                }
                refreshWorktrees();
                Q_EMIT worktreesChanged();
                return;
            }
            m_worktreeNotice = tr("Worktree removed.");
            refreshWorktrees();
            refreshThreads();
            Q_EMIT worktreesChanged();
        });
}

void AppController::clearWorktreeMessages() {
    if (m_worktreeError.isEmpty() && m_worktreeNotice.isEmpty()) {
        return;
    }
    m_worktreeError.clear();
    m_worktreeNotice.clear();
    Q_EMIT worktreesChanged();
}

void AppController::refreshDrivers() {
    if (!m_connected) {
        return;
    }
    QJsonObject params;
    const QString workspacePath = activeWorkspacePath();
    if (!workspacePath.isEmpty()) {
        params.insert(QStringLiteral("workspace_path"), workspacePath);
    }
    m_client->call(
        QStringLiteral("driver.list"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            m_drivers = jsonArrayToList(result.toObject().value(QStringLiteral("drivers")));
            Q_EMIT driversChanged();
        });
}

void AppController::issueLease(const QString &threadId, const QString &scope, int ttlSeconds) {
    if (!m_connected) {
        setErrorText(tr("Not connected to the local daemon."));
        return;
    }
    QString normalizedScope = scope == QLatin1String("write") ? QStringLiteral("write")
                                                              : QStringLiteral("read");
    ttlSeconds = qBound(30, ttlSeconds <= 0 ? 900 : ttlSeconds, 86400);
    QJsonObject params;
    params.insert(QStringLiteral("thread_id"), threadId.trimmed());
    params.insert(QStringLiteral("scope"), normalizedScope);
    params.insert(QStringLiteral("ttl_seconds"), ttlSeconds);
    m_client->call(
        QStringLiteral("token.issue"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            const QJsonObject obj = result.toObject();
            const QString token = obj.value(QStringLiteral("token")).toString();
            if (token.isEmpty()) {
                return;
            }
            const QString leaseId = QUuid::createUuid().toString(QUuid::WithoutBraces);
            m_leaseTokens.insert(leaseId, token);
            QVariantMap lease;
            lease.insert(QStringLiteral("id"), leaseId);
            lease.insert(QStringLiteral("token_masked"),
                         token.left(4) + QStringLiteral("…") + token.right(4));
            lease.insert(QStringLiteral("thread_id"),
                         obj.value(QStringLiteral("thread_id")).toString());
            lease.insert(QStringLiteral("scope"),
                         obj.value(QStringLiteral("scope")).toString());
            const QString issued = obj.value(QStringLiteral("issued_at")).toString();
            const QString expires = obj.value(QStringLiteral("expires_at")).toString();
            QDateTime issuedAt = QDateTime::fromString(issued, Qt::ISODateWithMs);
            if (!issuedAt.isValid()) {
                issuedAt = QDateTime::fromString(issued, Qt::ISODate);
            }
            QDateTime expiresAt = QDateTime::fromString(expires, Qt::ISODateWithMs);
            if (!expiresAt.isValid()) {
                expiresAt = QDateTime::fromString(expires, Qt::ISODate);
            }
            lease.insert(QStringLiteral("issued_ms"),
                         issuedAt.isValid() ? issuedAt.toMSecsSinceEpoch()
                                            : QDateTime::currentMSecsSinceEpoch());
            lease.insert(QStringLiteral("expires_ms"),
                         expiresAt.isValid() ? expiresAt.toMSecsSinceEpoch() : 0);
            m_leases.prepend(lease);
            Q_EMIT leasesChanged();
        });
}

void AppController::revokeLease(const QString &leaseId) {
    if (!m_connected || leaseId.isEmpty() || !m_leaseTokens.contains(leaseId)) {
        return;
    }
    const QString token = m_leaseTokens.value(leaseId);
    QJsonObject params;
    params.insert(QStringLiteral("token"), token);
    m_client->call(
        QStringLiteral("token.revoke"), params,
        [this, leaseId](const QJsonValue &, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            m_leaseTokens.remove(leaseId);
            for (int i = 0; i < m_leases.size(); ++i) {
                if (m_leases.at(i).toMap().value(QStringLiteral("id")).toString() == leaseId) {
                    m_leases.removeAt(i);
                    break;
                }
            }
            Q_EMIT leasesChanged();
        });
}

void AppController::sendPrompt(const QString &prompt) {
    const QString trimmed = prompt.trimmed();
    if (trimmed.isEmpty()) {
        return;
    }
    if (!m_connected) {
        setErrorText(tr("Not connected to the local daemon."));
        return;
    }
    if (m_activeThreadId.isEmpty()) {
        setErrorText(tr("Select or create a thread first."));
        return;
    }
    const QString threadId = m_activeThreadId;
    QVariantList &list = m_timelineByThread[threadId];
    QVariantMap userMsg;
    userMsg.insert(QStringLiteral("id"),
                   QStringLiteral("user_") + QUuid::createUuid().toString(QUuid::WithoutBraces));
    userMsg.insert(QStringLiteral("kind"), QStringLiteral("user"));
    userMsg.insert(QStringLiteral("text"), trimmed);
    userMsg.insert(QStringLiteral("time"), displayTimeNow());
    list.append(userMsg);
    if (threadId == m_activeThreadId) {
        Q_EMIT timelineChanged();
    }
    QJsonObject params;
    params.insert(QStringLiteral("thread_id"), threadId);
    params.insert(QStringLiteral("prompt"), trimmed);
    m_client->call(
        QStringLiteral("turn.start"), params,
        [this, threadId](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                updateThreadStatus(threadId, QStringLiteral("idle"));
                return;
            }
            const QJsonObject obj = result.toObject();
            const QString turnId = obj.value(QStringLiteral("turn_id")).toString();
            if (!turnId.isEmpty()) {
                m_activeTurns.insert(threadId, turnId);
            }
            updateThreadStatus(threadId, QStringLiteral("running"));
        });
}

void AppController::cancelTurn() {
    if (m_activeThreadId.isEmpty() || !m_connected) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("thread_id"), m_activeThreadId);
    const QString threadId = m_activeThreadId;
    m_client->call(
        QStringLiteral("turn.cancel"), params,
        [this, threadId](const QJsonValue &, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            updateThreadStatus(threadId, QStringLiteral("idle"));
        });
}

void AppController::resolveApproval(const QString &approvalId, bool allow) {
    if (approvalId.isEmpty() || !m_connected) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("approval_id"), approvalId);
    params.insert(QStringLiteral("allow"), allow);
    params.insert(QStringLiteral("actor"), QStringLiteral("linux-desktop"));
    params.insert(QStringLiteral("reason"), allow ? QStringLiteral("approved in desktop UI")
                                                  : QStringLiteral("denied in desktop UI"));
    m_client->call(
        QStringLiteral("approval.resolve"), params,
        [this, approvalId](const QJsonValue &, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            for (int i = 0; i < m_approvals.size(); ++i) {
                if (m_approvals.at(i).toMap().value(QStringLiteral("id")).toString() == approvalId) {
                    m_approvals.removeAt(i);
                    break;
                }
            }
            Q_EMIT approvalsChanged();
        });
}

void AppController::refreshDiff() {
    if (!m_connected || m_activeThreadId.isEmpty()) {
        if (!m_diffText.isEmpty() || !m_diffSummary.isEmpty()) {
            m_diffText.clear();
            m_diffSummary.clear();
            m_diffAdded = 0;
            m_diffRemoved = 0;
            Q_EMIT diffChanged();
        }
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("thread_id"), m_activeThreadId);
    const QString threadId = m_activeThreadId;
    m_client->call(
        QStringLiteral("git.diff"), params,
        [this, threadId](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            if (threadId != m_activeThreadId) {
                return;
            }
            const QJsonObject obj = result.toObject();
            m_diffText = obj.value(QStringLiteral("patch")).toString();
            m_diffAdded = obj.value(QStringLiteral("added")).toInt(0);
            m_diffRemoved = obj.value(QStringLiteral("removed")).toInt(0);
            m_diffSummary = tr("%1 added · %2 removed").arg(m_diffAdded).arg(m_diffRemoved);
            Q_EMIT diffChanged();
        });
}

void AppController::refreshSkillStatus() {
    if (!m_connected) {
        return;
    }
    const QString workspacePath = currentSkillWorkspacePath();
    if (workspacePath.isEmpty()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("workspace_path"), workspacePath);
    m_client->call(
        QStringLiteral("skill.status"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                return;
            }
            m_skillStatus = result.toObject().toVariantMap();
            Q_EMIT skillStatusChanged();
        });
}

void AppController::lockSkills() {
    if (!m_connected) {
        return;
    }
    const QString workspacePath = currentSkillWorkspacePath();
    QJsonObject params;
    params.insert(QStringLiteral("workspace_path"), workspacePath);
    m_client->call(
        QStringLiteral("skill.lock"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                refreshSkillStatus();
                return;
            }
            const QJsonValue status = result.toObject().value(QStringLiteral("status"));
            if (status.isObject()) {
                m_skillStatus = status.toObject().toVariantMap();
                Q_EMIT skillStatusChanged();
            } else {
                refreshSkillStatus();
            }
        });
}

void AppController::verifySkills() {
    if (!m_connected) {
        return;
    }
    const QString workspacePath = currentSkillWorkspacePath();
    QJsonObject params;
    params.insert(QStringLiteral("workspace_path"), workspacePath);
    m_client->call(
        QStringLiteral("skill.verify"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                setError(error);
                refreshSkillStatus();
                return;
            }
            const QJsonObject status = result.toObject();
            m_skillStatus = status.toVariantMap();
            Q_EMIT skillStatusChanged();
        });
}

bool AppController::updateStateIsBusy() const {
    const QString state = m_updateStatus.value(QStringLiteral("state")).toString();
    return state == QLatin1String("checking") || state == QLatin1String("downloading")
           || state == QLatin1String("installing");
}

bool AppController::updateBusy() const {
    return m_updateRpcPending || updateStateIsBusy();
}

QString AppController::localizeUpdateError(const QString &code, const QString &fallback) const {
    if (code == QLatin1String("ERR_UPDATE_CHECK_FAILED")) {
        return tr("Failed to check for updates.");
    }
    if (code == QLatin1String("ERR_UPDATE_NO_ASSET")) {
        return tr("No installer package matches this system.");
    }
    if (code == QLatin1String("ERR_UPDATE_NO_CHECKSUM")) {
        return tr("The release checksum file is missing or invalid.");
    }
    if (code == QLatin1String("ERR_UPDATE_NOT_CHECKED")) {
        return tr("Check for updates before downloading.");
    }
    if (code == QLatin1String("ERR_UPDATE_NOT_AVAILABLE")) {
        return tr("No update is available.");
    }
    if (code == QLatin1String("ERR_UPDATE_DOWNLOAD_FAILED")) {
        return tr("Failed to download the update.");
    }
    if (code == QLatin1String("ERR_UPDATE_CHECKSUM_MISMATCH")) {
        return tr("The downloaded file failed checksum verification.");
    }
    if (code == QLatin1String("ERR_UPDATE_BUSY")) {
        return tr("Another update operation is already in progress.");
    }
    if (code == QLatin1String("ERR_UPDATE_NOT_STAGED")) {
        return tr("No verified update package is staged.");
    }
    if (code == QLatin1String("ERR_UPDATE_UNSUPPORTED")) {
        return tr("Updates are not supported on this system.");
    }
    if (code == QLatin1String("ERR_UPDATE_INSTALL_FAILED")) {
        return tr("Failed to open the installer.");
    }
    if (code == QLatin1String("ERR_CANCELLED")) {
        return tr("The request was cancelled.");
    }
    if (!fallback.isEmpty()) {
        return fallback;
    }
    return code;
}

QString AppController::updateErrorText() const {
    // Local action errors take priority over the daemon's last status error,
    // matching the Windows client so a fresh RPC failure is never hidden.
    if (!m_updateActionErrorCode.isEmpty()) {
        return localizeUpdateError(m_updateActionErrorCode, m_updateActionErrorMessage);
    }
    if (!m_updateActionErrorMessage.isEmpty()) {
        return localizeUpdateError(QString(), m_updateActionErrorMessage);
    }
    const QVariantMap statusError =
        m_updateStatus.value(QStringLiteral("error")).toMap();
    const QString statusCode = statusError.value(QStringLiteral("code")).toString();
    if (!statusCode.isEmpty()) {
        return localizeUpdateError(statusCode, statusError.value(QStringLiteral("message")).toString());
    }
    return QString();
}

QString AppController::updateAssetErrorText() const {
    const QVariantMap check = m_updateStatus.value(QStringLiteral("check")).toMap();
    const QVariantMap assetError = check.value(QStringLiteral("asset_error")).toMap();
    const QString code = assetError.value(QStringLiteral("code")).toString();
    const QString message = assetError.value(QStringLiteral("message")).toString();
    if (code.isEmpty() && message.isEmpty()) {
        return QString();
    }
    return localizeUpdateError(code, message);
}

void AppController::applyUpdateStatus(const QJsonObject &status, bool clearActionError) {
    m_updateStatus = normalizeUpdateStatus(status);
    if (clearActionError) {
        clearUpdateActionError();
    }
    updateUpdatePollTimer();
    Q_EMIT updateStatusChanged();
}

void AppController::updateUpdatePollTimer() {
    if (!m_updatePollTimer) {
        return;
    }
    const bool downloading =
        m_updateStatus.value(QStringLiteral("state")).toString() == QLatin1String("downloading");
    if (m_connected && downloading && !m_shuttingDown) {
        if (!m_updatePollTimer->isActive()) {
            m_updatePollTimer->start();
        }
    } else if (m_updatePollTimer->isActive()) {
        m_updatePollTimer->stop();
    }
}

void AppController::handleUpdateRpcError(const IpcError &error) {
    if (!m_connected || m_shuttingDown) {
        return;
    }
    m_updateActionErrorCode = error.errorCode.isEmpty()
                                  ? QStringLiteral("ERR_RPC_%1").arg(error.code)
                                  : error.errorCode;
    m_updateActionErrorMessage = error.message;
    ++m_updateActionErrorGeneration;
}

void AppController::clearUpdateActionError() {
    m_updateActionErrorCode.clear();
    m_updateActionErrorMessage.clear();
}

void AppController::refreshUpdateStatus() {
    fetchUpdateStatus(true);
}

void AppController::fetchUpdateStatus(bool clearActionError) {
    if (!m_connected || m_updateStatusInFlight) {
        return;
    }
    m_updateStatusInFlight = true;
    const int errorGeneration = m_updateActionErrorGeneration;
    m_client->call(
        QStringLiteral("update.status"), QJsonObject(),
        [this, clearActionError, errorGeneration](const QJsonValue &result, const IpcError &error) {
            m_updateStatusInFlight = false;
            if (!error.ok()) {
                // Status-refresh failures are separate from explicit action
                // errors; a later clean status or action will refresh the UI.
                Q_EMIT updateStatusChanged();
                return;
            }
            // Do not let a status response that was in flight before a fresh
            // action error clear that error.
            const bool canClear = clearActionError
                                  && errorGeneration == m_updateActionErrorGeneration;
            applyUpdateStatus(result.toObject(), canClear);
        });
}

void AppController::checkForUpdate() {
    if (!m_connected || m_updateRpcPending || updateStateIsBusy()) {
        return;
    }
    clearUpdateActionError();
    m_updateRpcPending = true;
    Q_EMIT updateStatusChanged();
    m_client->call(
        QStringLiteral("update.check"), QJsonObject(),
        [this](const QJsonValue &, const IpcError &error) {
            m_updateRpcPending = false;
            if (!error.ok()) {
                if (m_connected && !m_shuttingDown) {
                    handleUpdateRpcError(error);
                    Q_EMIT updateStatusChanged();
                    fetchUpdateStatus(false);
                } else {
                    Q_EMIT updateStatusChanged();
                }
                return;
            }
            clearUpdateActionError();
            Q_EMIT updateStatusChanged();
            refreshUpdateStatus();
        });
}

void AppController::downloadUpdate() {
    if (!m_connected || m_updateRpcPending || updateStateIsBusy()) {
        return;
    }
    const QVariantMap check = m_updateStatus.value(QStringLiteral("check")).toMap();
    if (!check.value(QStringLiteral("update_available")).toBool()) {
        return;
    }
    if (check.value(QStringLiteral("asset")).toMap().value(QStringLiteral("name")).toString().isEmpty()) {
        return;
    }
    clearUpdateActionError();
    m_updateRpcPending = true;
    Q_EMIT updateStatusChanged();
    m_client->call(
        QStringLiteral("update.download"), QJsonObject(),
        [this](const QJsonValue &result, const IpcError &error) {
            m_updateRpcPending = false;
            if (!error.ok()) {
                if (m_connected && !m_shuttingDown) {
                    handleUpdateRpcError(error);
                    Q_EMIT updateStatusChanged();
                    fetchUpdateStatus(false);
                } else {
                    Q_EMIT updateStatusChanged();
                }
                return;
            }
            clearUpdateActionError();
            applyUpdateStatus(result.toObject());
        });
}

void AppController::cancelUpdate() {
    if (!m_connected || m_updateRpcPending) {
        return;
    }
    if (m_updateStatus.value(QStringLiteral("state")).toString() != QLatin1String("downloading")) {
        return;
    }
    clearUpdateActionError();
    m_updateRpcPending = true;
    Q_EMIT updateStatusChanged();
    m_client->call(
        QStringLiteral("update.cancel"), QJsonObject(),
        [this](const QJsonValue &result, const IpcError &error) {
            m_updateRpcPending = false;
            if (!error.ok()) {
                if (m_connected && !m_shuttingDown) {
                    handleUpdateRpcError(error);
                    Q_EMIT updateStatusChanged();
                    fetchUpdateStatus(false);
                } else {
                    Q_EMIT updateStatusChanged();
                }
                return;
            }
            clearUpdateActionError();
            applyUpdateStatus(result.toObject());
        });
}

void AppController::installUpdate() {
    if (!m_connected || m_updateRpcPending || updateStateIsBusy()) {
        return;
    }
    const QVariantMap staged = m_updateStatus.value(QStringLiteral("staged")).toMap();
    if (!staged.value(QStringLiteral("verified")).toBool()) {
        return;
    }
    clearUpdateActionError();
    m_updateRpcPending = true;
    Q_EMIT updateStatusChanged();
    m_client->call(
        QStringLiteral("update.install"), QJsonObject(),
        [this](const QJsonValue &, const IpcError &error) {
            m_updateRpcPending = false;
            if (!error.ok()) {
                if (m_connected && !m_shuttingDown) {
                    handleUpdateRpcError(error);
                    Q_EMIT updateStatusChanged();
                    fetchUpdateStatus(false);
                } else {
                    Q_EMIT updateStatusChanged();
                }
                return;
            }
            clearUpdateActionError();
            Q_EMIT updateStatusChanged();
            refreshUpdateStatus();
        });
}

void AppController::setThemeMode(const QString &mode) {
    if (mode != QLatin1String("light") && mode != QLatin1String("dark")) {
        return;
    }
    if (m_themeMode == mode) {
        return;
    }
    m_themeMode = mode;
    applyThemeMode();
    QSettings settings(QStringLiteral("OneAgent"), QStringLiteral("OneAgentLinux"));
    settings.setValue(QStringLiteral("ui/theme"), m_themeMode);
    Q_EMIT themeModeChanged();
    if (OA_DIAG_ENABLED) {
        QJsonObject extra;
        extra.insert(QStringLiteral("theme"), m_themeMode);
        Diagnostics::instance()->recordEvent(QStringLiteral("linux.app"),
                                             QStringLiteral("theme.change"),
                                             Diagnostics::instance()->newTraceId(), 0, 0, 0,
                                             QString(), extra);
    }
}

void AppController::setLanguage(const QString &languageCode) {
    const QString normalized = (languageCode == QLatin1String("zh_CN") || languageCode == QLatin1String("zh-CN"))
                                   ? QStringLiteral("zh_CN")
                                   : QStringLiteral("en_US");
    if (normalized == m_language) {
        return;
    }
    m_language = normalized;
    applyLanguage();
    QSettings settings(QStringLiteral("OneAgent"), QStringLiteral("OneAgentLinux"));
    settings.setValue(QStringLiteral("ui/language"), m_language);
    if (!m_diffSummary.isEmpty() || !m_diffText.isEmpty()) {
        m_diffSummary = tr("%1 added · %2 removed").arg(m_diffAdded).arg(m_diffRemoved);
        Q_EMIT diffChanged();
    }
    if (!m_errorBanner.isEmpty()) {
        m_errorBanner.clear();
        Q_EMIT errorBannerChanged();
    }
    if (!m_worktreeError.isEmpty() || !m_worktreeNotice.isEmpty()) {
        m_worktreeError.clear();
        m_worktreeNotice.clear();
        Q_EMIT worktreesChanged();
    }
    Q_EMIT languageChanged();
    Q_EMIT updateStatusChanged();
    Q_EMIT statusMessageChanged();
    Q_EMIT activeThreadIdChanged();
}

void AppController::setDebugEnabled(bool enabled) {
    if (m_debugEnabled == enabled) {
        return;
    }
    m_debugEnabled = enabled;
    Diagnostics::instance()->configure(enabled, dataDir());
    QSettings settings(QStringLiteral("OneAgent"), QStringLiteral("OneAgentLinux"));
    settings.setValue(QStringLiteral("ui/debug"), enabled);
    if (enabled) {
        m_memoryTimer->start();
        Diagnostics::instance()->recordMemorySample(m_launcher ? m_launcher->pid() : 0);
    } else {
        m_memoryTimer->stop();
    }
    Q_EMIT debugEnabledChanged();
    Q_EMIT diagnosticsPathChanged();
}

void AppController::toggleTerminal() {
    setTerminalVisible(!m_terminalVisible);
}

void AppController::setTerminalVisible(bool visible) {
    if (m_terminalVisible == visible) {
        return;
    }
    m_terminalVisible = visible;
    Q_EMIT terminalVisibleChanged();
    Q_EMIT terminalVisibilityRequested(visible);
}

void AppController::clearError() {
    setErrorText(QString());
}

void AppController::minimizeWindow() {
    Q_EMIT windowMinimizeRequested();
}

void AppController::toggleMaximizeWindow() {
    Q_EMIT windowMaximizeToggleRequested();
}

void AppController::closeWindow() {
    Q_EMIT windowCloseRequested();
}

void AppController::startWindowMove() {
    Q_EMIT windowMoveRequested();
}

void AppController::startWindowResize(int edges) {
    Q_EMIT windowResizeRequested(edges);
}

void AppController::setWindowMaximized(bool maximized) {
    if (m_windowMaximized == maximized) {
        return;
    }
    m_windowMaximized = maximized;
    Q_EMIT windowMaximizedChanged();
}

void AppController::setActiveSection(const QString &section) {
    if (section != QLatin1String("workbench") && section != QLatin1String("approvals")
        && section != QLatin1String("worktrees") && section != QLatin1String("settings")) {
        return;
    }
    if (m_activeSection == section) {
        return;
    }
    m_activeSection = section;
    Q_EMIT activeSectionChanged();
}

QString AppController::terminalWorkingDirectory() const {
    const QString path = currentSkillWorkspacePath();
    return path.isEmpty() ? QDir::homePath() : path;
}

void AppController::updateThreadStatus(const QString &threadId, const QString &status) {
    if (threadId.isEmpty()) {
        return;
    }
    bool changed = false;
    for (int i = 0; i < m_threads.size(); ++i) {
        QVariantMap thread = m_threads.at(i).toMap();
        if (thread.value(QStringLiteral("id")).toString() == threadId) {
            if (thread.value(QStringLiteral("status")).toString() != status) {
                thread.insert(QStringLiteral("status"), status);
                m_threads[i] = thread;
                changed = true;
            }
            break;
        }
    }
    if (changed) {
        Q_EMIT threadsChanged();
    }
}

void AppController::appendDelta(const QString &threadId,
                                const QString &turnId,
                                const QString &text,
                                bool thought) {
    if (threadId.isEmpty() || (text.isEmpty())) {
        return;
    }
    const QString id = QStringLiteral("stream_") + turnId;
    QVariantList &list = m_timelineByThread[threadId];
    int idx = findTimelineIndex(list, id);
    if (idx < 0) {
        QVariantMap msg;
        msg.insert(QStringLiteral("id"), id);
        msg.insert(QStringLiteral("kind"), QStringLiteral("assistant"));
        msg.insert(QStringLiteral("text"), QString());
        msg.insert(QStringLiteral("thought"), QString());
        msg.insert(QStringLiteral("streaming"), true);
        msg.insert(QStringLiteral("time"), displayTimeNow());
        list.append(msg);
        idx = list.size() - 1;
    }
    QVariantMap msg = list.at(idx).toMap();
    const QString key = thought ? QStringLiteral("thought") : QStringLiteral("text");
    msg.insert(key, msg.value(key).toString() + text);
    msg.insert(QStringLiteral("streaming"), true);
    list[idx] = msg;
    if (threadId == m_activeThreadId) {
        Q_EMIT timelineChanged();
    }
}

void AppController::appendToolUpdate(const QString &threadId,
                                     const QString &turnId,
                                     const QString &toolCallId,
                                     const QString &title,
                                     const QString &kind,
                                     const QString &status) {
    if (threadId.isEmpty() || toolCallId.isEmpty()) {
        return;
    }
    Q_UNUSED(turnId);
    const QString id = QStringLiteral("tool_") + toolCallId;
    QVariantList &list = m_timelineByThread[threadId];
    QVariantMap tool;
    tool.insert(QStringLiteral("id"), id);
    tool.insert(QStringLiteral("kind"), QStringLiteral("tool"));
    tool.insert(QStringLiteral("tool_call_id"), toolCallId);
    tool.insert(QStringLiteral("title"), title);
    tool.insert(QStringLiteral("tool_kind"), kind);
    tool.insert(QStringLiteral("status"), status);
    tool.insert(QStringLiteral("time"), displayTimeNow());
    const int idx = findTimelineIndex(list, id);
    if (idx >= 0) {
        QVariantMap existing = list.at(idx).toMap();
        if (!title.isEmpty()) {
            existing.insert(QStringLiteral("title"), title);
        }
        if (!kind.isEmpty()) {
            existing.insert(QStringLiteral("tool_kind"), kind);
        }
        existing.insert(QStringLiteral("status"), status);
        list[idx] = existing;
    } else {
        list.append(tool);
    }
    if (threadId == m_activeThreadId) {
        Q_EMIT timelineChanged();
    }
}

void AppController::onEventReceived(const QJsonObject &event) {
    const QString eventName = event.value(QStringLiteral("event")).toString();
    const QString threadId = event.value(QStringLiteral("thread_id")).toString();
    const QJsonObject data = event.value(QStringLiteral("data")).toObject();
    if (eventName == QLatin1String("turn.started")) {
        const QString tid = data.value(QStringLiteral("thread_id")).toString(threadId);
        const QString turnId = data.value(QStringLiteral("turn_id")).toString();
        if (!tid.isEmpty() && !turnId.isEmpty()) {
            m_activeTurns.insert(tid, turnId);
        }
        updateThreadStatus(tid, QStringLiteral("running"));
    } else if (eventName == QLatin1String("turn.delta")) {
        const QString tid = data.value(QStringLiteral("thread_id")).toString(threadId);
        const QString turnId = data.value(QStringLiteral("turn_id")).toString();
        const QString text = data.value(QStringLiteral("text")).toString();
        const bool isThought = data.value(QStringLiteral("thought")).toBool();
        if (!text.isEmpty()) {
            appendDelta(tid, turnId, text, isThought);
        }
    } else if (eventName == QLatin1String("tool.update")) {
        const QString tid = data.value(QStringLiteral("thread_id")).toString(threadId);
        const QString turnId = data.value(QStringLiteral("turn_id")).toString();
        const QString toolCallId = data.value(QStringLiteral("tool_call_id")).toString();
        const QString title = data.value(QStringLiteral("title")).toString();
        const QString kind = data.value(QStringLiteral("kind")).toString();
        const QString status = data.value(QStringLiteral("status")).toString();
        appendToolUpdate(tid, turnId, toolCallId, title, kind, status);
    } else if (eventName == QLatin1String("approval.created")) {
        QVariantMap approval = data.toVariantMap();
        const QString id = approval.value(QStringLiteral("id")).toString();
        const QVariant approvalThreadId = approval.value(QStringLiteral("thread_id"));
        const QString tid = approvalThreadId.userType() == QMetaType::QString
                                ? approvalThreadId.toString()
                                : threadId;
        if (!id.isEmpty()) {
            bool exists = false;
            for (int i = 0; i < m_approvals.size(); ++i) {
                if (m_approvals.at(i).toMap().value(QStringLiteral("id")).toString() == id) {
                    m_approvals[i] = approval;
                    exists = true;
                    break;
                }
            }
            if (!exists) {
                m_approvals.prepend(approval);
            }
            Q_EMIT approvalsChanged();
            updateThreadStatus(tid, QStringLiteral("approval_pending"));
        }
    } else if (eventName == QLatin1String("approval.resolved")) {
        const QString id = data.value(QStringLiteral("id")).toString();
        QString tid = data.value(QStringLiteral("thread_id")).toString(threadId);
        for (int i = 0; i < m_approvals.size(); ++i) {
            const QVariantMap approval = m_approvals.at(i).toMap();
            if (approval.value(QStringLiteral("id")).toString() == id) {
                if (tid.isEmpty()) {
                    tid = approval.value(QStringLiteral("thread_id")).toString();
                }
                m_approvals.removeAt(i);
                break;
            }
        }
        Q_EMIT approvalsChanged();
        const QString decision = data.value(QStringLiteral("decision")).toString();
        updateThreadStatus(tid, decision == QLatin1String("approved") ? QStringLiteral("running")
                                                                       : QStringLiteral("idle"));
    } else if (eventName == QLatin1String("turn.completed") ||
               eventName == QLatin1String("turn.failed")) {
        const QString tid = data.value(QStringLiteral("thread_id")).toString(threadId);
        const QString turnId = data.value(QStringLiteral("turn_id")).toString();
        const QString state = data.value(QStringLiteral("state")).toString();
        const QString errorCode = data.value(QStringLiteral("error_code")).toString();
        const QString errorMessage = data.value(QStringLiteral("error")).toString();
        if (!tid.isEmpty()) {
            m_activeTurns.remove(tid);
            QVariantList &list = m_timelineByThread[tid];
            const QString id = QStringLiteral("stream_") + turnId;
            const int idx = findTimelineIndex(list, id);
            if (idx >= 0) {
                QVariantMap msg = list.at(idx).toMap();
                msg.insert(QStringLiteral("streaming"), false);
                list[idx] = msg;
            }
            if (tid == m_activeThreadId) {
                Q_EMIT timelineChanged();
            }
            updateThreadStatus(tid, QStringLiteral("idle"));
        }
        if (!errorCode.isEmpty() && state != QLatin1String("completed") &&
            state != QLatin1String("cancelled_by_user")) {
            setErrorText(errorMessage.isEmpty()
                             ? errorCode
                             : (errorCode + QStringLiteral(": ") + errorMessage));
        }
        refreshApprovals();
        if (tid.isEmpty() || tid == m_activeThreadId) {
            refreshDiff();
        }
    } else if (eventName == QLatin1String("thread.updated")) {
        refreshThreads();
    } else if (eventName == QLatin1String("update.state")) {
        applyUpdateStatus(data);
    }
}
