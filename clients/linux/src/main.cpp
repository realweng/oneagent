#include "DaemonLauncher.h"
#include "MainWindow.h"

#include <QApplication>
#include <QCommandLineOption>
#include <QCommandLineParser>
#include <QCoreApplication>
#include <QGuiApplication>
#include <QLocalServer>
#include <QLocalSocket>
#include <QQuickStyle>
#include <QStringList>

#include <unistd.h>

namespace {
void configureApplicationMetadata(bool gui) {
    QCoreApplication::setOrganizationName(QStringLiteral("OneAgent"));
    QCoreApplication::setApplicationName(QStringLiteral("OneAgentLinux"));
    QCoreApplication::setApplicationVersion(QStringLiteral(ONEAGENT_LINUX_VERSION));
    if (gui) {
        QGuiApplication::setDesktopFileName(QStringLiteral("oneagent"));
    }
}

void configureCommandLine(QCommandLineParser &parser, QCommandLineOption &debugOption) {
    parser.setApplicationDescription(
        QStringLiteral("OneAgent native Linux workbench (Qt 6 + direct UDS IPC)"));
    parser.addHelpOption();
    parser.addVersionOption();
    parser.addOption(debugOption);
}

bool hasHeadlessCliRequest(int argc, char *argv[]) {
    for (int i = 1; i < argc; ++i) {
        const QString arg = QString::fromLocal8Bit(argv[i]);
        if (arg == QLatin1String("--help") || arg == QLatin1String("-h") ||
            arg == QLatin1String("--help-all") || arg == QLatin1String("--version") ||
            arg == QLatin1String("-v")) {
            return true;
        }
    }
    return false;
}
} // namespace

int main(int argc, char *argv[]) {
    // --help and --version must work over SSH or in CI without an X11/Wayland display.
    if (hasHeadlessCliRequest(argc, argv)) {
        QCoreApplication app(argc, argv);
        configureApplicationMetadata(false);
        QCommandLineOption debugOption(
            QStringList{QStringLiteral("debug")},
            QStringLiteral("Enable client diagnostics (writes linux-debug.jsonl and passes --debug to the daemon)."));
        QCommandLineParser parser;
        configureCommandLine(parser, debugOption);
        parser.process(app);
        return 0;
    }

    QApplication app(argc, argv);
    configureApplicationMetadata(true);
    QCommandLineOption debugOption(
        QStringList{QStringLiteral("debug")},
        QStringLiteral("Enable client diagnostics (writes linux-debug.jsonl and passes --debug to the daemon)."));
    QCommandLineParser parser;
    configureCommandLine(parser, debugOption);
    parser.process(app);

    if (parser.isSet(debugOption)) {
        qputenv("ONEAGENT_DEBUG", "1");
    }

    // Basic style keeps all visuals driven by the shared v3.1 Light/Dark design tokens.
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    // Single-instance guard: a duplicate launch forwards "activate" to the running
    // workbench over a per-user QLocalServer/QLocalSocket and exits immediately.
    QString singleInstanceName =
        QStringLiteral("oneagent-linux-gui-%1").arg(static_cast<qulonglong>(::getuid()));
    const QString sessionScope = DaemonPaths::sessionScopeKey();
    if (!sessionScope.isEmpty()) {
        singleInstanceName += QStringLiteral("-") + sessionScope;
    }
    QLocalSocket instanceProbe;
    instanceProbe.connectToServer(singleInstanceName);
    if (instanceProbe.waitForConnected(200)) {
        instanceProbe.write("activate");
        instanceProbe.flush();
        instanceProbe.waitForBytesWritten(200);
        instanceProbe.disconnectFromServer();
        return 0;
    }

    QLocalServer instanceServer;
    QLocalServer::removeServer(singleInstanceName);
    const bool instanceServerListening = instanceServer.listen(singleInstanceName);

    MainWindow window;
    if (instanceServerListening) {
        QObject::connect(&instanceServer, &QLocalServer::newConnection, &window,
                         [&instanceServer, &window]() {
                             while (QLocalSocket *socket = instanceServer.nextPendingConnection()) {
                                 socket->readAll();
                                 socket->disconnectFromServer();
                                 socket->deleteLater();
                             }
                             window.showNormal();
                             window.raise();
                             window.activateWindow();
                         });
    }
    window.show();
    return app.exec();
}
