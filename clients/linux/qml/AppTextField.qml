import QtQuick
import QtQuick.Controls

TextField {
    id: root
    readonly property var t: theme.tokens

    implicitHeight: 30
    leftPadding: 8
    rightPadding: 8
    topPadding: 0
    bottomPadding: 0
    verticalAlignment: TextInput.AlignVCenter
    color: t.textPrimary
    placeholderTextColor: t.textMuted
    font.pixelSize: t.fontSizeSmall
    font.family: "monospace"
    selectByMouse: true

    background: Rectangle {
        radius: t.radiusControl
        color: t.wellBg
        border.width: 1
        border.color: root.activeFocus ? t.accent : t.hairlineStrong
    }
}
