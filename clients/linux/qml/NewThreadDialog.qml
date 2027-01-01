import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Popup {
    id: root
    readonly property var t: theme.tokens
    property string driverId: "claude"
    property bool worktreeEnabled: false
    signal created()

    modal: true
    focus: true
    padding: 0
    width: Math.min(460, Overlay.overlay ? Overlay.overlay.width - 48 : 460)
    height: root.worktreeEnabled ? 404 : 344
    x: Overlay.overlay ? Math.round((Overlay.overlay.width - width) / 2) : 0
    y: Overlay.overlay ? Math.round((Overlay.overlay.height - height) / 2) : 0
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    function openDialog() {
        titleField.text = ""
        branchField.text = ""
        driverId = "claude"
        worktreeEnabled = false
        open()
        titleField.forceActiveFocus()
    }

    function submit() {
        if (!app.connected) {
            return
        }
        app.createThreadWithOptions(titleField.text, driverId, worktreeEnabled, branchField.text)
        created()
        close()
    }

    background: Rectangle {
        color: t.cardBg
        radius: t.radiusCard
        border.width: 1
        border.color: t.hairlineStrong
    }

    contentItem: ColumnLayout {
        anchors.fill: parent
        anchors.margins: 20
        spacing: t.spaceMd

        RowLayout {
            Layout.fillWidth: true
            spacing: t.spaceSm
            Icon {
                name: "plus"
                iconSize: 16
                color: t.accent
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("New Thread")
                color: t.textPrimary
                font.pixelSize: 16
                font.weight: Font.DemiBold
            }
            IconButton {
                iconName: "close"
                buttonSize: 26
                text: qsTr("Close")
                onClicked: root.close()
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4
            Text {
                text: qsTr("Title")
                color: t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.bold: true
            }
            AppTextField {
                id: titleField
                Layout.fillWidth: true
                placeholderText: qsTr("Thread title")
                onAccepted: {
                    if (app.connected) {
                        root.submit()
                    }
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 6
            Text {
                text: qsTr("CLI Driver")
                color: t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.bold: true
            }
            RowLayout {
                spacing: t.spaceSm
                SegmentButton {
                    label: "Claude Code"
                    active: root.driverId === "claude"
                    onClicked: root.driverId = "claude"
                }
                SegmentButton {
                    label: "Codex"
                    active: root.driverId === "codex"
                    onClicked: root.driverId = "codex"
                }
                SegmentButton {
                    label: "Kimi CLI"
                    active: root.driverId === "kimi"
                    onClicked: root.driverId = "kimi"
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 6

            RowLayout {
                Layout.fillWidth: true
                spacing: t.spaceSm

                Rectangle {
                    implicitWidth: 18
                    implicitHeight: 18
                    radius: 5
                    color: root.worktreeEnabled ? t.accent : t.wellBg
                    border.width: 1
                    border.color: root.worktreeEnabled ? t.accent : t.hairlineStrong
                    Icon {
                        visible: root.worktreeEnabled
                        anchors.centerIn: parent
                        name: "check"
                        iconSize: 12
                        color: t.onAccent
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.worktreeEnabled = !root.worktreeEnabled
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1
                    Text {
                        text: qsTr("Isolate in a git worktree")
                        color: t.textPrimary
                        font.pixelSize: t.fontSizeSmall
                        font.weight: Font.Medium
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Create a dedicated branch for this thread and enable merge/remove controls.")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeCaption
                        wrapMode: Text.Wrap
                    }
                }
            }

            AppTextField {
                id: branchField
                visible: root.worktreeEnabled
                Layout.fillWidth: true
                placeholderText: qsTr("Branch name (optional, e.g. wt/auth-refactor)")
                onAccepted: {
                    if (app.connected) {
                        root.submit()
                    }
                }
            }
        }

        Item {
            Layout.fillHeight: true
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: t.spaceSm
            Item {
                Layout.fillWidth: true
            }
            ActionButton {
                text: qsTr("Cancel")
                compact: true
                variant: "ghost"
                onClicked: root.close()
            }
            ActionButton {
                text: qsTr("Create Thread")
                compact: true
                variant: "primary"
                iconName: "plus"
                enabled: app.connected
                onClicked: root.submit()
            }
        }
    }
}
