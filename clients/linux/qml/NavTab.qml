import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Button {
    id: root
    readonly property var t: theme.tokens
    property bool active: false
    property int badgeCount: 0

    implicitHeight: t.topBarHeight
    implicitWidth: tabContent.implicitWidth + 24
    leftPadding: 12
    rightPadding: 12
    topPadding: 0
    bottomPadding: 0
    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    Accessible.role: Accessible.PageTab
    Accessible.name: text
    Accessible.selected: active

    background: Rectangle {
        color: root.hovered ? t.elevatedHoverBg : "transparent"
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.leftMargin: 4
            anchors.rightMargin: 4
            height: 2
            radius: 1
            color: t.accent
            visible: root.active
        }
        Rectangle {
            anchors.fill: parent
            anchors.margins: 4
            radius: t.radiusChip
            color: "transparent"
            border.width: root.activeFocus ? 2 : 0
            border.color: t.focusGlow
        }
    }

    contentItem: RowLayout {
        id: tabContent
        spacing: 6
        Text {
            text: root.text
            color: root.active ? t.textPrimary : t.textSecondary
            font.pixelSize: 13
            font.weight: root.active ? Font.Medium : Font.Normal
        }
        Rectangle {
            visible: root.badgeCount > 0
            implicitHeight: 18
            implicitWidth: Math.max(18, badgeText.implicitWidth + 10)
            radius: height / 2
            color: root.active ? t.accentSoft : t.warningSoft
            Text {
                id: badgeText
                anchors.centerIn: parent
                text: root.badgeCount > 99 ? "99+" : String(root.badgeCount)
                color: root.active ? t.accent : t.warning
                font.pixelSize: 10
                font.bold: true
                font.family: "monospace"
            }
        }
    }
}
