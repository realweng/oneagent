import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens

    color: t.windowBg

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Top bar (44px)
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: t.topBarHeight
            color: t.chromeBg

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                color: t.hairline
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: t.spaceLg
                anchors.rightMargin: t.spaceLg
                spacing: t.spaceSm

                Rectangle {
                    implicitWidth: 22
                    implicitHeight: 22
                    radius: 6
                    color: t.accent

                    Text {
                        anchors.centerIn: parent
                        text: "OA"
                        color: t.onAccent
                        font.pixelSize: 10
                        font.bold: true
                    }
                }
                Text {
                    text: "OneAgent"
                    color: t.textPrimary
                    font.pixelSize: 15
                    font.bold: true
                }
                Rectangle {
                    implicitWidth: 1
                    implicitHeight: 16
                    color: t.hairlineStrong
                }
                Text {
                    Layout.fillWidth: true
                    text: app.activeWorkspaceName.length > 0 ? app.activeWorkspaceName : qsTr("No workspace")
                    color: t.textSecondary
                    font.pixelSize: t.fontSizeSmall
                    elide: Text.ElideRight
                }
                Rectangle {
                    implicitWidth: 8
                    implicitHeight: 8
                    radius: 4
                    color: app.connected ? t.success : t.danger
                }
                Text {
                    text: app.connected ? qsTr("Connected") : qsTr("Offline")
                    color: t.textMuted
                    font.pixelSize: t.fontSizeSmall
                }
                ActionButton {
                    text: qsTr("Terminal")
                    compact: true
                    variant: app.terminalVisible ? "secondary" : "ghost"
                    onClicked: app.toggleTerminal()
                }
                ActionButton {
                    text: qsTr("Refresh")
                    compact: true
                    variant: "ghost"
                    enabled: app.connected
                    onClicked: app.refreshAll()
                }
                ActionButton {
                    text: qsTr("Settings")
                    compact: true
                    variant: "ghost"
                    onClicked: settingsSheet.open()
                }
            }
        }

        // Error banner
        Rectangle {
            visible: app.errorBanner.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? 38 : 0
            color: t.dangerSoft

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: t.spaceLg
                anchors.rightMargin: t.spaceSm
                spacing: t.spaceSm

                Text {
                    Layout.fillWidth: true
                    text: app.errorBanner
                    color: t.danger
                    font.pixelSize: t.fontSizeSmall
                    elide: Text.ElideRight
                }
                ActionButton {
                    text: qsTr("Dismiss")
                    compact: true
                    variant: "ghost"
                    onClicked: app.clearError()
                }
            }
        }

        // Workbench: sidebar | conversation | inspector
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            Sidebar {
                Layout.preferredWidth: t.sidebarWidth
                Layout.fillHeight: true
            }
            Rectangle {
                Layout.preferredWidth: 1
                Layout.fillHeight: true
                color: t.hairline
            }
            Conversation {
                Layout.fillWidth: true
                Layout.fillHeight: true
            }
            Rectangle {
                Layout.preferredWidth: 1
                Layout.fillHeight: true
                color: t.hairline
            }
            Inspector {
                Layout.preferredWidth: t.inspectorWidth
                Layout.fillHeight: true
            }
        }
    }

    SettingsSheet {
        id: settingsSheet
    }
}
