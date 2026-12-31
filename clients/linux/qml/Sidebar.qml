import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: sidebar
    readonly property var t: theme.tokens
    property bool addingWorkspace: false
    color: t.sidebarTint

    function threadStatusLabel(status) {
        if (status === "running") {
            return qsTr("Running")
        }
        if (status === "approval_pending") {
            return qsTr("Approval needed")
        }
        if (status === "completed") {
            return qsTr("Completed")
        }
        return qsTr("Idle")
    }

    function threadStatusColor(status) {
        if (status === "running") {
            return t.accent
        }
        if (status === "approval_pending") {
            return t.warning
        }
        if (status === "completed") {
            return t.success
        }
        return t.textMuted
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceSm
            Layout.topMargin: t.spaceMd
            Layout.preferredHeight: 28
            spacing: t.spaceXs

            Text {
                Layout.fillWidth: true
                text: qsTr("Workspaces")
                color: t.textMuted
                font.pixelSize: t.fontSizeSmall
                font.bold: true
            }
            ActionButton {
                text: sidebar.addingWorkspace ? qsTr("Cancel") : qsTr("Add")
                compact: true
                variant: "ghost"
                onClicked: sidebar.addingWorkspace = !sidebar.addingWorkspace
            }
        }

        ColumnLayout {
            visible: sidebar.addingWorkspace
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.bottomMargin: t.spaceSm
            spacing: t.spaceXs

            TextField {
                id: workspaceField
                Layout.fillWidth: true
                placeholderText: qsTr("Workspace path")
                color: t.textPrimary
                placeholderTextColor: t.textMuted
                font.pixelSize: t.fontSizeSmall
                selectByMouse: true
                background: Rectangle {
                    color: t.wellBg
                    radius: t.radiusControl
                    border.width: 1
                    border.color: workspaceField.activeFocus ? t.accent : t.hairlineStrong
                }
                onAccepted: {
                    if (text.trim().length > 0) {
                        app.addWorkspace(text)
                        text = ""
                        sidebar.addingWorkspace = false
                    }
                }
            }
            ActionButton {
                Layout.fillWidth: true
                text: qsTr("Add Workspace")
                compact: true
                variant: "primary"
                enabled: workspaceField.text.trim().length > 0
                onClicked: {
                    app.addWorkspace(workspaceField.text)
                    workspaceField.text = ""
                    sidebar.addingWorkspace = false
                }
            }
        }

        ListView {
            id: workspaceList
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(contentHeight, 128)
            clip: true
            spacing: 2
            model: app.workspaces

            delegate: Rectangle {
                width: workspaceList.width
                height: 38
                color: modelData.id === app.activeWorkspaceId ? t.selectedBg : "transparent"

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: t.spaceMd
                    anchors.rightMargin: t.spaceMd
                    spacing: t.spaceSm

                    Rectangle {
                        implicitWidth: 6
                        implicitHeight: 6
                        radius: 3
                        color: modelData.id === app.activeWorkspaceId ? t.accent : t.textMuted
                    }
                    Text {
                        Layout.fillWidth: true
                        text: modelData.name && modelData.name.length > 0 ? modelData.name : modelData.root_path
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeSmall
                        elide: Text.ElideRight
                    }
                }
                ToolTip.visible: workspaceMouse.containsMouse
                ToolTip.text: modelData.root_path
                MouseArea {
                    id: workspaceMouse
                    anchors.fill: parent
                    hoverEnabled: true
                }
            }
        }

        Text {
            visible: app.workspaces.length === 0 && !sidebar.addingWorkspace
            Layout.leftMargin: t.spaceMd
            Layout.bottomMargin: t.spaceSm
            text: qsTr("No workspaces yet")
            color: t.textMuted
            font.pixelSize: t.fontSizeSmall
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            color: t.hairline
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceSm
            Layout.topMargin: t.spaceMd
            Layout.preferredHeight: 28
            spacing: t.spaceXs

            Text {
                Layout.fillWidth: true
                text: qsTr("Threads")
                color: t.textMuted
                font.pixelSize: t.fontSizeSmall
                font.bold: true
            }
            ActionButton {
                text: qsTr("New Thread")
                compact: true
                variant: "ghost"
                enabled: app.connected
                onClicked: app.createThread("")
            }
        }

        ListView {
            id: threadList
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 2
            model: app.threads

            delegate: Rectangle {
                width: threadList.width - 2 * t.spaceSm
                x: t.spaceSm
                height: 52
                radius: t.radiusControl
                color: modelData.id === app.activeThreadId
                       ? t.selectedBg
                       : (threadMouse.containsMouse ? t.elevatedHoverBg : "transparent")
                border.width: modelData.id === app.activeThreadId ? 1 : 0
                border.color: t.hairlineStrong

                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: t.spaceSm
                    anchors.rightMargin: t.spaceSm
                    anchors.topMargin: 7
                    anchors.bottomMargin: 7
                    spacing: 4

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: t.spaceSm

                        Text {
                            Layout.fillWidth: true
                            text: modelData.title && modelData.title.length > 0 ? modelData.title : qsTr("New Thread")
                            color: t.textPrimary
                            font.pixelSize: t.fontSizeBody
                            font.weight: modelData.id === app.activeThreadId ? Font.Medium : Font.Normal
                            elide: Text.ElideRight
                        }
                        Rectangle {
                            implicitWidth: 6
                            implicitHeight: 6
                            radius: 3
                            color: sidebar.threadStatusColor(modelData.status)
                        }
                    }
                    Text {
                        text: sidebar.threadStatusLabel(modelData.status)
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                    }
                }

                MouseArea {
                    id: threadMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: app.selectThread(modelData.id)
                }
            }
        }

        Text {
            visible: app.threads.length === 0
            Layout.alignment: Qt.AlignHCenter
            Layout.topMargin: t.spaceMd
            Layout.bottomMargin: t.spaceMd
            text: qsTr("No threads yet")
            color: t.textMuted
            font.pixelSize: t.fontSizeSmall
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: t.hairline
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.topMargin: t.spaceSm
            Layout.bottomMargin: t.spaceSm
            spacing: t.spaceSm

            Rectangle {
                implicitWidth: 8
                implicitHeight: 8
                radius: 4
                color: app.connected ? t.success : t.danger
            }
            Text {
                Layout.fillWidth: true
                text: app.statusMessage.length > 0
                      ? app.statusMessage
                      : (app.connected ? qsTr("Connected") : qsTr("Offline"))
                color: t.textMuted
                font.pixelSize: t.fontSizeSmall
                elide: Text.ElideRight
            }
        }
    }
}
