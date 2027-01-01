// QTermWidget's public headers use Qt's classic signals:/slots: keywords, which are hidden
// while QT_NO_KEYWORDS is defined. Include QTermWidget first with the keywords enabled, then
// restore QT_NO_KEYWORDS for the rest of the client headers.
#undef QT_NO_KEYWORDS
#if __has_include(<qtermwidget.h>)
#include <qtermwidget.h>
#elif __has_include(<QTermWidget>)
#include <QTermWidget>
#else
#error "QTermWidget headers not found; install the Qt 6 QTermWidget development package"
#endif
#define QT_NO_KEYWORDS

#include "TerminalPanel.h"

#include "Diagnostics.h"
#include "ThemeTokens.h"

#include <QCoreApplication>
#include <QDir>
#include <QEvent>
#include <QFileInfo>
#include <QFontDatabase>
#include <QHBoxLayout>
#include <QLabel>
#include <QPalette>
#include <QStringList>
#include <QToolButton>
#include <QVBoxLayout>

namespace {
QString cssColor(const QColor &color) {
    return QStringLiteral("rgba(%1,%2,%3,%4)")
        .arg(color.red())
        .arg(color.green())
        .arg(color.blue())
        .arg(color.alpha());
}

QColor tokenColor(const QVariantMap &tokens, const QString &name, const QColor &fallback) {
    const QColor color(tokens.value(name).toString());
    return color.isValid() ? color : fallback;
}
} // namespace

TerminalPanel::TerminalPanel(QWidget *parent) : QWidget(parent) {
    setObjectName(QStringLiteral("OneAgentTerminalPanel"));
    auto *root = new QVBoxLayout(this);
    root->setContentsMargins(0, 0, 0, 0);
    root->setSpacing(0);

    m_header = new QWidget(this);
    m_header->setObjectName(QStringLiteral("OneAgentTerminalHeader"));
    m_header->setFixedHeight(34);
    auto *headerLayout = new QHBoxLayout(m_header);
    headerLayout->setContentsMargins(12, 0, 8, 0);
    headerLayout->setSpacing(8);
    m_titleLabel = new QLabel(m_header);
    m_titleLabel->setObjectName(QStringLiteral("OneAgentTerminalTitle"));
    headerLayout->addWidget(m_titleLabel);
    headerLayout->addStretch(1);
    m_closeButton = new QToolButton(m_header);
    m_closeButton->setObjectName(QStringLiteral("OneAgentTerminalClose"));
    m_closeButton->setAutoRaise(true);
    m_closeButton->setFixedSize(24, 24);
    m_closeButton->setCursor(Qt::PointingHandCursor);
    headerLayout->addWidget(m_closeButton);
    root->addWidget(m_header);

    // QTermWidget startnow=0: shell starts lazily via startShellProgram() when first revealed.
    m_terminal = new QTermWidget(0, this);
    m_terminal->setObjectName(QStringLiteral("OneAgentQTermWidget"));
    QFont mono = QFontDatabase::systemFont(QFontDatabase::FixedFont);
    const QStringList preferredMono = {
        QStringLiteral("JetBrains Mono"),        QStringLiteral("Cascadia Mono"),
        QStringLiteral("DejaVu Sans Mono"),      QStringLiteral("Noto Sans Mono"),
        QStringLiteral("Liberation Mono"),       QStringLiteral("Ubuntu Mono"),
        QStringLiteral("Monospace")};
    const QStringList families = QFontDatabase::families();
    for (const QString &family : preferredMono) {
        if (families.contains(family, Qt::CaseInsensitive)) {
            mono.setFamily(family);
            mono.setStyleHint(QFont::Monospace);
            break;
        }
    }
    mono.setPointSize(11);
    m_terminal->setTerminalFont(mono);
    root->addWidget(m_terminal, 1);

    connect(m_closeButton, &QToolButton::clicked, this, &TerminalPanel::closeRequested);

    // QTermWidget ships its color schemes as data files next to the library prefix. In the
    // AppImage they live under usr/share/qtermwidget6/color-schemes; register the bundled
    // directory before the first setColorScheme() call so Light/Dark themes apply.
    const QString appDir = QCoreApplication::applicationDirPath();
    const QStringList schemeCandidates = {
        QDir(appDir + QStringLiteral("/share/qtermwidget6/color-schemes")).absolutePath(),
        QDir(appDir + QStringLiteral("/../share/qtermwidget6/color-schemes")).absolutePath(),
        QDir(appDir + QStringLiteral("/../qtermwidget6/color-schemes")).absolutePath(),
        QStringLiteral("/usr/share/qtermwidget6/color-schemes"),
        QStringLiteral("/usr/local/share/qtermwidget6/color-schemes"),
    };
    for (const QString &candidate : schemeCandidates) {
        if (QFileInfo::exists(candidate + QStringLiteral("/DarkPastels.colorscheme"))) {
            QTermWidget::addCustomColorSchemeDir(candidate);
            break;
        }
    }

    retranslateUi();
    applyTheme(true);
}

TerminalPanel::~TerminalPanel() = default;

void TerminalPanel::retranslateUi() {
    if (m_titleLabel) {
        m_titleLabel->setText(tr("Terminal"));
    }
    if (m_closeButton) {
        m_closeButton->setText(QStringLiteral("×"));
        m_closeButton->setToolTip(tr("Close terminal"));
        m_closeButton->setAccessibleName(tr("Close terminal"));
    }
}

void TerminalPanel::changeEvent(QEvent *event) {
    if (event && event->type() == QEvent::LanguageChange) {
        retranslateUi();
    }
    QWidget::changeEvent(event);
}

void TerminalPanel::applyTheme(bool dark) {
    m_dark = dark;
    const QVariantMap t = dark ? ThemeTokens::darkTokens() : ThemeTokens::lightTokens();
    const QColor chrome = tokenColor(t, QStringLiteral("chromeBg"), QColor(QStringLiteral("#0E1629")));
    const QColor textPrimary =
        tokenColor(t, QStringLiteral("textPrimary"), QColor(QStringLiteral("#F8FAFC")));
    const QColor textMuted =
        tokenColor(t, QStringLiteral("textMuted"), QColor(QStringLiteral("#8A97B0")));
    const QColor hairline =
        tokenColor(t, QStringLiteral("hairline"), QColor(QStringLiteral("#14FFFFFF")));
    const QColor terminalBg =
        tokenColor(t, QStringLiteral("terminalBg"), QColor(QStringLiteral("#070D1A")));
    const QColor terminalFg =
        tokenColor(t, QStringLiteral("terminalFg"), QColor(QStringLiteral("#F8FAFC")));

    setStyleSheet(QStringLiteral("QWidget#OneAgentTerminalHeader { background-color: %1; "
                                 "border-top: 1px solid %2; border-bottom: 1px solid %2; }"
                                 "QLabel#OneAgentTerminalTitle { color: %3; font-size: 12px; "
                                 "font-weight: 600; }"
                                 "QToolButton#OneAgentTerminalClose { color: %4; border: none; "
                                 "border-radius: 6px; font-size: 15px; }"
                                 "QToolButton#OneAgentTerminalClose:hover { color: %3; "
                                 "background-color: %2; }")
                      .arg(cssColor(chrome), cssColor(hairline), cssColor(textPrimary),
                           cssColor(textMuted)));

    QPalette palette = m_terminal->palette();
    palette.setColor(QPalette::Base, terminalBg);
    palette.setColor(QPalette::Window, terminalBg);
    palette.setColor(QPalette::Text, terminalFg);
    palette.setColor(QPalette::WindowText, terminalFg);
    m_terminal->setPalette(palette);
    m_terminal->setColorScheme(dark ? QStringLiteral("DarkPastels") : QStringLiteral("BlackOnWhite"));
}

void TerminalPanel::ensureStarted(const QString &workingDirectory) {
    m_pendingWorkingDirectory = workingDirectory;
    if (m_started) {
        return;
    }
    QString shell = qEnvironmentVariable("SHELL");
    if (shell.isEmpty() || !QFileInfo(shell).isExecutable()) {
        shell = QStringLiteral("/bin/bash");
    }
    m_terminal->setShellProgram(shell);
    m_terminal->setArgs(QStringList());
    if (!workingDirectory.isEmpty() && QFileInfo(workingDirectory).isDir()) {
        m_terminal->setWorkingDirectory(workingDirectory);
    }
    m_terminal->startShellProgram();
    m_started = true;
    if (OA_DIAG_ENABLED) {
        QJsonObject extra;
        extra.insert(QStringLiteral("shell"), shell);
        Diagnostics::instance()->recordEvent(QStringLiteral("linux.terminal"),
                                             QStringLiteral("terminal.start"),
                                             Diagnostics::instance()->newTraceId(), 0, 0, 0,
                                             QString(), extra);
    }
}
