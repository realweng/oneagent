#include "MainWindow.h"

#include "AppController.h"
#include "Diagnostics.h"
#include "TerminalPanel.h"
#include "ThemeTokens.h"

#include <QColor>
#include <QDebug>
#include <QEvent>
#include <QIcon>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQmlError>
#include <QQuickWidget>
#include <QSplitter>
#include <QUrl>
#include <QVariantMap>
#include <QWindow>

MainWindow::MainWindow(QWidget *parent) : QMainWindow(parent) {
    // Frameless window with in-bar caption buttons (44px top bar, matching Windows/design 03).
    setWindowFlags(windowFlags() | Qt::FramelessWindowHint);
    setWindowTitle(QStringLiteral("OneAgent — Workbench"));
    QIcon icon = QIcon::fromTheme(QStringLiteral("oneagent"));
    if (icon.isNull()) {
        icon = QIcon(QStringLiteral(":/brand/app-icon-128.png"));
    }
    setWindowIcon(icon);
    resize(1360, 860);
    setMinimumSize(1080, 680);

    m_theme = new ThemeTokens(this);
    m_controller = new AppController(this);
    m_controller->setTheme(m_theme);

    m_splitter = new QSplitter(Qt::Vertical, this);
    m_splitter->setChildrenCollapsible(false);
    m_splitter->setHandleWidth(1);

    m_quickWidget = new QQuickWidget(m_splitter);
    m_quickWidget->setResizeMode(QQuickWidget::SizeRootObjectToView);
    m_quickWidget->setFocusPolicy(Qt::StrongFocus);
    m_quickWidget->rootContext()->setContextProperty(QStringLiteral("app"), m_controller);
    m_quickWidget->rootContext()->setContextProperty(QStringLiteral("theme"), m_theme);

    m_terminal = new TerminalPanel(m_splitter);
    m_terminal->hide();

    m_splitter->addWidget(m_quickWidget);
    m_splitter->addWidget(m_terminal);
    m_splitter->setStretchFactor(0, 1);
    m_splitter->setStretchFactor(1, 0);
    m_splitter->setSizes({860, 0});
    setCentralWidget(m_splitter);

    connect(m_controller, &AppController::terminalVisibilityRequested, this,
            &MainWindow::onTerminalVisibilityRequested);
    connect(m_terminal, &TerminalPanel::closeRequested, this,
            [this]() { m_controller->setTerminalVisible(false); });
    connect(m_theme, &ThemeTokens::changed, this, &MainWindow::onThemeChanged);
    connect(m_controller, &AppController::windowMinimizeRequested, this,
            [this]() { showMinimized(); });
    connect(m_controller, &AppController::windowMaximizeToggleRequested, this, [this]() {
        if (isMaximized()) {
            showNormal();
        } else {
            showMaximized();
        }
        syncWindowMaximized();
    });
    connect(m_controller, &AppController::windowCloseRequested, this, &QWidget::close);
    connect(m_controller, &AppController::windowMoveRequested, this, [this]() {
        if (isMaximized() || !windowHandle()) {
            return;
        }
        windowHandle()->startSystemMove();
    });
    connect(m_controller, &AppController::windowResizeRequested, this, [this](int edgeMask) {
        if (isMaximized() || !windowHandle()) {
            return;
        }
        Qt::Edges edges;
        if (edgeMask & 1) {
            edges |= Qt::LeftEdge;
        }
        if (edgeMask & 2) {
            edges |= Qt::TopEdge;
        }
        if (edgeMask & 4) {
            edges |= Qt::RightEdge;
        }
        if (edgeMask & 8) {
            edges |= Qt::BottomEdge;
        }
        if (edges) {
            windowHandle()->startSystemResize(edges);
        }
    });

    // Initialize the controller (translator, diagnostics, daemon connection) before the QML
    // scene is loaded so the first binding evaluation already uses the selected language.
    m_controller->initialize();
    connect(m_controller, &AppController::languageChanged, this, &MainWindow::onLanguageChanged);
    connect(m_controller, &AppController::activeSectionChanged, this, &MainWindow::updateWindowTitle);

    updateWindowTitle();
    applyChromeTheme();
    loadQml();
}

MainWindow::~MainWindow() = default;

void MainWindow::changeEvent(QEvent *event) {
    QMainWindow::changeEvent(event);
    if (event && event->type() == QEvent::WindowStateChange) {
        syncWindowMaximized();
    }
}

void MainWindow::syncWindowMaximized() {
    if (m_controller) {
        m_controller->setWindowMaximized(isMaximized());
    }
}

void MainWindow::applyChromeTheme() {
    const QVariantMap tokens = m_theme->tokens();
    const QColor windowBg(tokens.value(QStringLiteral("windowBg")).toString());
    const QColor hairline(tokens.value(QStringLiteral("hairlineStrong")).toString());
    if (m_quickWidget) {
        m_quickWidget->setClearColor(windowBg);
    }
    if (m_splitter) {
        m_splitter->setStyleSheet(QStringLiteral("QSplitter::handle { background: %1; }")
                                      .arg(hairline.name(QColor::HexArgb)));
    }
    if (m_terminal) {
        m_terminal->applyTheme(m_theme->dark());
    }
}

void MainWindow::loadQml() {
    if (!m_quickWidget) {
        return;
    }
    m_quickWidget->setSource(QUrl(QStringLiteral("qrc:/qml/Main.qml")));
    if (m_quickWidget->status() == QQuickWidget::Error) {
        for (const QQmlError &error : m_quickWidget->errors()) {
            qCWarning(oaApp) << "QML load error:" << error.toString();
        }
    }
}

void MainWindow::onTerminalVisibilityRequested(bool visible) {
    if (!m_terminal || !m_splitter) {
        return;
    }
    if (visible) {
        m_terminal->applyTheme(m_theme->dark());
        m_terminal->retranslateUi();
        m_terminal->ensureStarted(m_controller->terminalWorkingDirectory());
        m_terminal->show();
        const int total = m_splitter->height();
        int desired = m_theme->tokens().value(QStringLiteral("terminalHeight")).toInt();
        if (desired <= 0) {
            desired = 216;
        }
        if (total > desired + 220) {
            m_splitter->setSizes({total - desired, desired});
        } else {
            m_splitter->setSizes({420, desired});
        }
        m_terminal->setFocus();
    } else {
        m_terminal->hide();
        m_splitter->setSizes({m_splitter->height(), 0});
    }
}

void MainWindow::onThemeChanged() {
    applyChromeTheme();
}

void MainWindow::updateWindowTitle() {
    const QString section = m_controller ? m_controller->activeSection() : QStringLiteral("workbench");
    if (section == QLatin1String("approvals")) {
        setWindowTitle(tr("OneAgent — Approvals & Diagnostics"));
    } else if (section == QLatin1String("worktrees")) {
        setWindowTitle(tr("OneAgent — Worktrees"));
    } else if (section == QLatin1String("settings")) {
        setWindowTitle(tr("OneAgent — Settings"));
    } else {
        setWindowTitle(tr("OneAgent — Workbench"));
    }
}

void MainWindow::onLanguageChanged() {
    updateWindowTitle();
    if (m_terminal) {
        m_terminal->retranslateUi();
    }
    // QML bindings that call qsTr() are re-evaluated automatically when the translator
    // changes (QEvent::LanguageChange). Do not reload Main.qml from here: setSource()
    // destroys the existing QML tree synchronously while the clicked handler that
    // triggered the language switch is still on the stack.
}
