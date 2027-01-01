#include "UdsIpcClient.h"

#include "Diagnostics.h"

#include <QDebug>
#include <QJsonDocument>
#include <QList>
#include <QtEndian>

#include <cmath>

namespace {
constexpr quint32 kMaxFrameBytes = 16u * 1024u * 1024u;

double roundMs(qint64 nanoseconds) {
    return std::round((static_cast<double>(nanoseconds) / 1000000.0) * 100.0) / 100.0;
}
} // namespace

UdsIpcClient::UdsIpcClient(QObject *parent) : QObject(parent), m_socket(new QLocalSocket(this)) {
    qRegisterMetaType<QJsonObject>("QJsonObject");
    connect(m_socket, &QLocalSocket::connected, this, &UdsIpcClient::onConnected);
    connect(m_socket, &QLocalSocket::disconnected, this, &UdsIpcClient::onDisconnected);
    connect(m_socket, &QLocalSocket::readyRead, this, &UdsIpcClient::onReadyRead);
    connect(m_socket, &QLocalSocket::errorOccurred, this, &UdsIpcClient::onSocketError);
}

UdsIpcClient::~UdsIpcClient() {
    if (m_socket) {
        m_socket->disconnect(this);
        m_socket->abort();
    }
}

void UdsIpcClient::connectToDaemon(const QString &socketPath, const QString &bootToken) {
    m_socketPath = socketPath;
    m_bootToken = bootToken;
    m_readBuffer.clear();
    m_connected = false;
    m_authenticated = false;
    m_lastError.clear();
    if (m_socket->state() != QLocalSocket::UnconnectedState) {
        m_socket->abort();
    }
    m_socket->connectToServer(socketPath);
}

void UdsIpcClient::disconnectFromDaemon() {
    if (m_socket->state() != QLocalSocket::UnconnectedState) {
        m_socket->abort();
    }
    onDisconnected();
}

void UdsIpcClient::onConnected() {
    if (OA_DIAG_ENABLED) {
        qCDebug(oaIpc) << "connected to daemon socket" << m_socketPath;
    }
    sendAuthHello();
}

void UdsIpcClient::onDisconnected() {
    const bool wasConnected = m_connected || m_authenticated;
    m_connected = false;
    m_authenticated = false;
    m_readBuffer.clear();
    if (wasConnected) {
        Q_EMIT authenticatedChanged(false);
        Q_EMIT connectionChanged(false);
    }
    failPendingAndQueue(QStringLiteral("ERR_CONNECTION_CLOSED"),
                        QStringLiteral("daemon IPC connection closed"));
}

void UdsIpcClient::onSocketError(QLocalSocket::LocalSocketError socketError) {
    Q_UNUSED(socketError);
    const QString message = m_socket->errorString();
    m_lastError = message;
    if (OA_DIAG_ENABLED) {
        qCDebug(oaIpc) << "socket error" << socketError << message;
    }
    Q_EMIT protocolError(QStringLiteral("ERR_IPC_SOCKET"), message);
}

void UdsIpcClient::onReadyRead() {
    m_readBuffer.append(m_socket->readAll());
    while (m_readBuffer.size() >= 4) {
        const quint32 frameLen =
            qFromBigEndian<quint32>(reinterpret_cast<const uchar *>(m_readBuffer.constData()));
        if (frameLen == 0 || frameLen > kMaxFrameBytes) {
            Q_EMIT protocolError(QStringLiteral("ERR_INVALID_FRAME"),
                                 QStringLiteral("invalid IPC frame length"));
            disconnectFromDaemon();
            return;
        }
        if (static_cast<quint32>(m_readBuffer.size()) < 4u + frameLen) {
            break;
        }
        const QByteArray payload = m_readBuffer.mid(4, static_cast<int>(frameLen));
        m_readBuffer.remove(0, 4 + static_cast<int>(frameLen));
        handleFrame(payload);
    }
}

void UdsIpcClient::sendAuthHello() {
    QJsonObject params;
    params.insert(QStringLiteral("ipc_boot_token"), m_bootToken);
    sendRequest(
        QStringLiteral("auth.hello"), params,
        [this](const QJsonValue &result, const IpcError &error) {
            if (!error.ok()) {
                m_lastError = error.message;
                Q_EMIT protocolError(error.errorCode.isEmpty() ? QStringLiteral("ERR_UNAUTHENTICATED")
                                                               : error.errorCode,
                                     error.message);
                disconnectFromDaemon();
                return;
            }
            const bool authenticated =
                result.toObject().value(QStringLiteral("authenticated")).toBool(false);
            if (!authenticated) {
                m_lastError = QStringLiteral("daemon rejected ipc_boot_token");
                Q_EMIT protocolError(QStringLiteral("ERR_UNAUTHENTICATED"), m_lastError);
                disconnectFromDaemon();
                return;
            }
            m_authenticated = true;
            m_connected = true;
            Q_EMIT authenticatedChanged(true);
            Q_EMIT connectionChanged(true);
            flushQueue();
        },
        true);
}

QString UdsIpcClient::call(const QString &method, const QJsonObject &params, Callback callback) {
    if (!m_connected || !m_authenticated) {
        if (m_socketPath.isEmpty() || m_socket->state() == QLocalSocket::UnconnectedState) {
            const IpcError err{0, QStringLiteral("ERR_IPC_DISCONNECTED"),
                               QStringLiteral("daemon is not connected")};
            Diagnostics::instance()->recordEvent(
                QStringLiteral("linux.uds"), method, QString(), 0, 0, 0, err.errorCode);
            invokeCallback(callback, QJsonValue(), err);
            return QString();
        }
        QueuedCall queued{method, params, callback};
        m_queue.enqueue(queued);
        return Diagnostics::instance()->enabled() ? Diagnostics::instance()->newTraceId() : QString();
    }
    return sendRequest(method, params, callback, false);
}

QString UdsIpcClient::sendRequest(const QString &method,
                                  const QJsonObject &params,
                                  Callback callback,
                                  bool internalRequest) {
    const qint64 id = ++m_nextId;
    const bool debug = Diagnostics::instance()->enabled();
    const QString traceId = debug ? Diagnostics::instance()->newTraceId() : QString();

    QJsonObject request;
    request.insert(QStringLiteral("jsonrpc"), QStringLiteral("2.0"));
    request.insert(QStringLiteral("id"), static_cast<double>(id));
    request.insert(QStringLiteral("method"), method);
    request.insert(QStringLiteral("params"), params);
    if (!traceId.isEmpty()) {
        request.insert(QStringLiteral("trace_id"), traceId);
    }
    const QByteArray payload = QJsonDocument(request).toJson(QJsonDocument::Compact);

    PendingCall pending;
    pending.method = method;
    pending.traceId = traceId;
    pending.requestBytes = payload.size();
    pending.callback = callback;
    pending.timer.start();
    m_pending.insert(id, pending);

    if (!writeFrame(payload)) {
        PendingCall failed = m_pending.take(id);
        const IpcError err{0, QStringLiteral("ERR_CONNECTION_CLOSED"),
                           QStringLiteral("failed to write IPC frame")};
        Diagnostics::instance()->recordEvent(QStringLiteral("linux.uds"), method, traceId, 0, 0,
                                             payload.size(), err.errorCode);
        invokeCallback(failed.callback, QJsonValue(), err);
        if (!internalRequest) {
            disconnectFromDaemon();
        }
        return traceId;
    }
    if (!debug) {
        return QString();
    }
    return traceId;
}

void UdsIpcClient::flushQueue() {
    while (!m_queue.isEmpty() && m_connected && m_authenticated) {
        const QueuedCall queued = m_queue.dequeue();
        sendRequest(queued.method, queued.params, queued.callback, false);
    }
}

bool UdsIpcClient::writeFrame(const QByteArray &payload) {
    if (m_socket->state() != QLocalSocket::ConnectedState) {
        return false;
    }
    if (static_cast<quint32>(payload.size()) > kMaxFrameBytes) {
        return false;
    }
    uchar header[4];
    qToBigEndian<quint32>(static_cast<quint32>(payload.size()), header);
    QByteArray frame;
    frame.reserve(4 + payload.size());
    frame.append(reinterpret_cast<const char *>(header), 4);
    frame.append(payload);
    const qint64 written = m_socket->write(frame);
    if (written != frame.size()) {
        return false;
    }
    m_socket->flush();
    return true;
}

void UdsIpcClient::handleFrame(const QByteArray &payload) {
    QJsonParseError parseError{};
    const QJsonDocument doc = QJsonDocument::fromJson(payload, &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isObject()) {
        Q_EMIT protocolError(QStringLiteral("ERR_INVALID_RESPONSE"),
                             QStringLiteral("malformed JSON-RPC frame from daemon"));
        return;
    }
    const QJsonObject object = doc.object();
    const QJsonValue methodValue = object.value(QStringLiteral("method"));
    const QJsonValue idValue = object.value(QStringLiteral("id"));
    if (methodValue.isString() && (idValue.isUndefined() || idValue.isNull())) {
        if (methodValue.toString() == QStringLiteral("events.push")) {
            const QJsonObject event = object.value(QStringLiteral("params")).toObject();
            if (Diagnostics::instance()->enabled()) {
                QJsonObject extra;
                extra.insert(QStringLiteral("event"), event.value(QStringLiteral("event")).toString());
                extra.insert(QStringLiteral("thread_id"),
                             event.value(QStringLiteral("thread_id")).toString());
                Diagnostics::instance()->recordEvent(
                    QStringLiteral("linux.uds"), QStringLiteral("events.push"),
                    event.value(QStringLiteral("trace_id")).toString(), 0, payload.size(), 0,
                    QString(), extra);
            }
            Q_EMIT eventReceived(event);
        }
        return;
    }
    if (!idValue.isDouble()) {
        return;
    }
    const qint64 id = static_cast<qint64>(idValue.toDouble());
    if (!m_pending.contains(id)) {
        return;
    }
    const PendingCall pending = m_pending.take(id);
    const double durMs = roundMs(pending.timer.nsecsElapsed());

    IpcError error;
    if (object.contains(QStringLiteral("error"))) {
        const QJsonObject errObj = object.value(QStringLiteral("error")).toObject();
        error.code = errObj.value(QStringLiteral("code")).toInt(-32603);
        error.errorCode = errObj.value(QStringLiteral("error_code")).toString();
        error.message = errObj.value(QStringLiteral("message")).toString();
        if (error.errorCode.isEmpty()) {
            error.errorCode = QStringLiteral("ERR_RPC_%1").arg(error.code);
        }
    }
    QString traceId = object.value(QStringLiteral("trace_id")).toString();
    if (traceId.isEmpty()) {
        traceId = pending.traceId;
    }
    if (Diagnostics::instance()->enabled()) {
        QJsonObject extra;
        if (error.code != 0) {
            extra.insert(QStringLiteral("rpc_code"), error.code);
        }
        Diagnostics::instance()->recordEvent(QStringLiteral("linux.uds"), pending.method, traceId,
                                             durMs, payload.size(), pending.requestBytes,
                                             error.errorCode, extra);
        qCDebug(oaIpc).noquote() << pending.method << "dur_ms=" << durMs
                                 << "bytes_in=" << payload.size()
                                 << "bytes_out=" << pending.requestBytes
                                 << "err_code=" << error.errorCode;
    }
    const QJsonValue result = object.value(QStringLiteral("result"));
    invokeCallback(pending.callback, result, error);
}

void UdsIpcClient::invokeCallback(const Callback &callback,
                                  const QJsonValue &result,
                                  const IpcError &error) {
    if (callback) {
        callback(result, error);
    }
}

void UdsIpcClient::failPendingAndQueue(const QString &errorCode, const QString &message) {
    const QHash<qint64, PendingCall> pending = m_pending;
    m_pending.clear();
    const QQueue<QueuedCall> queued = m_queue;
    m_queue.clear();
    const IpcError err{0, errorCode, message};
    for (auto it = pending.constBegin(); it != pending.constEnd(); ++it) {
        if (Diagnostics::instance()->enabled()) {
            Diagnostics::instance()->recordEvent(
                QStringLiteral("linux.uds"), it.value().method, it.value().traceId,
                roundMs(it.value().timer.nsecsElapsed()), 0, it.value().requestBytes, errorCode);
        }
        invokeCallback(it.value().callback, QJsonValue(), err);
    }
    for (const QueuedCall &q : queued) {
        invokeCallback(q.callback, QJsonValue(), err);
    }
}
