#include "MainWindow.h"

#include <QApplication>
#include <QCommandLineOption>
#include <QCommandLineParser>
#include <QCoreApplication>
#include <QQuickStyle>

int main(int argc, char *argv[]) {
    QApplication app(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("OneAgent"));
    QCoreApplication::setApplicationName(QStringLiteral("OneAgentLinux"));
    QCoreApplication::setApplicationVersion(QStringLiteral(ONEAGENT_LINUX_VERSION));
    QApplication::setApplicationDisplayName(QStringLiteral("OneAgent"));
    QApplication::setDesktopFileName(QStringLiteral("oneagent"));

    QCommandLineParser parser;
    parser.setApplicationDescription(
        QStringLiteral("OneAgent native Linux workbench (Qt 6 + direct UDS IPC)"));
    parser.addHelpOption();
    parser.addVersionOption();
    QCommandLineOption debugOption(
        QStringList{QStringLiteral("debug")},
        QStringLiteral("Enable client diagnostics (writes linux-debug.jsonl and passes --debug to the daemon)."));
    parser.addOption(debugOption);
    parser.process(app);

    if (parser.isSet(debugOption)) {
        qputenv("ONEAGENT_DEBUG", "1");
    }

    // Basic style keeps all visuals driven by the shared v3.1 Light/Dark design tokens.
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    MainWindow window;
    window.show();
    return app.exec();
}
