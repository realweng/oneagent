import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens
    property string section: "workbench"
    property string searchText: ""

    color: t.windowBg

    function setSection(next) {
        if (next !== "workbench" && next !== "approvals"
                && next !== "worktrees" && next !== "settings") {
            return
        }
        if (root.section !== next) {
            root.section = next
        }
        if (root.searchText.length > 0) {
            root.searchText = ""
        }
        if (searchField.text.length > 0) {
            searchField.text = ""
        }
        if (app.connected) {
            if (next === "approvals") {
                app.refreshApprovals()
            } else if (next === "worktrees") {
                app.refreshWorktrees()
            } else if (next === "settings") {
                app.refreshDrivers()
            }
        }
    }

    onSectionChanged: app.activeSection = section

    Component.onCompleted: {
        app.activeSection = section
        if (app.connected) {
            app.refreshDrivers()
            app.refreshWorktrees()
        }
    }

    Connections {
        target: app
        function onConnectedChanged() {
            if (app.connected) {
                root.refreshCurrentSection()
            }
        }
    }

    function refreshCurrentSection() {
        if (root.section === "approvals") {
            app.refreshApprovals()
        } else if (root.section === "worktrees") {
            app.refreshWorktrees()
        } else if (root.section === "settings") {
            app.refreshDrivers()
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Top bar (44px): brand, primary navigation, contextual search, quick actions.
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
                anchors.rightMargin: t.spaceSm
                spacing: t.spaceXs

                RowLayout {
                    spacing: t.spaceSm
                    Image {
                        source: "qrc:/brand/app-icon-128.png"
                        sourceSize.width: 22
                        sourceSize.height: 22
                        Layout.preferredWidth: 22
                        Layout.preferredHeight: 22
                        fillMode: Image.PreserveAspectFit
                        visible: status === Image.Ready
                    }
                    Text {
                        text: "OneAgent"
                        color: t.textPrimary
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                        font.letterSpacing: -0.2
                    }
                }

                Item {
                    Layout.preferredWidth: t.spaceSm
                }

                NavTab {
                    text: qsTr("Workbench")
                    active: root.section === "workbench"
                    onClicked: root.setSection("workbench")
                }
                NavTab {
                    text: qsTr("Approvals")
                    active: root.section === "approvals"
                    badgeCount: app.approvals.length
                    onClicked: root.setSection("approvals")
                }
                NavTab {
                    text: qsTr("Worktrees")
                    active: root.section === "worktrees"
                    onClicked: root.setSection("worktrees")
                }

                Item {
                    Layout.fillWidth: true
                }

                SearchField {
                    id: searchField
                    Layout.preferredWidth: 220
                    Layout.maximumWidth: 300
                    placeholderText: root.section === "approvals"
                                     ? qsTr("Filter trace_id or command…")
                                     : (root.section === "worktrees"
                                        ? qsTr("Filter branches or paths…")
                                        : (root.section === "settings"
                                           ? qsTr("Filter settings or drivers…")
                                           : qsTr("Filter threads or workspaces…")))
                    onTextChanged: {
                        if (root.searchText !== text) {
                            root.searchText = text
                        }
                    }
                }

                IconButton {
                    iconName: "terminal"
                    active: app.terminalVisible
                    enabled: app.connected
                    text: app.terminalVisible ? qsTr("Hide terminal") : qsTr("Show terminal")
                    onClicked: app.toggleTerminal()
                }
                IconButton {
                    iconName: "refresh"
                    enabled: app.connected
                    text: qsTr("Refresh")
                    onClicked: {
                        app.refreshAll()
                        root.refreshCurrentSection()
                    }
                }
                IconButton {
                    iconName: "settings"
                    active: root.section === "settings"
                    text: qsTr("Settings")
                    onClicked: root.setSection("settings")
                }
            }
        }

        // Error banner
        Rectangle {
            visible: app.errorBanner.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? 38 : 0
            color: t.dangerSoft

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                color: t.danger
                opacity: 0.25
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: t.spaceLg
                anchors.rightMargin: t.spaceSm
                spacing: t.spaceSm

                Icon {
                    name: "alert"
                    iconSize: 15
                    color: t.danger
                }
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

        // Main workspace: sidebar | active section (or full-window settings).
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            Sidebar {
                visible: root.section !== "settings"
                Layout.preferredWidth: t.sidebarWidth
                Layout.fillHeight: true
                currentSection: root.section
                filterText: root.searchText
                onSectionRequested: function(nextSection) {
                    root.setSection(nextSection)
                }
                onNewThreadRequested: newThreadDialog.openDialog()
            }
            Rectangle {
                visible: root.section !== "settings"
                Layout.preferredWidth: 1
                Layout.fillHeight: true
                color: t.hairline
            }

            Conversation {
                visible: root.section === "workbench"
                Layout.fillWidth: true
                Layout.fillHeight: true
                onNewThreadRequested: newThreadDialog.openDialog()
            }
            Rectangle {
                visible: root.section === "workbench"
                Layout.preferredWidth: 1
                Layout.fillHeight: true
                color: t.hairline
            }
            Inspector {
                visible: root.section === "workbench"
                Layout.preferredWidth: t.inspectorWidth
                Layout.fillHeight: true
            }

            ApprovalsPage {
                visible: root.section === "approvals"
                Layout.fillWidth: true
                Layout.fillHeight: true
                filterText: root.searchText
            }

            WorktreesPage {
                visible: root.section === "worktrees"
                Layout.fillWidth: true
                Layout.fillHeight: true
                filterText: root.searchText
                onOpenThreadRequested: function(threadId) {
                    app.selectThread(threadId)
                    root.setSection("workbench")
                }
            }

            SettingsSheet {
                visible: root.section === "settings"
                Layout.fillWidth: true
                Layout.fillHeight: true
                filterText: root.searchText
            }
        }
    }

    NewThreadDialog {
        id: newThreadDialog
        onCreated: root.setSection("workbench")
    }
}
