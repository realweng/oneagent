import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: composer
    readonly property var t: theme.tokens
    property bool running: false
    property string driverLabel: "Claude Code"
    property string branchLabel: ""

    color: t.windowBg
    implicitHeight: composerCard.implicitHeight + t.spaceSm + t.spaceMd

    function submit() {
        if (app.connected && app.activeThreadId.length > 0 && input.text.trim().length > 0) {
            app.sendPrompt(input.text)
            input.text = ""
        }
    }

    Rectangle {
        id: composerCard
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: t.spaceLg
        anchors.rightMargin: t.spaceLg
        anchors.bottomMargin: t.spaceMd
        implicitHeight: composerColumn.implicitHeight + 16
        radius: t.radiusCard
        color: t.cardBg
        border.width: 1
        border.color: input.activeFocus ? t.accent : t.hairlineStrong

        ColumnLayout {
            id: composerColumn
            x: 12
            y: 8
            width: parent.width - 24
            spacing: 6

            TextArea {
                id: input
                Layout.fillWidth: true
                Layout.preferredHeight: 46
                leftPadding: 6
                rightPadding: 6
                topPadding: 5
                bottomPadding: 5
                placeholderText: qsTr("Describe what you want to build…")
                placeholderTextColor: t.textMuted
                color: t.textPrimary
                font.pixelSize: t.fontSizeBody
                wrapMode: TextEdit.Wrap
                selectByMouse: true
                enabled: app.connected && app.activeThreadId.length > 0
                background: Rectangle {
                    color: "transparent"
                    border.width: 0
                }
                Keys.onPressed: function (event) {
                    if (event.key === Qt.Key_Return && (event.modifiers & Qt.ControlModifier)) {
                        composer.submit()
                        event.accepted = true
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: t.spaceSm

                Chip {
                    label: composer.driverLabel
                    mono: true
                    fg: t.accent
                    bg: t.accentSoft
                }
                Chip {
                    visible: composer.branchLabel.length > 0
                    label: composer.branchLabel
                    mono: true
                    fg: t.textSecondary
                    bg: t.wellBg
                    outlined: true
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTr("Ctrl+Enter to send")
                    color: t.textMuted
                    font.pixelSize: t.fontSizeCaption
                    elide: Text.ElideRight
                }
                ActionButton {
                    visible: composer.running
                    text: qsTr("Stop")
                    variant: "danger"
                    compact: true
                    iconName: "stop"
                    onClicked: app.cancelTurn()
                }
                ActionButton {
                    text: qsTr("Send")
                    variant: "primary"
                    compact: true
                    iconName: "arrowRight"
                    enabled: app.connected && app.activeThreadId.length > 0 && input.text.trim().length > 0
                    onClicked: composer.submit()
                }
            }
        }
    }
}
