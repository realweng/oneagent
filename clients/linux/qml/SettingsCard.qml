import QtQuick
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens
    default property alias content: cardLayout.data

    Layout.fillWidth: true
    implicitHeight: cardLayout.implicitHeight + 28
    radius: t.radiusCard
    color: t.cardBg
    border.width: 1
    border.color: t.hairlineStrong

    ColumnLayout {
        id: cardLayout
        x: 14
        y: 14
        width: parent.width - 28
        spacing: t.spaceSm
    }
}
