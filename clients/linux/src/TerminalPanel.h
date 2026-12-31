#pragma once

#include <QColor>
#include <QString>
#include <QWidget>

class QLabel;
class QToolButton;
class QTermWidget;

/// TerminalPanel embeds QTermWidget inside the Qt 6 native workbench. It is placed under the
/// QML workbench in the main window's vertical splitter and starts the user's shell lazily
/// when the terminal drawer is first shown.
class TerminalPanel : public QWidget {
    Q_OBJECT
public:
    explicit TerminalPanel(QWidget *parent = nullptr);
    ~TerminalPanel() override;

    void applyTheme(bool dark);
    void ensureStarted(const QString &workingDirectory);
    void retranslateUi();
    bool isStarted() const { return m_started; }

Q_SIGNALS:
    void closeRequested();

protected:
    void changeEvent(QEvent *event) override;

private:
    QLabel *m_titleLabel = nullptr;
    QToolButton *m_closeButton = nullptr;
    QWidget *m_header = nullptr;
    QTermWidget *m_terminal = nullptr;
    bool m_started = false;
    bool m_dark = true;
    QString m_pendingWorkingDirectory;
};
