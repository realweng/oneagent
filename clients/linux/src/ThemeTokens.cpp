#include "ThemeTokens.h"

ThemeTokens::ThemeTokens(QObject *parent) : QObject(parent) {}

void ThemeTokens::setDark(bool dark) {
    if (m_dark == dark) {
        return;
    }
    m_dark = dark;
    Q_EMIT changed();
}

QVariantMap ThemeTokens::lightTokens() {
    // Daylight Slate — docs/designs/native-ui-design-guide.md (Qt QML #AARRGGBB for alpha).
    QVariantMap t;
    t.insert(QStringLiteral("windowBg"), QStringLiteral("#F8FAFC"));
    t.insert(QStringLiteral("sidebarTint"), QStringLiteral("#B8F1F5F9"));
    t.insert(QStringLiteral("chromeBg"), QStringLiteral("#F0F8FAFC"));
    t.insert(QStringLiteral("cardBg"), QStringLiteral("#FFFFFF"));
    t.insert(QStringLiteral("wellBg"), QStringLiteral("#F3F6FB"));
    t.insert(QStringLiteral("elevatedHoverBg"), QStringLiteral("#EDF2F8"));
    t.insert(QStringLiteral("selectedBg"), QStringLiteral("#FFFFFF"));
    t.insert(QStringLiteral("hairline"), QStringLiteral("#160F172A"));
    t.insert(QStringLiteral("hairlineStrong"), QStringLiteral("#240F172A"));
    t.insert(QStringLiteral("darkTopHighlight"), QStringLiteral("#00000000"));
    t.insert(QStringLiteral("cardShadow"), QStringLiteral("#0F0F172A"));
    t.insert(QStringLiteral("accent"), QStringLiteral("#4F46E5"));
    t.insert(QStringLiteral("accentHover"), QStringLiteral("#4338CA"));
    t.insert(QStringLiteral("accentSoft"), QStringLiteral("#1A4F46E5"));
    t.insert(QStringLiteral("focusGlow"), QStringLiteral("#244F46E5"));
    t.insert(QStringLiteral("success"), QStringLiteral("#059669"));
    t.insert(QStringLiteral("successSoft"), QStringLiteral("#1C059669"));
    t.insert(QStringLiteral("warning"), QStringLiteral("#B45309"));
    t.insert(QStringLiteral("warningSoft"), QStringLiteral("#1FB45309"));
    t.insert(QStringLiteral("danger"), QStringLiteral("#DC2626"));
    t.insert(QStringLiteral("dangerSoft"), QStringLiteral("#1ADC2626"));
    t.insert(QStringLiteral("textPrimary"), QStringLiteral("#0F172A"));
    t.insert(QStringLiteral("textSecondary"), QStringLiteral("#334155"));
    t.insert(QStringLiteral("textMuted"), QStringLiteral("#5B6B82"));
    t.insert(QStringLiteral("terminalBg"), QStringLiteral("#F8FAFC"));
    t.insert(QStringLiteral("terminalFg"), QStringLiteral("#0F172A"));
    t.insert(QStringLiteral("onAccent"), QStringLiteral("#FFFFFF"));
    t.insert(QStringLiteral("captionButtonPressed"), QStringLiteral("#FFDDE6F0"));
    t.insert(QStringLiteral("captionCloseHover"), QStringLiteral("#FFC42B1C"));
    t.insert(QStringLiteral("captionClosePressed"), QStringLiteral("#FFA32216"));

    t.insert(QStringLiteral("radiusCard"), 12);
    t.insert(QStringLiteral("radiusControl"), 8);
    t.insert(QStringLiteral("radiusChip"), 6);
    t.insert(QStringLiteral("spaceXs"), 4);
    t.insert(QStringLiteral("spaceSm"), 8);
    t.insert(QStringLiteral("spaceMd"), 12);
    t.insert(QStringLiteral("spaceLg"), 16);
    t.insert(QStringLiteral("spaceXl"), 20);
    t.insert(QStringLiteral("topBarHeight"), 44);
    t.insert(QStringLiteral("headerHeight"), 40);
    t.insert(QStringLiteral("sidebarWidth"), 256);
    t.insert(QStringLiteral("inspectorWidth"), 392);
    t.insert(QStringLiteral("terminalHeight"), 216);
    t.insert(QStringLiteral("terminalHeaderHeight"), 34);
    t.insert(QStringLiteral("fontSizeCaption"), 11);
    t.insert(QStringLiteral("fontSizeSmall"), 12);
    t.insert(QStringLiteral("fontSizeBody"), 14);
    t.insert(QStringLiteral("fontSizeTitle"), 14);
    t.insert(QStringLiteral("fontSizeHeading"), 18);
    t.insert(QStringLiteral("fontSizeHero"), 20);
    t.insert(QStringLiteral("radiusPill"), 999);
    return t;
}

QVariantMap ThemeTokens::darkTokens() {
    // Obsidian Navy.
    QVariantMap t;
    t.insert(QStringLiteral("windowBg"), QStringLiteral("#0B1222"));
    t.insert(QStringLiteral("sidebarTint"), QStringLiteral("#D10F172A"));
    t.insert(QStringLiteral("chromeBg"), QStringLiteral("#F20E1629"));
    t.insert(QStringLiteral("cardBg"), QStringLiteral("#131C31"));
    t.insert(QStringLiteral("wellBg"), QStringLiteral("#070D1A"));
    t.insert(QStringLiteral("elevatedHoverBg"), QStringLiteral("#1B2640"));
    t.insert(QStringLiteral("selectedBg"), QStringLiteral("#17223B"));
    t.insert(QStringLiteral("hairline"), QStringLiteral("#14FFFFFF"));
    t.insert(QStringLiteral("hairlineStrong"), QStringLiteral("#24FFFFFF"));
    t.insert(QStringLiteral("darkTopHighlight"), QStringLiteral("#12FFFFFF"));
    t.insert(QStringLiteral("cardShadow"), QStringLiteral("#47000000"));
    t.insert(QStringLiteral("accent"), QStringLiteral("#6366F1"));
    t.insert(QStringLiteral("accentHover"), QStringLiteral("#7578F5"));
    t.insert(QStringLiteral("accentSoft"), QStringLiteral("#296366F1"));
    t.insert(QStringLiteral("focusGlow"), QStringLiteral("#386366F1"));
    t.insert(QStringLiteral("success"), QStringLiteral("#34D399"));
    t.insert(QStringLiteral("successSoft"), QStringLiteral("#2434D399"));
    t.insert(QStringLiteral("warning"), QStringLiteral("#FBBF24"));
    t.insert(QStringLiteral("warningSoft"), QStringLiteral("#29FBBF24"));
    t.insert(QStringLiteral("danger"), QStringLiteral("#F87171"));
    t.insert(QStringLiteral("dangerSoft"), QStringLiteral("#2EF87171"));
    t.insert(QStringLiteral("textPrimary"), QStringLiteral("#F8FAFC"));
    t.insert(QStringLiteral("textSecondary"), QStringLiteral("#CBD5E1"));
    t.insert(QStringLiteral("textMuted"), QStringLiteral("#8A97B0"));
    t.insert(QStringLiteral("terminalBg"), QStringLiteral("#070D1A"));
    t.insert(QStringLiteral("terminalFg"), QStringLiteral("#F8FAFC"));
    t.insert(QStringLiteral("onAccent"), QStringLiteral("#FFFFFF"));
    t.insert(QStringLiteral("captionButtonPressed"), QStringLiteral("#FF24324F"));
    t.insert(QStringLiteral("captionCloseHover"), QStringLiteral("#FFC42B1C"));
    t.insert(QStringLiteral("captionClosePressed"), QStringLiteral("#FFA32216"));

    t.insert(QStringLiteral("radiusCard"), 12);
    t.insert(QStringLiteral("radiusControl"), 8);
    t.insert(QStringLiteral("radiusChip"), 6);
    t.insert(QStringLiteral("spaceXs"), 4);
    t.insert(QStringLiteral("spaceSm"), 8);
    t.insert(QStringLiteral("spaceMd"), 12);
    t.insert(QStringLiteral("spaceLg"), 16);
    t.insert(QStringLiteral("spaceXl"), 20);
    t.insert(QStringLiteral("topBarHeight"), 44);
    t.insert(QStringLiteral("headerHeight"), 40);
    t.insert(QStringLiteral("sidebarWidth"), 256);
    t.insert(QStringLiteral("inspectorWidth"), 392);
    t.insert(QStringLiteral("terminalHeight"), 216);
    t.insert(QStringLiteral("terminalHeaderHeight"), 34);
    t.insert(QStringLiteral("fontSizeCaption"), 11);
    t.insert(QStringLiteral("fontSizeSmall"), 12);
    t.insert(QStringLiteral("fontSizeBody"), 14);
    t.insert(QStringLiteral("fontSizeTitle"), 14);
    t.insert(QStringLiteral("fontSizeHeading"), 18);
    t.insert(QStringLiteral("fontSizeHero"), 20);
    t.insert(QStringLiteral("radiusPill"), 999);
    return t;
}
