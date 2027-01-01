import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens
    property string filterText: ""
    signal openThreadRequested(string threadId)

    readonly property var visibleWorktrees: {
        var query = filterText.trim().toLowerCase()
        var list = app.worktrees
        var out = []
        for (var i = 0; i < list.length; ++i) {
            var wt = list[i]
            var haystack = [
                wt.branch || "",
                wt.path || "",
                wt.thread_title || "",
                wt.head || ""
            ].join(" ").toLowerCase()
            if (query.length === 0 || haystack.indexOf(query) >= 0) {
                out.push(wt)
            }
        }
        return out
    }

    color: t.windowBg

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

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 48
            color: t.chromeBg

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                color: t.hairline
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: t.spaceXl
                anchors.rightMargin: t.spaceMd
                spacing: t.spaceSm

                Icon {
                    name: "branch"
                    iconSize: 17
                    color: t.accent
                }
                Text {
                    text: qsTr("Worktrees")
                    color: t.textPrimary
                    font.pixelSize: t.fontSizeHeading
                    font.weight: Font.DemiBold
                    font.letterSpacing: -0.3
                }
                Chip {
                    visible: app.worktreeCurrentBranch.length > 0
                    label: app.worktreeCurrentBranch
                    mono: true
                    fg: t.textSecondary
                    bg: t.wellBg
                    outlined: true
                }
                Item {
                    Layout.fillWidth: true
                }
                Text {
                    Layout.maximumWidth: 320
                    visible: app.worktreeRepoPath.length > 0
                    text: app.worktreeRepoPath
                    color: t.textMuted
                    font.pixelSize: t.fontSizeCaption
                    font.family: "monospace"
                    elide: Text.ElideMiddle
                }
                IconButton {
                    iconName: "refresh"
                    buttonSize: 26
                    text: qsTr("Refresh")
                    enabled: app.connected
                    onClicked: app.refreshWorktrees()
                }
            }
        }

        // Error banner
        Rectangle {
            visible: app.worktreeError.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? 36 : 0
            color: t.dangerSoft

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: t.spaceXl
                anchors.rightMargin: t.spaceSm
                spacing: t.spaceSm
                Icon {
                    name: "alert"
                    iconSize: 14
                    color: t.danger
                }
                Text {
                    Layout.fillWidth: true
                    text: app.worktreeError
                    color: t.danger
                    font.pixelSize: t.fontSizeSmall
                    elide: Text.ElideRight
                }
                IconButton {
                    iconName: "close"
                    buttonSize: 24
                    danger: true
                    text: qsTr("Dismiss")
                    onClicked: app.clearWorktreeMessages()
                }
            }
        }

        // Notice banner
        Rectangle {
            visible: app.worktreeNotice.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: visible ? 36 : 0
            color: t.successSoft

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: t.spaceXl
                anchors.rightMargin: t.spaceSm
                spacing: t.spaceSm
                Icon {
                    name: "check"
                    iconSize: 14
                    color: t.success
                }
                Text {
                    Layout.fillWidth: true
                    text: app.worktreeNotice
                    color: t.success
                    font.pixelSize: t.fontSizeSmall
                    elide: Text.ElideRight
                }
                IconButton {
                    iconName: "close"
                    buttonSize: 24
                    text: qsTr("Dismiss")
                    onClicked: app.clearWorktreeMessages()
                }
            }
        }

        ScrollView {
            id: pageScroll
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: availableWidth
            contentHeight: pageColumn.implicitHeight
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

            ColumnLayout {
                id: pageColumn
                width: pageScroll.availableWidth
                spacing: t.spaceMd

                // Empty states
                ColumnLayout {
                    visible: root.visibleWorktrees.length === 0
                    Layout.fillWidth: true
                    Layout.topMargin: 56
                    Layout.leftMargin: t.spaceXl
                    Layout.rightMargin: t.spaceXl
                    spacing: t.spaceSm

                    Rectangle {
                        Layout.alignment: Qt.AlignHCenter
                        implicitWidth: 48
                        implicitHeight: 48
                        radius: 12
                        color: t.cardBg
                        border.width: 1
                        border.color: t.hairlineStrong
                        Icon {
                            anchors.centerIn: parent
                            name: "branch"
                            iconSize: 22
                            color: t.textMuted
                        }
                    }
                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        text: !app.connected
                              ? qsTr("Daemon offline")
                              : (app.worktrees.length === 0 && app.worktreeError.length > 0
                                 ? qsTr("Worktrees unavailable")
                                 : (app.worktrees.length > 0 ? qsTr("No worktrees match this filter")
                                                             : qsTr("No worktrees yet")))
                        color: t.textPrimary
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                    }
                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.maximumWidth: 420
                        text: !app.connected
                              ? qsTr("Connect to the local daemon to inspect git worktrees.")
                              : (app.worktrees.length === 0 && app.worktreeError.length > 0
                                 ? app.worktreeError
                                 : (app.worktrees.length > 0
                                    ? qsTr("Adjust the search query to see other worktrees.")
                                    : qsTr("Create a thread with worktree isolation to see its branch, dirty state and merge controls here.")))
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                    }
                }

                // Worktree cards
                Repeater {
                    model: root.visibleWorktrees
                    delegate: Rectangle {
                        id: card
                        readonly property string threadId: modelData.thread_id ? modelData.thread_id : ""
                        readonly property bool isMain: modelData.is_main === true
                        readonly property bool dirty: modelData.dirty === true
                        readonly property bool merging: app.worktreeBusyKey === ("merge:" + threadId)
                        readonly property bool removing: app.worktreeBusyKey === ("remove:" + threadId)
                        readonly property bool busy: merging || removing

                        Layout.fillWidth: true
                        Layout.leftMargin: t.spaceXl
                        Layout.rightMargin: t.spaceXl
                        Layout.topMargin: index === 0 ? t.spaceLg : 0
                        implicitHeight: cardColumn.implicitHeight + 28
                        radius: t.radiusCard
                        color: t.cardBg
                        border.width: 1
                        border.color: card.isMain ? t.hairline : t.hairlineStrong

                        ColumnLayout {
                            id: cardColumn
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: t.spaceSm

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm

                                Icon {
                                    name: card.isMain ? "folder" : "branch"
                                    iconSize: 15
                                    color: card.isMain ? t.textSecondary : t.accent
                                }
                                Text {
                                    text: modelData.branch && modelData.branch.length > 0
                                          ? modelData.branch : qsTr("detached")
                                    color: t.textPrimary
                                    font.pixelSize: 13
                                    font.weight: Font.DemiBold
                                    font.family: "monospace"
                                    elide: Text.ElideRight
                                    Layout.maximumWidth: 320
                                }
                                Chip {
                                    visible: card.isMain
                                    label: qsTr("main")
                                    fg: t.accent
                                    bg: t.accentSoft
                                }
                                Chip {
                                    visible: card.dirty
                                    label: qsTr("dirty")
                                    fg: t.warning
                                    bg: t.warningSoft
                                }
                                Item {
                                    Layout.fillWidth: true
                                }
                                Text {
                                    text: modelData.head ? String(modelData.head).substr(0, 8) : ""
                                    color: t.textMuted
                                    font.pixelSize: t.fontSizeCaption
                                    font.family: "monospace"
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6
                                Icon {
                                    name: "folder"
                                    iconSize: 12
                                    color: t.textMuted
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: modelData.path || ""
                                    color: t.textSecondary
                                    font.pixelSize: t.fontSizeCaption
                                    font.family: "monospace"
                                    elide: Text.ElideMiddle
                                }
                            }

                            RowLayout {
                                visible: card.threadId.length > 0
                                Layout.fillWidth: true
                                spacing: t.spaceSm

                                Icon {
                                    name: "thread"
                                    iconSize: 13
                                    color: t.textMuted
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: modelData.thread_title && modelData.thread_title.length > 0
                                          ? modelData.thread_title : card.threadId
                                    color: t.textPrimary
                                    font.pixelSize: t.fontSizeSmall
                                    elide: Text.ElideRight
                                }
                                Chip {
                                    visible: !!(modelData.thread_status && modelData.thread_status.length > 0)
                                    label: root.threadStatusLabel(modelData.thread_status || "")
                                    fg: modelData.thread_status === "running" ? t.success : t.textMuted
                                    bg: modelData.thread_status === "running" ? t.successSoft : t.elevatedHoverBg
                                }
                                ActionButton {
                                    text: qsTr("Open Thread")
                                    compact: true
                                    variant: "ghost"
                                    onClicked: root.openThreadRequested(card.threadId)
                                }
                                ActionButton {
                                    visible: !card.isMain
                                    text: card.merging ? qsTr("Merging…") : qsTr("Merge")
                                    compact: true
                                    variant: "secondary"
                                    iconName: "merge"
                                    enabled: app.connected && !card.busy
                                    onClicked: app.mergeWorktree(card.threadId)
                                }
                                ActionButton {
                                    visible: !card.isMain
                                    text: card.removing ? qsTr("Removing…") : qsTr("Remove")
                                    compact: true
                                    variant: "danger"
                                    iconName: "trash"
                                    enabled: app.connected && !card.busy
                                    onClicked: {
                                        removeDialog.target = modelData
                                        removeDialog.open()
                                    }
                                }
                            }
                        }
                    }
                }

                Item {
                    Layout.preferredHeight: t.spaceXl
                }
            }
        }
    }

    Popup {
        id: removeDialog
        property var target: null

        modal: true
        focus: true
        padding: 0
        width: Math.min(440, Overlay.overlay ? Overlay.overlay.width - 48 : 440)
        height: 240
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
            anchors.margins: 20
            spacing: t.spaceSm

            Text {
                text: qsTr("Remove worktree?")
                color: t.textPrimary
                font.pixelSize: 16
                font.weight: Font.DemiBold
            }
            Text {
                Layout.fillWidth: true
                text: removeDialog.target
                      ? qsTr("Remove %1 from %2. Uncommitted changes are discarded only when you choose Force Remove.")
                          .arg(removeDialog.target.branch || "")
                          .arg(removeDialog.target.path || "")
                      : ""
                color: t.textSecondary
                font.pixelSize: t.fontSizeSmall
                wrapMode: Text.Wrap
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: t.spaceSm
                spacing: t.spaceSm
                Item {
                    Layout.fillWidth: true
                }
                ActionButton {
                    text: qsTr("Cancel")
                    compact: true
                    variant: "ghost"
                    onClicked: removeDialog.close()
                }
                ActionButton {
                    text: qsTr("Force Remove")
                    compact: true
                    variant: "danger"
                    onClicked: {
                        if (removeDialog.target && removeDialog.target.thread_id) {
                            app.removeWorktree(removeDialog.target.thread_id, true)
                        }
                        removeDialog.close()
                    }
                }
                ActionButton {
                    text: qsTr("Remove")
                    compact: true
                    variant: "primary"
                    onClicked: {
                        if (removeDialog.target && removeDialog.target.thread_id) {
                            app.removeWorktree(removeDialog.target.thread_id, false)
                        }
                        removeDialog.close()
                    }
                }
            }
        }
    }
}
