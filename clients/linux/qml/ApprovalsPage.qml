import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens
    property string filterText: ""
    property string filterMode: "all"

    readonly property int localCount: {
        var n = 0
        var list = app.approvals
        for (var i = 0; i < list.length; ++i) {
            if (!isRemote(list[i])) {
                n++
            }
        }
        return n
    }
    readonly property int remoteCount: app.approvals.length - localCount
    readonly property var visibleApprovals: {
        var query = filterText.trim().toLowerCase()
        var out = []
        var list = app.approvals
        for (var i = 0; i < list.length; ++i) {
            var approval = list[i]
            var remote = isRemote(approval)
            if (filterMode === "local" && remote) {
                continue
            }
            if (filterMode === "remote" && !remote) {
                continue
            }
            var haystack = [
                approval.command || "",
                approval.tool_name || "",
                approval.target_path || "",
                approval.id || "",
                approval.trace_id || "",
                approval.thread_id || ""
            ].join(" ").toLowerCase()
            if (query.length === 0 || haystack.indexOf(query) >= 0) {
                out.push(approval)
            }
        }
        return out
    }

    color: t.windowBg

    function isRemote(approval) {
        if (!approval) {
            return false
        }
        var text = ((approval.tool_name || "") + " " + (approval.command || "")).toLowerCase()
        return text.indexOf("ssh") >= 0 || text.indexOf("remote") >= 0
            || text.indexOf("mcp") >= 0 && text.indexOf("ssh") >= 0
    }

    function isHighRisk(approval) {
        if (!approval) {
            return false
        }
        return approval.risk_level === "high" || approval.risk_level === "critical"
    }

    function cardWidth(approval) {
        if (visibleApprovals.length <= 1 || isHighRisk(approval) || cardFlow.width < 680) {
            return Math.max(280, cardFlow.width)
        }
        return Math.max(280, Math.floor((cardFlow.width - cardFlow.spacing) / 2))
    }

    Timer {
        interval: 5000
        repeat: true
        running: root.visible && app.connected
        onTriggered: app.refreshApprovals()
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Page heading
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

                Text {
                    text: qsTr("Asynchronous Approval Inbox")
                    color: t.textPrimary
                    font.pixelSize: t.fontSizeHeading
                    font.weight: Font.DemiBold
                    font.letterSpacing: -0.3
                }
                Chip {
                    label: qsTr("Fail-Closed Policy")
                    fg: t.warning
                    bg: t.warningSoft
                    outlined: true
                }
                Item {
                    Layout.fillWidth: true
                }
                SegmentButton {
                    label: qsTr("All")
                    badge: String(app.approvals.length)
                    active: root.filterMode === "all"
                    pill: true
                    onClicked: root.filterMode = "all"
                }
                SegmentButton {
                    label: qsTr("Local Worktrees")
                    badge: String(root.localCount)
                    active: root.filterMode === "local"
                    pill: true
                    onClicked: root.filterMode = "local"
                }
                SegmentButton {
                    label: qsTr("Remote SSH")
                    badge: String(root.remoteCount)
                    active: root.filterMode === "remote"
                    pill: true
                    onClicked: root.filterMode = "remote"
                }
                IconButton {
                    iconName: "refresh"
                    buttonSize: 26
                    text: qsTr("Refresh")
                    enabled: app.connected
                    onClicked: app.refreshApprovals()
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

                // Empty state
                ColumnLayout {
                    visible: root.visibleApprovals.length === 0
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
                            name: "shield"
                            iconSize: 22
                            color: app.approvals.length === 0 ? t.success : t.textMuted
                        }
                    }
                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        text: app.approvals.length === 0
                              ? qsTr("No pending approvals")
                              : qsTr("No approvals match this filter")
                        color: t.textPrimary
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                    }
                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.maximumWidth: 400
                        text: app.approvals.length === 0
                              ? qsTr("New approval requests appear here with a fail-closed TTL window. Nothing can run unchecked.")
                              : qsTr("Adjust the search query or filter to see other pending requests.")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                    }
                }

                // Approval cards (two-column grid when wide enough)
                Item {
                    visible: root.visibleApprovals.length > 0
                    Layout.fillWidth: true
                    Layout.leftMargin: t.spaceXl
                    Layout.rightMargin: t.spaceXl
                    Layout.topMargin: t.spaceLg
                    implicitHeight: cardFlow.implicitHeight

                    Flow {
                        id: cardFlow
                        width: parent.width
                        spacing: t.spaceMd

                        Repeater {
                            model: root.visibleApprovals
                            delegate: ApprovalCard {
                                width: root.cardWidth(modelData)
                                approval: modelData
                            }
                        }
                    }
                }

                // Trace orchestration card
                Rectangle {
                    visible: root.visibleApprovals.length > 0
                    Layout.fillWidth: true
                    Layout.leftMargin: t.spaceXl
                    Layout.rightMargin: t.spaceXl
                    Layout.bottomMargin: t.spaceXl
                    implicitHeight: dagColumn.implicitHeight + 28
                    radius: t.radiusCard
                    color: t.cardBg
                    border.width: 1
                    border.color: t.hairlineStrong

                    ColumnLayout {
                        id: dagColumn
                        anchors.fill: parent
                        anchors.margins: 14
                        spacing: t.spaceMd

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: t.spaceSm

                            Icon {
                                name: "layers"
                                iconSize: 15
                                color: t.accent
                            }
                            Text {
                                text: qsTr("Trace Orchestration")
                                color: t.textPrimary
                                font.pixelSize: t.fontSizeTitle
                                font.weight: Font.DemiBold
                            }
                            Chip {
                                label: qsTr("W3C trace context")
                                mono: true
                                fg: t.textMuted
                                bg: t.wellBg
                                outlined: true
                            }
                            Item {
                                Layout.fillWidth: true
                            }
                            Text {
                                Layout.maximumWidth: 300
                                text: {
                                    var list = root.visibleApprovals
                                    if (list.length > 0) {
                                        var first = list[0]
                                        if (first.trace_id && first.trace_id.length > 0) {
                                            return "trace_id=" + first.trace_id
                                        }
                                        if (first.id && first.id.length > 0) {
                                            return "approval=" + first.id
                                        }
                                    }
                                    return ""
                                }
                                color: t.textMuted
                                font.pixelSize: t.fontSizeCaption
                                font.family: "monospace"
                                elide: Text.ElideMiddle
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: t.spaceSm

                            // Root node
                            Rectangle {
                                width: Math.min(236, Math.max(180, (dagColumn.width - 80) / 3))
                                implicitHeight: rootNodeColumn.implicitHeight + 22
                                radius: t.radiusControl
                                color: t.wellBg
                                border.width: 1
                                border.color: t.hairlineStrong

                                ColumnLayout {
                                    id: rootNodeColumn
                                    anchors.fill: parent
                                    anchors.margins: 11
                                    spacing: 4

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 6
                                        Text {
                                            Layout.fillWidth: true
                                            text: qsTr("ROOT PROMPT")
                                            color: t.textMuted
                                            font.pixelSize: 10
                                            font.bold: true
                                            font.letterSpacing: 0.6
                                            font.family: "monospace"
                                        }
                                        Rectangle {
                                            implicitWidth: 6
                                            implicitHeight: 6
                                            radius: 3
                                            color: t.accent
                                        }
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("User / Orchestrator")
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeSmall
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: app.activeWorkspaceName.length > 0
                                              ? app.activeWorkspaceName
                                              : qsTr("Local Workbench")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                        font.family: "monospace"
                                        elide: Text.ElideRight
                                    }
                                }
                            }

                            Icon {
                                Layout.alignment: Qt.AlignVCenter
                                name: "arrowRight"
                                iconSize: 16
                                color: t.textMuted
                            }

                            // Driver / approval nodes
                            ColumnLayout {
                                width: Math.min(300, Math.max(190, (dagColumn.width - 140) / 2))
                                spacing: 6

                                Repeater {
                                    model: Math.min(root.visibleApprovals.length, 3)
                                    delegate: Rectangle {
                                        readonly property var approval: root.visibleApprovals[index]
                                        Layout.fillWidth: true
                                        implicitHeight: nodeColumn.implicitHeight + 14
                                        radius: t.radiusControl
                                        color: t.wellBg
                                        border.width: 1
                                        border.color: root.isHighRisk(approval) ? t.warning : t.accent

                                        ColumnLayout {
                                            id: nodeColumn
                                            anchors.fill: parent
                                            anchors.margins: 8
                                            spacing: 2

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 6
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: approval && approval.tool_name && approval.tool_name.length > 0
                                                          ? approval.tool_name : qsTr("Approval Gate")
                                                    color: t.textPrimary
                                                    font.pixelSize: t.fontSizeSmall
                                                    font.weight: Font.DemiBold
                                                    font.family: "monospace"
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    text: qsTr("pending")
                                                    color: root.isHighRisk(approval) ? t.warning : t.accent
                                                    font.pixelSize: t.fontSizeCaption
                                                    font.family: "monospace"
                                                }
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: approval && approval.thread_id
                                                      ? qsTr("Thread") + " " + String(approval.thread_id).substr(0, 14)
                                                      : qsTr("Awaiting decision")
                                                color: t.textMuted
                                                font.pixelSize: t.fontSizeCaption
                                                font.family: "monospace"
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }
                                }
                                Text {
                                    visible: root.visibleApprovals.length > 3
                                    text: qsTr("+%1 more pending").arg(root.visibleApprovals.length - 3)
                                    color: t.textMuted
                                    font.pixelSize: t.fontSizeCaption
                                    font.family: "monospace"
                                }
                            }

                            Icon {
                                Layout.alignment: Qt.AlignVCenter
                                name: "arrowRight"
                                iconSize: 16
                                color: t.textMuted
                            }

                            // Sandbox node
                            Rectangle {
                                width: Math.min(236, Math.max(180, (dagColumn.width - 80) / 3))
                                implicitHeight: sandboxColumn.implicitHeight + 22
                                radius: t.radiusControl
                                color: t.successSoft
                                border.width: 1
                                border.color: t.success

                                ColumnLayout {
                                    id: sandboxColumn
                                    anchors.fill: parent
                                    anchors.margins: 11
                                    spacing: 4

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 6
                                        Icon {
                                            name: "shield"
                                            iconSize: 14
                                            color: t.success
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: qsTr("Isolated Sandbox")
                                            color: t.textPrimary
                                            font.pixelSize: t.fontSizeSmall
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Fail-closed approval gate")
                                        color: t.textSecondary
                                        font.pixelSize: t.fontSizeCaption
                                        wrapMode: Text.Wrap
                                    }
                                    Chip {
                                        label: qsTr("Sandboxed · No Network")
                                        fg: t.success
                                        bg: t.cardBg
                                        outlined: true
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
