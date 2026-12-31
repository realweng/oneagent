#pragma once

#include <QObject>
#include <QVariantMap>

/// ThemeTokens exposes the shared v3.1 Light (Daylight Slate) / Dark (Obsidian Navy)
/// design tokens to QML as `theme.tokens.<tokenName>`.
class ThemeTokens : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool dark READ dark WRITE setDark NOTIFY changed)
    Q_PROPERTY(QVariantMap tokens READ tokens NOTIFY changed)
    Q_PROPERTY(QVariantMap lightTokens READ lightTokens CONSTANT)
    Q_PROPERTY(QVariantMap darkTokens READ darkTokens CONSTANT)
    Q_PROPERTY(QString mode READ mode NOTIFY changed)

public:
    explicit ThemeTokens(QObject *parent = nullptr);

    bool dark() const { return m_dark; }
    void setDark(bool dark);
    QString mode() const { return m_dark ? QStringLiteral("dark") : QStringLiteral("light"); }

    QVariantMap tokens() const { return m_dark ? darkTokens() : lightTokens(); }
    static QVariantMap lightTokens();
    static QVariantMap darkTokens();

Q_SIGNALS:
    void changed();

private:
    bool m_dark = true;
};
