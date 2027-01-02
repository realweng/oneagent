#include "DaemonLauncher.h"

#include <QCoreApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QLocalSocket>
#include <QProcess>
#include <QProcessEnvironment>
#include <QStandardPaths>
#include <QThread>

#include <cctype>

namespace {
QString sanitizeSessionKey(const QString &raw) {
    const QByteArray trimmed = raw.trimmed().toUtf8();
    if (trimmed.isEmpty()) {
        return QString();
    }
    QByteArray out;
    out.reserve(64);
    for (char ch : trimmed) {
        if (out.size() >= 64) {
            break;
        }
        const unsigned char c = static_cast<unsigned char>(ch);
        const bool allowed = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                             (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-';
        out.append(allowed ? ch : '-');
    }
    if (out.isEmpty() || out == "." || out == "..") {
        return QString();
    }
    return QString::fromLatin1(out);
}
} // namespace

QString DaemonPaths::sessionScopeKey() {
    const QString override = qEnvironmentVariable("ONEAGENT_SESSION_ID").trimmed();
    if (!override.isEmpty()) {
        const QString key = sanitizeSessionKey(QStringLiteral("custom-") + override);
        if (!key.isEmpty()) {
            return key;
        }
    }
    // Prefer the process-independent kernel audit session ID so GUI, terminal,
    // and ssh processes in one login session agree even if XDG_SESSION_ID is
    // missing from some process environments.
    QFile procSession(QStringLiteral("/proc/self/sessionid"));
    if (procSession.open(QIODevice::ReadOnly)) {
        const QString raw =
            QString::fromLatin1(procSession.readAll()).trimmed();
        procSession.close();
        if (!raw.isEmpty() && raw != QLatin1String("4294967295")) {
            const QString key = sanitizeSessionKey(QStringLiteral("audit-") + raw);
            if (!key.isEmpty()) {
                return key;
            }
        }
    }
    const QString xdgSession = qEnvironmentVariable("XDG_SESSION_ID").trimmed();
    if (!xdgSession.isEmpty()) {
        const QString key = sanitizeSessionKey(QStringLiteral("xdg-") + xdgSession);
        if (!key.isEmpty()) {
            return key;
        }
    }
    return QString();
}

DaemonPaths DaemonPaths::resolve() {
    DaemonPaths paths;
    const QString home = QDir::homePath();
    QString dataHome = qEnvironmentVariable("XDG_DATA_HOME");
    if (dataHome.isEmpty()) {
        dataHome = QDir(home).filePath(QStringLiteral(".local/share"));
    }
    const QString dataOverride = qEnvironmentVariable("ONEAGENT_DATA_DIR");
    if (!dataOverride.isEmpty()) {
        // Mirror Go platform.DefaultRuntimePaths: ONEAGENT_DATA_DIR is a self-contained
        // override (<root>/run), even when XDG_RUNTIME_DIR is present in a desktop session.
        paths.dataDir = dataOverride;
        paths.runDir = QDir(paths.dataDir).filePath(QStringLiteral("run"));
    } else {
        const QString scope = sessionScopeKey();
        paths.sessionScope = scope;
        const QString dataBase = QDir(dataHome).filePath(QStringLiteral("oneagent"));
        if (scope.isEmpty()) {
            paths.dataDir = dataBase;
        } else {
            paths.dataDir = QDir(QDir(dataBase).filePath(QStringLiteral("sessions")))
                                .filePath(scope);
        }
        const QString runtimeDir = qEnvironmentVariable("XDG_RUNTIME_DIR");
        if (!runtimeDir.isEmpty()) {
            const QString runBase = QDir(runtimeDir).filePath(QStringLiteral("oneagent"));
            if (scope.isEmpty()) {
                paths.runDir = runBase;
            } else {
                paths.runDir = QDir(QDir(runBase).filePath(QStringLiteral("sessions")))
                                   .filePath(scope);
            }
        } else {
            paths.runDir = QDir(paths.dataDir).filePath(QStringLiteral("run"));
        }
    }
    paths.socketPath = QDir(paths.runDir).filePath(QStringLiteral("oneagentd.sock"));
    paths.bootTokenPath = QDir(paths.runDir).filePath(QStringLiteral("ipc_boot_token"));
    paths.lockPath = QDir(paths.runDir).filePath(QStringLiteral("oneagentd.lock"));
    return paths;
}

DaemonLauncher::DaemonLauncher(QObject *parent) : QObject(parent), m_paths(DaemonPaths::resolve()) {}

DaemonLauncher::~DaemonLauncher() = default;

QString DaemonLauncher::resolveDaemonBinary() const {
    const QStringList envKeys = {QStringLiteral("ONEAGENT_BIN"),
                                 QStringLiteral("ONEAGENT_DAEMON_PATH")};
    for (const QString &key : envKeys) {
        const QString value = qEnvironmentVariable(key.toUtf8().constData());
        if (!value.isEmpty()) {
            const QFileInfo fi(value);
            if (fi.isFile() && fi.isExecutable() && !fi.isSymLink()) {
                return fi.absoluteFilePath();
            }
        }
    }
    const QString appDir = QCoreApplication::applicationDirPath();
    QStringList candidates;
    const QString appImageDir = qEnvironmentVariable("APPDIR");
    if (!appImageDir.isEmpty()) {
        candidates << QDir(appImageDir).filePath(QStringLiteral("usr/lib/oneagent/oneagent"));
        candidates << QDir(appImageDir).filePath(QStringLiteral("usr/bin/oneagent"));
    }
    candidates << QDir(appDir).filePath(QStringLiteral("oneagent"));
    candidates << QDir(appDir).filePath(QStringLiteral("../lib/oneagent/oneagent"));
    candidates << QDir(appDir).filePath(QStringLiteral("../libexec/oneagent"));
    candidates << QDir(appDir).filePath(QStringLiteral("../resources/bin/oneagent"));
    const QString fromPath = QStandardPaths::findExecutable(QStringLiteral("oneagent"));
    if (!fromPath.isEmpty()) {
        candidates << fromPath;
    }
    candidates << QStringLiteral("/usr/lib/oneagent/oneagent");
    candidates << QStringLiteral("/usr/libexec/oneagent");
    candidates << QStringLiteral("/usr/local/lib/oneagent/oneagent");
    for (const QString &candidate : candidates) {
        const QFileInfo fi(candidate);
        if (fi.isFile() && fi.isExecutable() && !fi.isSymLink()) {
            return fi.canonicalFilePath();
        }
    }
    return QString();
}

bool DaemonLauncher::readBootToken(QString *token, QString *error) const {
    const auto fail = [error](const QString &message) {
        if (error) {
            *error = message;
        }
        return false;
    };
    const QFileInfo fi(m_paths.bootTokenPath);
    if (!fi.exists()) {
        return fail(tr("daemon boot token is not available yet"));
    }
    if (fi.isSymLink()) {
        return fail(tr("refusing symlinked ipc_boot_token"));
    }
    if (!fi.isFile() || fi.size() <= 0 || fi.size() > 1024) {
        return fail(tr("invalid ipc_boot_token file"));
    }
    const auto perms = fi.permissions();
    const auto forbidden = QFileDevice::ReadGroup | QFileDevice::ReadOther |
                           QFileDevice::WriteGroup | QFileDevice::WriteOther;
    if ((perms & forbidden) != 0) {
        return fail(tr("ipc_boot_token permissions are too open; expected 0600"));
    }
    QFile file(m_paths.bootTokenPath);
    if (!file.open(QIODevice::ReadOnly)) {
        return fail(tr("unable to read ipc_boot_token"));
    }
    const QString value = QString::fromUtf8(file.readAll()).trimmed();
    file.close();
    if (value.size() < 32 || value.size() > 256) {
        return fail(tr("invalid ipc_boot_token length"));
    }
    for (const QChar ch : value) {
        if (!std::isxdigit(static_cast<unsigned char>(ch.toLatin1()))) {
            return fail(tr("invalid ipc_boot_token encoding"));
        }
    }
    if (token) {
        *token = value;
    }
    return true;
}

bool DaemonLauncher::socketReachable(int timeoutMs) const {
    if (!QFileInfo::exists(m_paths.socketPath)) {
        return false;
    }
    QLocalSocket socket;
    socket.connectToServer(m_paths.socketPath);
    if (!socket.waitForConnected(timeoutMs)) {
        return false;
    }
    socket.disconnectFromServer();
    return true;
}

bool DaemonLauncher::ensureRunning(bool debug, int timeoutMs, QString *error) {
    if (socketReachable(250)) {
        QString token;
        if (readBootToken(&token, nullptr)) {
            return true;
        }
    }
    // Remove a stale socket left by a dead daemon before spawning a fresh instance.
    if (QFileInfo::exists(m_paths.socketPath) && !socketReachable(100)) {
        QFile::remove(m_paths.socketPath);
    }
    const QString binary = resolveDaemonBinary();
    if (binary.isEmpty()) {
        if (error) {
            *error = tr("%1 binary not found (set ONEAGENT_BIN or install the bundled helper)")
                         .arg(QStringLiteral("oneagent"));
        }
        return false;
    }
    QProcess process;
    process.setProgram(binary);
    QStringList args;
    args << QStringLiteral("daemon");
    if (debug) {
        args << QStringLiteral("--debug");
    }
    process.setArguments(args);
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    if (debug) {
        env.insert(QStringLiteral("ONEAGENT_DEBUG"), QStringLiteral("1"));
    } else {
        env.remove(QStringLiteral("ONEAGENT_DEBUG"));
    }
    process.setProcessEnvironment(env);
    qint64 pid = 0;
    if (!process.startDetached(&pid)) {
        if (error) {
            *error = tr("failed to launch daemon: %1").arg(process.errorString());
        }
        return false;
    }
    m_pid = pid;
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < timeoutMs) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 50);
        QString token;
        QString tokenErr;
        if (QFileInfo::exists(m_paths.socketPath) && readBootToken(&token, &tokenErr) &&
            socketReachable(100)) {
            return true;
        }
        QThread::msleep(50);
    }
    if (error) {
        *error = tr("timed out waiting for daemon socket %1").arg(m_paths.socketPath);
    }
    return false;
}
