import QtQuick
import QtQuick.Controls

TextField {
    id: root
    readonly property var t: theme.tokens

    implicitHeight: 28
    implicitWidth: 224
    leftPadding: 27
    rightPadding: 28
    topPadding: 0
    bottomPadding: 0
    verticalAlignment: TextInput.AlignVCenter
    color: t.textPrimary
    placeholderTextColor: t.textMuted
    font.pixelSize: t.fontSizeSmall
    selectByMouse: true
    hoverEnabled: true

    background: Rectangle {
        radius: t.radiusControl
        color: root.activeFocus ? t.cardBg : t.wellBg
        border.width: 1
        border.color: root.activeFocus ? t.accent : t.hairlineStrong

        Icon {
            x: 8
            anchors.verticalCenter: parent.verticalCenter
            name: "search"
            iconSize: 14
            color: root.activeFocus ? t.accent : t.textMuted
        }
        IconButton {
            anchors.right: parent.right
            anchors.rightMargin: 3
            anchors.verticalCenter: parent.verticalCenter
            visible: root.text.length > 0
            iconName: "close"
            buttonSize: 22
            text: ""
            onClicked: {
                root.text = ""
                root.forceActiveFocus()
            }
        }
    }

    Keys.onEscapePressed: root.text = ""
}
