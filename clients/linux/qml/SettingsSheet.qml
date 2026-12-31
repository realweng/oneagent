import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Popup {
    id: sheet
    readonly property var t: theme.tokens

    modal: true
    focus: true
    padding: 0
    width: Math.min(580, Overlay.overlay ? Overlay.overlay.width - 48 : 580)
    height: Math.min(580, Overlay.overlay ? Overlay.overlay.height - 48 : 580)
    x: Overlay.overlay ? Math.round((Overlay.overlay.width - width) / 2) : 0
    y: Overlay.overlay ? Math.round((Overlay.overlay.height - height) / 2) : 0
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    background: Rectangle {
        color: t.cardBg
        radius: t.radiusCard
        border.width: 1
        border.color: t.hairlineStrong
    }

    contentItem: ColumnLayout {
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceXl
            Layout.rightMargin: t.spaceMd
            Layout.topMargin: t.spaceLg
            Layout.bottomMargin: t.spaceMd
            spacing: t.spaceSm

            Text {
                Layout.fillWidth: true
                text: qsTr("Settings")
                color: t.textPrimary
                font.pixelSize: 18
                font.bold: true
            }
            ActionButton {
                text: qsTr("Close")
                compact: true
                variant: "ghost"
                onClicked: sheet.close()
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: t.hairline
        }

        ScrollView {
            id: settingsScroll
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: t.spaceXl
            Layout.rightMargin: t.spaceXl
            Layout.topMargin: t.spaceMd
            Layout.bottomMargin: t.spaceLg
            clip: true
            contentWidth: availableWidth
            contentHeight: settingsColumn.implicitHeight
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

            ColumnLayout {
                id: settingsColumn
                width: settingsScroll.availableWidth
                spacing: t.spaceLg

                // Appearance
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: t.spaceXs

                    Text {
                        text: qsTr("Appearance")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        font.bold: true
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: t.spaceSm

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Theme")
                            color: t.textSecondary
                            font.pixelSize: t.fontSizeBody
                        }
                        ActionButton {
                            text: qsTr("Light")
                            compact: true
                            variant: app.themeMode === "light" ? "primary" : "secondary"
                            onClicked: app.setThemeMode("light")
                        }
                        ActionButton {
                            text: qsTr("Dark")
                            compact: true
                            variant: app.themeMode === "dark" ? "primary" : "secondary"
                            onClicked: app.setThemeMode("dark")
                        }
                    }
                }

                // Language
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: t.spaceXs

                    Text {
                        text: qsTr("Language")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        font.bold: true
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: t.spaceSm

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Interface language")
                            color: t.textSecondary
                            font.pixelSize: t.fontSizeBody
                        }
                        ActionButton {
                            text: qsTr("English")
                            compact: true
                            variant: app.language === "en_US" ? "primary" : "secondary"
                            onClicked: app.setLanguage("en_US")
                        }
                        ActionButton {
                            text: qsTr("简体中文")
                            compact: true
                            variant: app.language === "zh_CN" ? "primary" : "secondary"
                            onClicked: app.setLanguage("zh_CN")
                        }
                    }
                }

                // Workspace
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: t.spaceXs

                    Text {
                        text: qsTr("Workspace")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        font.bold: true
                    }
                    Text {
                        Layout.fillWidth: true
                        text: app.activeWorkspacePath.length > 0
                              ? app.activeWorkspacePath
                              : qsTr("No workspace selected")
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeSmall
                        elide: Text.ElideMiddle
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: t.spaceSm

                        TextField {
                            id: settingsWorkspaceField
                            Layout.fillWidth: true
                            Layout.preferredHeight: 32
                            placeholderText: qsTr("Workspace path")
                            color: t.textPrimary
                            placeholderTextColor: t.textMuted
                            font.pixelSize: t.fontSizeSmall
                            selectByMouse: true
                            background: Rectangle {
                                color: t.wellBg
                                radius: t.radiusControl
                                border.width: 1
                                border.color: settingsWorkspaceField.activeFocus ? t.accent : t.hairlineStrong
                            }
                        }
                        ActionButton {
                            text: qsTr("Add Workspace")
                            compact: true
                            variant: "primary"
                            enabled: settingsWorkspaceField.text.trim().length > 0
                            onClicked: {
                                app.addWorkspace(settingsWorkspaceField.text)
                                settingsWorkspaceField.text = ""
                            }
                        }
                    }
                }

                // Skills
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: t.spaceXs

                    Text {
                        text: qsTr("Skills")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        font.bold: true
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: t.spaceSm

                        Text {
                            Layout.fillWidth: true
                            text: app.skillStatus && app.skillStatus.locked
                                  ? (app.skillStatus.valid ? qsTr("Locked and verified") : qsTr("Locked with drift"))
                                  : qsTr("Unlocked")
                            color: t.textSecondary
                            font.pixelSize: t.fontSizeBody
                            elide: Text.ElideRight
                        }
                        ActionButton {
                            text: qsTr("Lock Skills")
                            compact: true
                            variant: "secondary"
                            enabled: app.connected
                            onClicked: app.lockSkills()
                        }
                        ActionButton {
                            text: qsTr("Verify Skills")
                            compact: true
                            variant: "secondary"
                            enabled: app.connected
                            onClicked: app.verifySkills()
                        }
                    }
                }

                // Diagnostics
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: t.spaceXs

                    Text {
                        text: qsTr("Diagnostics")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        font.bold: true
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: t.spaceSm

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Debug diagnostics")
                            color: t.textSecondary
                            font.pixelSize: t.fontSizeBody
                        }
                        ActionButton {
                            text: app.debugEnabled ? qsTr("Disable debug") : qsTr("Enable debug")
                            compact: true
                            variant: app.debugEnabled ? "primary" : "secondary"
                            onClicked: app.setDebugEnabled(!app.debugEnabled)
                        }
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Writes structured diagnostics to linux-debug.jsonl. Restart the daemon with --debug to capture daemon logs.")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        wrapMode: Text.Wrap
                    }
                    Text {
                        Layout.fillWidth: true
                        text: app.diagnosticsLogPath
                        color: t.textSecondary
                        font.family: "monospace"
                        font.pixelSize: t.fontSizeSmall
                        elide: Text.ElideMiddle
                    }
                }

                // About
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: t.spaceXs

                    Text {
                        text: qsTr("About")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        font.bold: true
                    }
                    Text {
                        text: qsTr("OneAgent Linux")
                        color: t.textPrimary
                        font.pixelSize: t.fontSizeBody
                        font.bold: true
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Qt 6 native workbench · local UDS IPC · dynamically linked Qt (LGPL v3)")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        wrapMode: Text.Wrap
                    }
                }
            }
        }
    }
}
