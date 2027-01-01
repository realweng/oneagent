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
constexpr int kReplayLimit = 500;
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
            setStatus(tr("Daemon offline"));
            scheduleReconnect(kReconnectDelayMs);
        }
    });
    connect(m_memoryTimer, &QTimer::timeout, this, [this]() {
        if (m_debugEnabled) {
            Diagnostics::instance()->recordMemorySample(m_launcher ? m_launcher->pid() : 0);
        }
    });
}

AppController::~AppController() {
    m_shuttingDown = true;
    if (m_reconnectTimer) {
        m_reconnectTimer->stop();
    }
    if (m_memoryTimer) {
        m_memoryTimer->stop();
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

void AppController::setStatus(const QString &text) {
    if (m_statusMessage == text) {
        return;
    }
    m_statusMessage = text;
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
    setStatus(tr("Connecting to daemon…"));
    QString error;
    if (!m_launcher->ensureRunning(m_debugEnabled, kConnectTimeoutMs, &error)) {
        setBusy(false);
        setErrorText(error);
        setStatus(tr("Daemon offline"));
        scheduleReconnect(kReconnectDelayMs);
        return;
    }
    QString token;
    if (!m_launcher->readBootToken(&token, &error)) {
        token.clear();
        setBusy(false);
        setErrorText(error);
        setStatus(tr("Daemon offline"));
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
        setStatus(tr("Connected"));
        if (OA_DIAG_ENABLED) {
            Diagnostics::instance()->recordMemorySample(m_launcher ? m_launcher->pid() : 0);
        }
        refreshAll();
    } else {
        m_connectTimeout->stop();
        setBusy(false);
        setStatus(tr("Daemon offline"));
        m_activeTurns.clear();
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
        setStatus(tr("Daemon offline"));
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
    refreshSubscription();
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
                    const QString text = payload.value(QStringLiteral("text")).toString();
                    const QString thought = payload.value(QStringLiteral("thought")).toString();
                    if (text.isEmpty() && thought.isEmpty()) {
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
                    if (!text.isEmpty()) {
                        msg.insert(QStringLiteral("text"),
                                   msg.value(QStringLiteral("text")).toString() + text);
                    }
                    if (!thought.isEmpty()) {
                        msg.insert(QStringLiteral("thought"),
                                   msg.value(QStringLiteral("thought")).toString() + thought);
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
                } else if (kind == QLatin1String("turn.started")) {
                    QVariantMap msg;
                    msg.insert(QStringLiteral("id"), QStringLiteral("user_") + turnId);
                    msg.insert(QStringLiteral("kind"), QStringLiteral("user"));
                    msg.insert(QStringLiteral("text"),
                               payload.value(QStringLiteral("prompt")).toString());
                    msg.insert(QStringLiteral("time"), QString());
                    if (!msg.value(QStringLiteral("text")).toString().isEmpty()) {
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
    if (!m_connected) {
        setErrorText(tr("Not connected to the local daemon."));
        return;
    }
    QString trimmed = title.trimmed();
    if (trimmed.isEmpty()) {
        trimmed = tr("New Thread");
    }
    QJsonObject params;
    params.insert(QStringLiteral("title"), trimmed);
    if (!m_activeWorkspaceId.isEmpty()) {
        params.insert(QStringLiteral("project_id"), m_activeWorkspaceId);
    } else if (!activeWorkspacePath().isEmpty()) {
        params.insert(QStringLiteral("workspace_path"), activeWorkspacePath());
    }
    params.insert(QStringLiteral("driver_id"), QStringLiteral("claude"));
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
    params.insert(QStringLiteral("decision"), allow ? QStringLiteral("approved")
                                                     : QStringLiteral("denied"));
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
            const int added = obj.value(QStringLiteral("added")).toInt(0);
            const int removed = obj.value(QStringLiteral("removed")).toInt(0);
            m_diffSummary = tr("%1 added · %2 removed").arg(added).arg(removed);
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
    Q_EMIT languageChanged();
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
        const QString thought = data.value(QStringLiteral("thought")).toString();
        if (!thought.isEmpty()) {
            appendDelta(tid, turnId, thought, true);
        }
        if (!text.isEmpty()) {
            appendDelta(tid, turnId, text, false);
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
    } else if (eventName == QLatin1String("turn.completed")) {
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
    }
}
