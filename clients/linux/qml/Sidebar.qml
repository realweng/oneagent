import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: sidebar
    readonly property var t: theme.tokens
    property string currentSection: "workbench"
    property string filterText: ""
    property bool addingWorkspace: false
    property var expandedParents: ({})
    signal sectionRequested(string section)
    signal newThreadRequested()
    color: t.sidebarTint

    readonly property var filteredWorkspaces: {
        var query = filterText.trim().toLowerCase()
        var list = app.workspaces
        var out = []
        for (var i = 0; i < list.length; ++i) {
            var ws = list[i]
            var name = ws.name && ws.name.length > 0 ? ws.name : ""
            var path = ws.root_path && ws.root_path.length > 0 ? ws.root_path : ""
            if (query.length === 0 || name.toLowerCase().indexOf(query) >= 0
                    || path.toLowerCase().indexOf(query) >= 0) {
                out.push(ws)
            }
        }
        return out
    }

    function matchesThread(thread, query) {
        if (query.length === 0) {
            return true
        }
        var title = thread.title && thread.title.length > 0 ? thread.title : ""
        var driver = driverLabel(thread.driver_id)
        var status = threadStatusLabel(thread.status)
        return title.toLowerCase().indexOf(query) >= 0
                || driver.toLowerCase().indexOf(query) >= 0
                || status.toLowerCase().indexOf(query) >= 0
    }

    function childThreadsOf(parentId) {
        var out = []
        var list = app.threads
        for (var i = 0; i < list.length; ++i) {
            var thread = list[i]
            var pid = thread.parent_thread_id && thread.parent_thread_id.length > 0
                    ? thread.parent_thread_id : ""
            if (pid === parentId) {
                out.push(thread)
            }
        }
        return out
    }

    function subtreeMatches(thread, query) {
        if (matchesThread(thread, query)) {
            return true
        }
        var children = childThreadsOf(thread.id)
        for (var i = 0; i < children.length; ++i) {
            if (subtreeMatches(children[i], query)) {
                return true
            }
        }
        return false
    }

    function toggleParent(parentId) {
        var next = {}
        for (var key in expandedParents) {
            next[key] = expandedParents[key]
        }
        if (next[parentId] === false) {
            delete next[parentId]
        } else {
            next[parentId] = false
        }
        expandedParents = next
    }

    function buildThreadTree() {
        var query = filterText.trim().toLowerCase()
        var list = app.threads
        var byId = {}
        for (var i = 0; i < list.length; ++i) {
            byId[list[i].id] = list[i]
        }
        var roots = []
        var childMap = {}
        for (var j = 0; j < list.length; ++j) {
            var thread = list[j]
            var parentId = thread.parent_thread_id && thread.parent_thread_id.length > 0
                    ? thread.parent_thread_id : ""
            var isChild = parentId.length > 0 && byId[parentId] !== undefined
            if (isChild) {
                if (!childMap[parentId]) {
                    childMap[parentId] = []
                }
                childMap[parentId].push(thread)
            } else {
                roots.push(thread)
            }
        }
        var out = []
        function pushRow(source, depth, parentId, forceExpand) {
            var children = childMap[source.id] || []
            var item = {
                id: source.id,
                title: source.title,
                driver_id: source.driver_id,
                status: source.status,
                parent_thread_id: source.parent_thread_id || "",
                role: source.role || "",
                isolation_mode: source.isolation_mode || "",
                workspace_path: source.workspace_path || "",
                worktree_branch: source.worktree_branch || "",
                _depth: depth,
                _parentId: parentId || "",
                _hasChildren: children.length > 0,
                _childCount: children.length
            }
            var collapsed = expandedParents[source.id] === false && !forceExpand
            item._collapsed = collapsed
            out.push(item)
            if (children.length > 0 && !collapsed) {
                for (var c = 0; c < children.length; ++c) {
                    if (query.length === 0 || forceExpand || subtreeMatches(children[c], query)) {
                        pushRow(children[c], depth + 1, source.id, forceExpand)
                    }
                }
            }
        }
        for (var r = 0; r < roots.length; ++r) {
            if (query.length === 0 || subtreeMatches(roots[r], query)) {
                pushRow(roots[r], 0, "", query.length > 0)
            }
        }
        return out
    }

    readonly property var filteredThreads: buildThreadTree()

    function driverLabel(driver) {
        if (driver === "claude") {
            return "Claude Code"
        }
        if (driver === "codex") {
            return "Codex"
        }
        if (driver === "kimi") {
            return "Kimi CLI"
        }
        return driver && driver.length > 0 ? driver : "Claude Code"
    }

    function threadStatusLabel(status) {
        if (status === "running") {
            return qsTr("running")
        }
        if (status === "approval_pending") {
            return qsTr("waiting")
        }
        if (status === "completed") {
            return qsTr("done")
        }
        return qsTr("idle")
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

        // Primary navigation rows
        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceSm
            Layout.rightMargin: t.spaceSm
            Layout.topMargin: 10
            spacing: 2

            SidebarNavItem {
                Layout.fillWidth: true
                iconName: "folder"
                label: qsTr("Projects")
                active: sidebar.currentSection === "workbench" && !app.activeThreadId
                onClicked: sidebar.sectionRequested("workbench")
            }
            SidebarNavItem {
                Layout.fillWidth: true
                iconName: "thread"
                label: qsTr("Threads")
                active: sidebar.currentSection === "workbench" && !!app.activeThreadId
                onClicked: sidebar.sectionRequested("workbench")
            }
            SidebarNavItem {
                Layout.fillWidth: true
                iconName: "shield"
                label: qsTr("Approval Inbox")
                badgeCount: app.pendingApprovalCount
                active: sidebar.currentSection === "approvals"
                onClicked: sidebar.sectionRequested("approvals")
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.topMargin: t.spaceSm
            Layout.bottomMargin: t.spaceSm
            color: t.hairline
        }

        // Projects section
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceLg
            Layout.rightMargin: t.spaceSm
            Layout.preferredHeight: 22
            spacing: t.spaceXs

            Text {
                Layout.fillWidth: true
                text: qsTr("PROJECTS")
                color: t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.bold: true
                font.letterSpacing: 0.7
            }
            IconButton {
                iconName: sidebar.addingWorkspace ? "close" : "plus"
                buttonSize: 24
                text: sidebar.addingWorkspace ? qsTr("Cancel") : qsTr("Add workspace")
                onClicked: sidebar.addingWorkspace = !sidebar.addingWorkspace
            }
        }

        ColumnLayout {
            visible: sidebar.addingWorkspace
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.bottomMargin: t.spaceXs
            spacing: t.spaceXs

            TextField {
                id: workspaceField
                Layout.fillWidth: true
                Layout.preferredHeight: 28
                leftPadding: 8
                rightPadding: 8
                topPadding: 0
                bottomPadding: 0
                verticalAlignment: TextInput.AlignVCenter
                placeholderText: qsTr("Workspace path")
                placeholderTextColor: t.textMuted
                color: t.textPrimary
                font.pixelSize: t.fontSizeSmall
                selectByMouse: true
                background: Rectangle {
                    color: t.wellBg
                    radius: t.radiusControl
                    border.width: 1
                    border.color: workspaceField.activeFocus ? t.accent : t.hairlineStrong
                }
                onAccepted: sidebar.submitWorkspace()
            }
            ActionButton {
                Layout.fillWidth: true
                text: qsTr("Add Workspace")
                compact: true
                variant: "primary"
                enabled: workspaceField.text.trim().length > 0
                onClicked: sidebar.submitWorkspace()
            }
        }

        ListView {
            id: workspaceList
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceSm
            Layout.rightMargin: t.spaceSm
            Layout.preferredHeight: Math.min(contentHeight, 122)
            clip: true
            spacing: 2
            model: sidebar.filteredWorkspaces

            delegate: Rectangle {
                readonly property bool selected: modelData.id === app.activeWorkspaceId
                width: workspaceList.width
                height: 34
                radius: t.radiusControl
                color: selected ? t.selectedBg : (wsMouse.containsMouse ? t.elevatedHoverBg : "transparent")
                border.width: selected ? 1 : 0
                border.color: t.hairlineStrong

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: t.spaceSm

                    Rectangle {
                        implicitWidth: 6
                        implicitHeight: 6
                        radius: 3
                        color: selected ? t.accent : t.textMuted
                    }
                    Text {
                        Layout.fillWidth: true
                        text: modelData.name && modelData.name.length > 0 ? modelData.name : modelData.root_path
                        color: selected ? t.textPrimary : t.textSecondary
                        font.pixelSize: 13
                        font.weight: selected ? Font.Medium : Font.Normal
                        elide: Text.ElideRight
                    }
                    Text {
                        text: selected ? qsTr("active") : qsTr("idle")
                        color: selected ? t.success : t.textMuted
                        font.pixelSize: t.fontSizeCaption
                        font.family: "monospace"
                    }
                }
                ToolTip.visible: wsMouse.containsMouse
                ToolTip.delay: 500
                ToolTip.text: modelData.root_path
                MouseArea {
                    id: wsMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        app.selectWorkspace(modelData.id)
                        sidebar.sectionRequested("workbench")
                    }
                }
            }
        }

        Text {
            visible: sidebar.filteredWorkspaces.length === 0 && !sidebar.addingWorkspace
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceLg
            Layout.rightMargin: t.spaceLg
            Layout.topMargin: t.spaceXs
            Layout.bottomMargin: t.spaceSm
            text: app.workspaces.length === 0 ? qsTr("No workspaces yet") : qsTr("No matching workspaces")
            color: t.textMuted
            font.pixelSize: t.fontSizeSmall
            elide: Text.ElideRight
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.topMargin: t.spaceSm
            Layout.bottomMargin: t.spaceSm
            color: t.hairline
        }

        // Parallel threads section
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceLg
            Layout.rightMargin: t.spaceSm
            Layout.preferredHeight: 22
            spacing: t.spaceXs

            Text {
                Layout.fillWidth: true
                text: qsTr("PARALLEL THREADS")
                color: t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.bold: true
                font.letterSpacing: 0.7
            }
            IconButton {
                iconName: "plus"
                buttonSize: 24
                text: qsTr("New Thread")
                enabled: app.connected
                onClicked: sidebar.newThreadRequested()
            }
        }

        Text {
            visible: sidebar.filteredThreads.length === 0
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceLg
            Layout.rightMargin: t.spaceLg
            Layout.topMargin: t.spaceXs
            text: app.threads.length === 0 ? qsTr("No threads yet") : qsTr("No matching threads")
            color: t.textMuted
            font.pixelSize: t.fontSizeSmall
            elide: Text.ElideRight
        }

        ListView {
            id: threadList
            visible: sidebar.filteredThreads.length > 0
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: t.spaceSm
            Layout.rightMargin: t.spaceSm
            Layout.topMargin: 2
            clip: true
            spacing: 2
            model: sidebar.filteredThreads

            delegate: Rectangle {
                readonly property bool selected: modelData.id === app.activeThreadId
                width: threadList.width
                height: 48
                radius: t.radiusControl
                color: selected ? t.selectedBg : (threadMouse.containsMouse ? t.elevatedHoverBg : "transparent")
                border.width: selected ? 1 : 0
                border.color: t.hairlineStrong

                Rectangle {
                    visible: selected
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    width: 3
                    height: 22
                    radius: 1.5
                    color: t.accent
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10 + (modelData._depth ? 16 : 0)
                    anchors.rightMargin: 8
                    anchors.topMargin: 6
                    anchors.bottomMargin: 6
                    spacing: 2

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Item {
                            visible: modelData._hasChildren === true
                            z: 5
                            implicitWidth: 14
                            implicitHeight: 14
                            Text {
                                anchors.centerIn: parent
                                text: modelData._collapsed === true ? "▸" : "▾"
                                color: t.textMuted
                                font.pixelSize: 10
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: sidebar.toggleParent(modelData.id)
                            }
                        }
                        Rectangle {
                            implicitWidth: 6
                            implicitHeight: 6
                            radius: 3
                            color: sidebar.threadStatusColor(modelData.status)
                        }
                        Text {
                            Layout.fillWidth: true
                            text: (modelData._depth > 0 ? "↳ " : "")
                                  + (modelData.title && modelData.title.length > 0 ? modelData.title : qsTr("New Thread"))
                            color: t.textPrimary
                            font.pixelSize: 13
                            font.weight: selected ? Font.Medium : Font.Normal
                            elide: Text.ElideRight
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.leftMargin: 12
                        spacing: 4
                        Text {
                            Layout.fillWidth: true
                            text: sidebar.driverLabel(modelData.driver_id)
                            color: t.textMuted
                            font.pixelSize: t.fontSizeCaption
                            elide: Text.ElideRight
                        }
                        Text {
                            visible: modelData._childCount > 0
                            text: qsTr("%1 subagents").arg(modelData._childCount)
                            color: t.textMuted
                            font.pixelSize: t.fontSizeCaption
                            font.family: "monospace"
                        }
                        Text {
                            text: sidebar.threadStatusLabel(modelData.status)
                            color: sidebar.threadStatusColor(modelData.status)
                            font.pixelSize: t.fontSizeCaption
                            font.family: "monospace"
                        }
                    }
                }

                MouseArea {
                    id: threadMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        app.selectThread(modelData.id)
                        sidebar.sectionRequested("workbench")
                    }
                }
            }
        }

        Item {
            Layout.fillHeight: true
        }

        // Settings entry + daemon footer
        SidebarNavItem {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceSm
            Layout.rightMargin: t.spaceSm
            Layout.bottomMargin: 4
            iconName: "settings"
            label: qsTr("Settings")
            active: sidebar.currentSection === "settings"
            onClicked: sidebar.sectionRequested("settings")
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: t.hairline
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceLg
            Layout.rightMargin: t.spaceMd
            Layout.topMargin: t.spaceSm
            Layout.bottomMargin: t.spaceSm
            spacing: t.spaceSm

            Rectangle {
                implicitWidth: 6
                implicitHeight: 6
                radius: 3
                color: app.connected ? t.success : (app.statusMessage === qsTr("Connecting to daemon…") ? t.warning : t.danger)
            }
            Text {
                Layout.fillWidth: true
                text: app.connected
                      ? (app.daemonPid > 0 ? qsTr("Daemon Online · PID %1").arg(app.daemonPid) : qsTr("Daemon Online"))
                      : app.statusMessage
                color: app.connected ? t.textSecondary : t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.family: "monospace"
                elide: Text.ElideRight
            }
        }
    }

    function submitWorkspace() {
        if (!workspaceField) {
            return
        }
        var path = workspaceField.text.trim()
        if (path.length === 0) {
            return
        }
        app.addWorkspace(path)
        workspaceField.text = ""
        addingWorkspace = false
        sectionRequested("workbench")
    }
}
