import QtQuick

Rectangle {
    id: root
    readonly property var t: theme.tokens
    property string label: ""
    property color fg: t.textSecondary
    property color bg: t.elevatedHoverBg
    property bool mono: false
    property bool outlined: false
    property bool uppercase: false

    implicitHeight: 20
    implicitWidth: chipText.implicitWidth + (outlined ? 14 : 14)
    width: implicitWidth
    height: implicitHeight
    radius: height / 2
    color: bg
    border.width: outlined ? 1 : 0
    border.color: t.hairlineStrong

    Text {
        id: chipText
        anchors.centerIn: parent
        text: root.label
        color: root.fg
        font.pixelSize: t.fontSizeCaption
        font.family: root.mono ? "monospace" : font.family
        font.bold: true
        font.capitalization: root.uppercase ? Font.AllUppercase : Font.MixedCase
        font.letterSpacing: root.uppercase ? 0.4 : 0
    }
}
