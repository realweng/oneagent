#pragma once

#include <QByteArray>
#include <QElapsedTimer>
#include <QHash>
#include <QJsonObject>
#include <QJsonValue>
#include <QLocalSocket>
#include <QObject>
#include <QQueue>
#include <QString>

#include <functional>

struct IpcError {
    int code = 0;
    QString errorCode;
    QString message;

    bool ok() const { return code == 0 && errorCode.isEmpty(); }
};

/// UdsIpcClient is a full-duplex local Unix-domain-socket client implementing the
/// OneAgent 4-byte big-endian length-prefixed JSON-RPC 2.0 control protocol.
/// It performs `auth.hello` first, carries `trace_id`, and emits structured diagnostics.
class UdsIpcClient : public QObject {
    Q_OBJECT
public:
    using Callback = std::function<void(const QJsonValue &result, const IpcError &error)>;

    explicit UdsIpcClient(QObject *parent = nullptr);
    ~UdsIpcClient() override;

    void connectToDaemon(const QString &socketPath, const QString &bootToken);
    void disconnectFromDaemon();

    bool isConnected() const { return m_connected; }
    bool isAuthenticated() const { return m_authenticated; }
    QString socketPath() const { return m_socketPath; }
    QString lastError() const { return m_lastError; }

    /// Queues/sends a JSON-RPC request. If called before authentication completes, the
    /// request is queued and flushed automatically after auth.hello succeeds.
    QString call(const QString &method, const QJsonObject &params, Callback callback = {});

Q_SIGNALS:
    void connectionChanged(bool connected);
    void authenticatedChanged(bool authenticated);
    void eventReceived(const QJsonObject &event);
    void protocolError(const QString &errorCode, const QString &message);

private:
    struct PendingCall {
        QString method;
        QString traceId;
        QElapsedTimer timer;
        int requestBytes = 0;
        Callback callback;
    };
    struct QueuedCall {
        QString method;
        QJsonObject params;
        Callback callback;
    };

    void onConnected();
    void onDisconnected();
    void onReadyRead();
    void onSocketError(QLocalSocket::LocalSocketError socketError);
    void sendAuthHello();
    QString sendRequest(const QString &method,
                        const QJsonObject &params,
                        Callback callback,
                        bool internalRequest);
    bool writeFrame(const QByteArray &payload);
    void handleFrame(const QByteArray &payload);
    void flushQueue();
    void failPendingAndQueue(const QString &errorCode, const QString &message);
    static void invokeCallback(const Callback &callback,
                               const QJsonValue &result,
                               const IpcError &error);

    QLocalSocket *m_socket = nullptr;
    QString m_socketPath;
    QString m_bootToken;
    QByteArray m_readBuffer;
    QHash<qint64, PendingCall> m_pending;
    QQueue<QueuedCall> m_queue;
    qint64 m_nextId = 0;
    bool m_connected = false;
    bool m_authenticated = false;
    QString m_lastError;
};
