import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens
    property string section: "workbench"
    property string searchText: ""

    color: t.windowBg

    function driverLabel(driver) {
        if (driver === "codex") {
            return "Codex"
        }
        if (driver === "kimi") {
            return "Kimi CLI"
        }
        return "Claude Code"
    }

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
        function onDriverSwitchChanged() {
            var pending = app.pendingDriverSwitch
            if (pending && pending.thread_id !== undefined) {
                driverSwitchDialog.pending = pending
                if (!driverSwitchDialog.opened) {
                    driverSwitchDialog.open()
                }
            } else if (driverSwitchDialog.opened) {
                driverSwitchDialog.close()
            }
        }
        function onRestoreCheckpointChanged() {
            var cp = app.pendingRestoreCheckpoint
            if (cp && cp.thread_id !== undefined) {
                restoreDialog.target = cp
                if (!restoreDialog.opened) {
                    restoreDialog.open()
                }
            } else if (restoreDialog.opened) {
                restoreDialog.close()
            }
        }
        function onCheckpointDiffChanged() {
            var state = app.checkpointDiff
            if (state && state.thread_id !== undefined) {
                checkpointDiffDialog.state = state
                if (!checkpointDiffDialog.opened) {
                    checkpointDiffDialog.open()
                }
            } else if (checkpointDiffDialog.opened) {
                checkpointDiffDialog.close()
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

        // Top bar (44px): brand, primary navigation, contextual search, quick actions, caption buttons.
        Rectangle {
            id: topBar
            Layout.fillWidth: true
            Layout.preferredHeight: t.topBarHeight
            color: t.chromeBg

            // Frameless window: drag blank top bar space to move; double-click toggles maximize.
            // Interactive children inside RowLayout consume their own press events, so this
            // background MouseArea only sees empty top bar space and non-interactive labels.
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton
                property point pressPos: Qt.point(0, 0)
                property bool moveStarted: false
                onPressed: function(mouse) {
                    pressPos = Qt.point(mouse.x, mouse.y)
                    moveStarted = false
                }
                onPositionChanged: function(mouse) {
                    if (!pressed || moveStarted) {
                        return
                    }
                    if (Math.abs(mouse.x - pressPos.x) >= 4
                            || Math.abs(mouse.y - pressPos.y) >= 4) {
                        moveStarted = true
                        app.startWindowMove()
                    }
                }
                onDoubleClicked: app.toggleMaximizeWindow()
            }

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                color: t.hairline
            }

            RowLayout {
                anchors.fill: parent
                anchors.bottomMargin: 1
                anchors.leftMargin: t.spaceLg
                anchors.rightMargin: 0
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

                RowLayout {
                    spacing: 0
                    Layout.fillHeight: true
                    Layout.preferredWidth: 132

                    WindowButton {
                        Layout.fillHeight: true
                        Layout.preferredWidth: 44
                        iconName: "minimize"
                        text: qsTr("Minimize")
                        onClicked: app.minimizeWindow()
                    }
                    WindowButton {
                        Layout.fillHeight: true
                        Layout.preferredWidth: 44
                        iconName: app.windowMaximized ? "restore" : "maximize"
                        text: app.windowMaximized ? qsTr("Restore") : qsTr("Maximize")
                        onClicked: app.toggleMaximizeWindow()
                    }
                    WindowButton {
                        Layout.fillHeight: true
                        Layout.preferredWidth: 44
                        iconName: "windowClose"
                        closeStyle: true
                        text: qsTr("Close")
                        onClicked: app.closeWindow()
                    }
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

    // Frameless window resize zones (edge bitmask: Left=1, Top=2, Right=4, Bottom=8).
    Item {
        id: resizeEdges
        anchors.fill: parent
        z: 500
        enabled: !app.windowMaximized

        readonly property int edgeThickness: 4
        readonly property int cornerSize: 10

        MouseArea {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: resizeEdges.edgeThickness
            cursorShape: Qt.SizeHorCursor
            onPressed: app.startWindowResize(1)
        }
        MouseArea {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: resizeEdges.edgeThickness
            cursorShape: Qt.SizeHorCursor
            onPressed: app.startWindowResize(4)
        }
        MouseArea {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: resizeEdges.edgeThickness
            cursorShape: Qt.SizeVerCursor
            onPressed: app.startWindowResize(8)
        }
        MouseArea {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: resizeEdges.edgeThickness
            cursorShape: Qt.SizeVerCursor
            onPressed: app.startWindowResize(2)
        }
        MouseArea {
            anchors.left: parent.left
            anchors.top: parent.top
            width: resizeEdges.cornerSize
            height: resizeEdges.cornerSize
            cursorShape: Qt.SizeFDiagCursor
            onPressed: app.startWindowResize(1 | 2)
        }
        MouseArea {
            anchors.right: parent.right
            anchors.top: parent.top
            width: resizeEdges.cornerSize
            height: resizeEdges.cornerSize
            cursorShape: Qt.SizeBDiagCursor
            onPressed: app.startWindowResize(4 | 2)
        }
        MouseArea {
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            width: resizeEdges.cornerSize
            height: resizeEdges.cornerSize
            cursorShape: Qt.SizeBDiagCursor
            onPressed: app.startWindowResize(1 | 8)
        }
        MouseArea {
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            width: resizeEdges.cornerSize
            height: resizeEdges.cornerSize
            cursorShape: Qt.SizeFDiagCursor
            onPressed: app.startWindowResize(4 | 8)
        }
    }

    NewThreadDialog {
        id: newThreadDialog
        onCreated: root.setSection("workbench")
    }

    // Wave 3: cross-driver handoff confirmation
    Popup {
        id: driverSwitchDialog
        property var pending: ({})

        modal: true
        focus: true
        padding: 0
        width: Math.min(520, Overlay.overlay ? Overlay.overlay.width - 48 : 520)
        height: 250
        x: Overlay.overlay ? Math.round((Overlay.overlay.width - width) / 2) : 0
        y: Overlay.overlay ? Math.round((Overlay.overlay.height - height) / 2) : 0
        closePolicy: Popup.CloseOnEscape
        onClosed: {
            if (app.pendingDriverSwitch && app.pendingDriverSwitch.thread_id !== undefined) {
                app.cancelDriverSwitch()
            }
        }

        background: Rectangle {
            color: t.cardBg
            radius: t.radiusCard
            border.width: 1
            border.color: t.hairlineStrong
        }

        contentItem: ColumnLayout {
            id: driverSwitchCol
            anchors.fill: parent
            anchors.margins: 20
            spacing: t.spaceSm

            Text {
                Layout.fillWidth: true
                text: qsTr("Switch driver and hand off?")
                color: t.textPrimary
                font.pixelSize: 16
                font.weight: Font.DemiBold
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("Switching to %1 ends the current driver session and hands off a context capsule (max 10 KiB) containing the goal, recent decisions, worktree status, and unresolved comments.")
                        .arg(root.driverLabel(driverSwitchDialog.pending ? driverSwitchDialog.pending.to_driver_id : ""))
                color: t.textSecondary
                font.pixelSize: t.fontSizeSmall
                lineHeight: 1.3
                wrapMode: Text.Wrap
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: t.spaceSm
                spacing: t.spaceSm
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: qsTr("Cancel")
                    compact: true
                    variant: "ghost"
                    onClicked: app.cancelDriverSwitch()
                }
                ActionButton {
                    text: qsTr("Hand Off & Switch")
                    compact: true
                    variant: "primary"
                    onClicked: app.confirmDriverSwitch()
                }
            }
        }
    }

    // Wave 3: checkpoint restore confirmation
    Popup {
        id: restoreDialog
        property var target: ({})

        modal: true
        focus: true
        padding: 0
        width: Math.min(500, Overlay.overlay ? Overlay.overlay.width - 48 : 500)
        height: 230
        x: Overlay.overlay ? Math.round((Overlay.overlay.width - width) / 2) : 0
        y: Overlay.overlay ? Math.round((Overlay.overlay.height - height) / 2) : 0
        closePolicy: Popup.CloseOnEscape
        onClosed: {
            if (app.pendingRestoreCheckpoint && app.pendingRestoreCheckpoint.thread_id !== undefined) {
                app.cancelRestoreCheckpoint()
            }
        }

        background: Rectangle {
            color: t.cardBg
            radius: t.radiusCard
            border.width: 1
            border.color: t.hairlineStrong
        }

        contentItem: ColumnLayout {
            id: restoreCol
            anchors.fill: parent
            anchors.margins: 20
            spacing: t.spaceSm

            Text {
                Layout.fillWidth: true
                text: qsTr("Restore worktree to this checkpoint?")
                color: t.textPrimary
                font.pixelSize: 16
                font.weight: Font.DemiBold
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("Restore the worktree to snapshot %1? A safety snapshot is created first so the restore can be reversed.")
                        .arg(restoreDialog.target && (restoreDialog.target.label || restoreDialog.target.turn_id)
                             ? (restoreDialog.target.label || restoreDialog.target.turn_id) : "")
                color: t.textSecondary
                font.pixelSize: t.fontSizeSmall
                lineHeight: 1.3
                wrapMode: Text.Wrap
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: t.spaceSm
                spacing: t.spaceSm
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: qsTr("Cancel")
                    compact: true
                    variant: "ghost"
                    onClicked: app.cancelRestoreCheckpoint()
                }
                ActionButton {
                    text: qsTr("Restore")
                    compact: true
                    variant: "primary"
                    onClicked: app.confirmRestoreCheckpoint()
                }
            }
        }
    }

    // Wave 3: turn checkpoint diff sheet
    Popup {
        id: checkpointDiffDialog
        property var state: ({})

        modal: true
        focus: true
        padding: 0
        width: Math.min(780, Overlay.overlay ? Overlay.overlay.width - 96 : 780)
        height: Math.min(600, Overlay.overlay ? Overlay.overlay.height - 96 : 600)
        x: Overlay.overlay ? Math.round((Overlay.overlay.width - width) / 2) : 0
        y: Overlay.overlay ? Math.round((Overlay.overlay.height - height) / 2) : 0
        closePolicy: Popup.CloseOnEscape
        onClosed: {
            if (app.checkpointDiff && app.checkpointDiff.thread_id !== undefined) {
                app.dismissCheckpointDiff()
            }
        }

        background: Rectangle {
            color: t.cardBg
            radius: t.radiusCard
            border.width: 1
            border.color: t.hairlineStrong
        }

        contentItem: ColumnLayout {
            anchors.fill: parent
            spacing: 0

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 44
                color: t.chromeBg

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: t.spaceLg
                    anchors.rightMargin: t.spaceSm
                    spacing: t.spaceSm

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Snapshot diff · %1")
                                .arg(checkpointDiffDialog.state && checkpointDiffDialog.state.title
                                     ? checkpointDiffDialog.state.title : "")
                        color: t.textPrimary
                        font.pixelSize: t.fontSizeTitle
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                    IconButton {
                        iconName: "close"
                        buttonSize: 26
                        text: qsTr("Close")
                        onClicked: app.dismissCheckpointDiff()
                    }
                }
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: t.hairline
            }
            ScrollView {
                id: diffScroll
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                contentHeight: diffText.implicitHeight + 28
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                Text {
                    id: diffText
                    x: 14
                    y: 14
                    width: diffScroll.availableWidth - 28
                    text: checkpointDiffDialog.state && checkpointDiffDialog.state.diff
                          ? checkpointDiffDialog.state.diff : ""
                    color: t.textSecondary
                    font.pixelSize: t.fontSizeSmall
                    font.family: "monospace"
                    lineHeight: 1.3
                    wrapMode: Text.WrapAnywhere
                    textFormat: Text.PlainText
                }
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: t.hairline
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.margins: 12
                spacing: t.spaceSm
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: qsTr("Close")
                    compact: true
                    variant: "secondary"
                    onClicked: app.dismissCheckpointDiff()
                }
            }
        }
    }
}
