#pragma once

#include <QObject>
#include <QString>

struct DaemonPaths {
    QString dataDir;
    QString runDir;
    QString socketPath;
    QString bootTokenPath;
    QString lockPath;
    QString sessionScope;

    /// Mirrors Go `platform.SessionScopeKey` / Swift / C# byte-wise sanitization.
    static QString sessionScopeKey();

    /// Resolves the same Linux paths as Go `internal/platform.DefaultRuntimePaths`:
    /// data: $ONEAGENT_DATA_DIR or $XDG_DATA_HOME/oneagent or ~/.local/share/oneagent
    /// run:  <dataDir>/run when $ONEAGENT_DATA_DIR is set; otherwise
    ///       $XDG_RUNTIME_DIR/oneagent or <dataDir>/run
    /// Default paths append `sessions/<sessionScope>` when a logind/audit session
    /// identifier is available; explicit ONEAGENT_DATA_DIR stays self-contained.
    static DaemonPaths resolve();
};

/// DaemonLauncher locates, starts (when needed) and tracks the local Go `oneagent daemon`.
/// It never opens a TCP socket; all communication stays on the local Unix domain socket.
class DaemonLauncher : public QObject {
    Q_OBJECT
public:
    explicit DaemonLauncher(QObject *parent = nullptr);
    ~DaemonLauncher() override;

    DaemonPaths paths() const { return m_paths; }
    QString resolveDaemonBinary() const;
    bool readBootToken(QString *token, QString *error) const;
    bool socketReachable(int timeoutMs = 250) const;
    bool ensureRunning(bool debug, int timeoutMs, QString *error);
    qint64 pid() const { return m_pid; }

private:
    DaemonPaths m_paths;
    qint64 m_pid = 0;
};
