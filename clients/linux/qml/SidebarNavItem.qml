import QtQuick
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens
    property string iconName: "folder"
    property string label: ""
    property int badgeCount: 0
    property bool active: false
    signal clicked()

    implicitHeight: 34
    radius: t.radiusControl
    color: active ? t.accentSoft : (mouse.containsMouse ? t.elevatedHoverBg : "transparent")

    Rectangle {
        visible: root.active
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: 3
        height: 18
        radius: 1.5
        color: t.accent
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.rightMargin: 10
        spacing: 10

        Icon {
            name: root.iconName
            iconSize: 15
            color: root.active ? t.accent : (mouse.containsMouse ? t.textPrimary : t.textSecondary)
        }
        Text {
            Layout.fillWidth: true
            text: root.label
            color: root.active ? t.textPrimary : t.textSecondary
            font.pixelSize: 13
            font.weight: root.active ? Font.Medium : Font.Normal
            elide: Text.ElideRight
        }
        Rectangle {
            visible: root.badgeCount > 0
            implicitHeight: 18
            implicitWidth: Math.max(18, badgeText.implicitWidth + 10)
            radius: height / 2
            color: root.active ? t.accent : t.warningSoft
            Text {
                id: badgeText
                anchors.centerIn: parent
                text: root.badgeCount > 99 ? "99+" : String(root.badgeCount)
                color: root.active ? t.onAccent : t.warning
                font.pixelSize: 10
                font.bold: true
                font.family: "monospace"
            }
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
