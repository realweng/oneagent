#pragma once

#include <QMainWindow>

class AppController;
class QQuickWidget;
class QSplitter;
class TerminalPanel;
class ThemeTokens;

/// MainWindow hosts the QML workbench (Qt Quick inside QQuickWidget) and the native
/// QTermWidget drawer below it inside a vertical QSplitter.
class MainWindow : public QMainWindow {
    Q_OBJECT
public:
    explicit MainWindow(QWidget *parent = nullptr);
    ~MainWindow() override;

protected:
    void changeEvent(QEvent *event) override;

private Q_SLOTS:
    void onTerminalVisibilityRequested(bool visible);
    void onThemeChanged();
    void onLanguageChanged();
    void updateWindowTitle();

private:
    void applyChromeTheme();
    void loadQml();
    void syncWindowMaximized();

    AppController *m_controller = nullptr;
    ThemeTokens *m_theme = nullptr;
    QSplitter *m_splitter = nullptr;
    QQuickWidget *m_quickWidget = nullptr;
    TerminalPanel *m_terminal = nullptr;
};
