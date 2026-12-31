#pragma once

#include <QLoggingCategory>
#include <QJsonObject>
#include <QMutex>
#include <QObject>
#include <QString>

Q_DECLARE_LOGGING_CATEGORY(oaApp)
Q_DECLARE_LOGGING_CATEGORY(oaIpc)
Q_DECLARE_LOGGING_CATEGORY(oaTerminal)
Q_DECLARE_LOGGING_CATEGORY(oaDiag)

/// Diagnostics centralizes Linux client observability:
/// - QLoggingCategory categories (oneagent.app / oneagent.ipc / oneagent.terminal / oneagent.diag)
/// - structured JSONL records written to <dataDir>/logs/linux-debug.jsonl when debug is enabled
/// - /proc/self/statm and /proc/<pid>/statm RSS sampling
/// All hot paths check enabled() first so ONEAGENT_DEBUG=0 has zero logging/file overhead.
class Diagnostics : public QObject {
    Q_OBJECT
public:
    static Diagnostics *instance();

    void configure(bool enabled, const QString &dataDir);
    bool enabled() const { return m_enabled; }
    QString logFilePath() const;
    QString dataDir() const { return m_dataDir; }

    /// Generates a 16-hex-char trace id (`trc_<16 hex>`) matching Go/Swift clients.
    QString newTraceId() const;

    /// Physical resident set size of the current process in MB, from /proc/self/statm.
    double currentProcessRssMb() const;
    /// Physical RSS of another local process (for example the supervised daemon) in MB.
    double processRssMb(qint64 pid) const;

    /// Emits one structured diagnostic record. No-op when disabled.
    /// Never pass secret material in `errCode`, `op`, or `extra`.
    void recordEvent(const QString &layer,
                     const QString &op,
                     const QString &traceId,
                     double durMs,
                     int bytesIn,
                     int bytesOut,
                     const QString &errCode,
                     const QJsonObject &extra = QJsonObject());

    /// Samples app + optional daemon RSS (layer "linux.mem", op "memory.sample").
    void recordMemorySample(qint64 daemonPid = 0, const QString &traceId = QString());

    /// Replaces a secret substring with a redacted placeholder (never logs raw tokens).
    static QString redact(const QString &text, const QString &secret);

private:
    explicit Diagnostics(QObject *parent = nullptr);
    double statmRssMb(const QString &path) const;
    static double round2(double value);

    mutable QMutex m_mutex;
    bool m_enabled = false;
    QString m_dataDir;
};

#define OA_DIAG_ENABLED (::Diagnostics::instance()->enabled())
