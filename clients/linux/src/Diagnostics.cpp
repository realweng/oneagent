#include "Diagnostics.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonValue>
#include <QMutexLocker>
#include <QRandomGenerator>
#include <QStringList>
#include <QTextStream>
#include <QtGlobal>

#include <cmath>
#include <unistd.h>

Q_LOGGING_CATEGORY(oaApp, "oneagent.app")
Q_LOGGING_CATEGORY(oaIpc, "oneagent.ipc")
Q_LOGGING_CATEGORY(oaTerminal, "oneagent.terminal")
Q_LOGGING_CATEGORY(oaDiag, "oneagent.diag")

Diagnostics::Diagnostics(QObject *parent) : QObject(parent) {}

Diagnostics *Diagnostics::instance() {
    static Diagnostics *s_instance = new Diagnostics();
    return s_instance;
}

void Diagnostics::configure(bool enabled, const QString &dataDir) {
    {
        QMutexLocker locker(&m_mutex);
        m_enabled = enabled;
        m_dataDir = dataDir;
    }
    if (enabled) {
        QLoggingCategory::setFilterRules(QStringLiteral("oneagent.*.debug=true\noneagent.*.info=true"));
        QDir().mkpath(QDir(dataDir).filePath(QStringLiteral("logs")));
        qCDebug(oaDiag) << "diagnostics enabled" << logFilePath();
    } else {
        QLoggingCategory::setFilterRules(QStringLiteral("oneagent.*=false"));
    }
}

QString Diagnostics::logFilePath() const {
    QMutexLocker locker(&m_mutex);
    return QDir(m_dataDir).filePath(QStringLiteral("logs/linux-debug.jsonl"));
}

QString Diagnostics::newTraceId() const {
    const quint64 value = QRandomGenerator::global()->generate64();
    return QStringLiteral("trc_%1").arg(value, 16, 16, QLatin1Char('0'));
}

double Diagnostics::round2(double value) {
    return std::round(value * 100.0) / 100.0;
}

double Diagnostics::statmRssMb(const QString &path) const {
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        return -1.0;
    }
    QTextStream in(&file);
    qint64 sizePages = 0;
    qint64 residentPages = 0;
    in >> sizePages >> residentPages;
    if (residentPages <= 0) {
        return 0.0;
    }
    const long pageSize = ::sysconf(_SC_PAGESIZE);
    if (pageSize <= 0) {
        return -1.0;
    }
    return round2(static_cast<double>(residentPages) * static_cast<double>(pageSize) /
                  (1024.0 * 1024.0));
}

double Diagnostics::currentProcessRssMb() const {
    return statmRssMb(QStringLiteral("/proc/self/statm"));
}

double Diagnostics::processRssMb(qint64 pid) const {
    if (pid <= 0) {
        return -1.0;
    }
    return statmRssMb(QStringLiteral("/proc/%1/statm").arg(pid));
}

QString Diagnostics::redact(const QString &text, const QString &secret) {
    if (secret.isEmpty() || text.isEmpty()) {
        return text;
    }
    QString out = text;
    out.replace(secret, QStringLiteral("[REDACTED len=%1]").arg(secret.size()));
    return out;
}

void Diagnostics::recordEvent(const QString &layer,
                              const QString &op,
                              const QString &traceId,
                              double durMs,
                              int bytesIn,
                              int bytesOut,
                              const QString &errCode,
                              const QJsonObject &extra) {
    if (!enabled()) {
        return;
    }
    const double rss = currentProcessRssMb();
    QJsonObject rec;
    rec.insert(QStringLiteral("ts_ms"), static_cast<double>(QDateTime::currentMSecsSinceEpoch()));
    rec.insert(QStringLiteral("source"), QStringLiteral("linux"));
    rec.insert(QStringLiteral("layer"), layer);
    if (!traceId.isEmpty()) {
        rec.insert(QStringLiteral("trace_id"), traceId);
    }
    rec.insert(QStringLiteral("op"), op);
    rec.insert(QStringLiteral("dur_ms"), round2(durMs < 0 ? 0 : durMs));
    rec.insert(QStringLiteral("bytes_in"), bytesIn);
    rec.insert(QStringLiteral("bytes_out"), bytesOut);
    rec.insert(QStringLiteral("err_code"), errCode);
    if (rss >= 0) {
        rec.insert(QStringLiteral("rss_mb"), rss);
    }
    for (auto it = extra.constBegin(); it != extra.constEnd(); ++it) {
        rec.insert(it.key(), it.value());
    }

    const QString path = logFilePath();
    QMutexLocker locker(&m_mutex);
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Append)) {
        qCWarning(oaDiag) << "failed to open diagnostics log" << path;
        return;
    }
    if (file.size() == 0) {
        file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    }
    const QByteArray line = QJsonDocument(rec).toJson(QJsonDocument::Compact) + '\n';
    file.write(line);
    file.close();
}

void Diagnostics::recordMemorySample(qint64 daemonPid, const QString &traceId) {
    if (!enabled()) {
        return;
    }
    QJsonObject extra;
    if (daemonPid > 0) {
        const double daemonRss = processRssMb(daemonPid);
        if (daemonRss >= 0) {
            extra.insert(QStringLiteral("daemon_rss_mb"), daemonRss);
        }
        extra.insert(QStringLiteral("daemon_pid"), static_cast<double>(daemonPid));
    }
    recordEvent(QStringLiteral("linux.mem"), QStringLiteral("memory.sample"), traceId, 0, 0, 0,
                QString(), extra);
}
