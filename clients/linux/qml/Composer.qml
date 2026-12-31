import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: composer
    property bool running: false
    readonly property var t: theme.tokens

    color: t.chromeBg
    implicitHeight: 104

    function submit() {
        if (app.connected && app.activeThreadId.length > 0 && input.text.trim().length > 0) {
            app.sendPrompt(input.text)
            input.text = ""
        }
    }

    Rectangle {
        anchors.top: parent.top
        width: parent.width
        height: 1
        color: t.hairline
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: t.spaceLg
        anchors.rightMargin: t.spaceLg
        anchors.topMargin: t.spaceSm
        anchors.bottomMargin: t.spaceSm
        spacing: t.spaceXs

        RowLayout {
            Layout.fillWidth: true
            spacing: t.spaceSm

            TextArea {
                id: input
                Layout.fillWidth: true
                Layout.preferredHeight: 56
                placeholderText: qsTr("Describe what you want to build…")
                placeholderTextColor: t.textMuted
                color: t.textPrimary
                font.pixelSize: t.fontSizeBody
                wrapMode: TextEdit.Wrap
                selectByMouse: true
                enabled: app.connected && app.activeThreadId.length > 0
                background: Rectangle {
                    color: t.wellBg
                    radius: t.radiusControl
                    border.width: 1
                    border.color: input.activeFocus ? t.accent : t.hairlineStrong
                }
                Keys.onPressed: function (event) {
                    if (event.key === Qt.Key_Return && (event.modifiers & Qt.ControlModifier)) {
                        composer.submit()
                        event.accepted = true
                    }
                }
            }

            ColumnLayout {
                spacing: t.spaceXs

                ActionButton {
                    text: qsTr("Send")
                    variant: "primary"
                    compact: true
                    enabled: app.connected && app.activeThreadId.length > 0 && input.text.trim().length > 0
                    onClicked: composer.submit()
                }
                ActionButton {
                    visible: composer.running
                    text: qsTr("Stop")
                    variant: "danger"
                    compact: true
                    onClicked: app.cancelTurn()
                }
            }
        }

        Text {
            Layout.fillWidth: true
            text: qsTr("Ctrl+Enter to send")
            color: t.textMuted
            font.pixelSize: t.fontSizeSmall
        }
    }
}
