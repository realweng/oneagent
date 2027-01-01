import QtQuick
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens
    property string label: ""
    property bool active: false
    property bool pill: false
    property string badge: ""
    signal clicked()

    implicitHeight: 26
    implicitWidth: labelText.implicitWidth + (badge.length > 0 ? badgeText.implicitWidth + 10 : 0) + 20
    radius: pill ? height / 2 : t.radiusChip
    color: active ? t.accentSoft : (mouse.containsMouse ? t.elevatedHoverBg : "transparent")
    border.width: active ? 1 : 0
    border.color: active ? t.accent : t.hairline

    RowLayout {
        anchors.centerIn: parent
        spacing: 5

        Text {
            id: labelText
            Layout.alignment: Qt.AlignVCenter
            text: root.label
            color: root.active ? t.accent : (mouse.containsMouse ? t.textPrimary : t.textSecondary)
            font.pixelSize: t.fontSizeSmall
            font.weight: root.active ? Font.DemiBold : Font.Normal
        }
        Rectangle {
            visible: root.badge.length > 0
            Layout.alignment: Qt.AlignVCenter
            implicitHeight: 16
            implicitWidth: badgeText.implicitWidth + 10
            radius: height / 2
            color: root.active ? t.accent : t.wellBg
            Text {
                id: badgeText
                anchors.centerIn: parent
                text: root.badge
                color: root.active ? t.onAccent : t.textMuted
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
