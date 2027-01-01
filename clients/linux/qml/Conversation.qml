import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: conversation
    readonly property var t: theme.tokens
    signal newThreadRequested()
    readonly property bool running: {
        var list = app.threads
        for (var i = 0; i < list.length; ++i) {
            var thread = list[i]
            if (thread.id === app.activeThreadId) {
                return thread.status === "running" || thread.status === "approval_pending"
            }
        }
        return false
    }
    readonly property string activeDriver: {
        var list = app.threads
        for (var i = 0; i < list.length; ++i) {
            if (list[i].id === app.activeThreadId) {
                return driverLabel(list[i].driver_id)
            }
        }
        return "Claude Code"
    }
    readonly property string activeBranch: {
        var list = app.threads
        for (var i = 0; i < list.length; ++i) {
            if (list[i].id === app.activeThreadId) {
                return list[i].worktree_branch && list[i].worktree_branch.length > 0
                        ? list[i].worktree_branch : ""
            }
        }
        return ""
    }
    readonly property var threadApprovals: {
        var out = []
        var list = app.approvals
        if (app.activeThreadId.length === 0) {
            return out
        }
        for (var i = 0; i < list.length; ++i) {
            var approval = list[i]
            if (!approval.thread_id || approval.thread_id.length === 0
                    || approval.thread_id === app.activeThreadId) {
                out.push(approval)
            }
        }
        return out
    }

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

    function compactionMethodLabel(method) {
        if (method === "native") {
            return qsTr("native CLI /compact")
        }
        return qsTr("Go core summary")
    }

    function compactionHeader(entry) {
        if (!entry) {
            return ""
        }
        var pct = Number(entry.context_percent ? entry.context_percent : 0).toFixed(1)
        var header = qsTr("Context compacted · %1 · %2 → %3 tokens · %4% context")
                .arg(compactionMethodLabel(entry.method))
                .arg(entry.tokens_before ? entry.tokens_before : 0)
                .arg(entry.tokens_after ? entry.tokens_after : 0)
                .arg(pct)
        if (entry.automatic === true) {
            header += " · " + qsTr("auto")
        }
        return header
    }

    function metricsSummary(entry) {
        var m = entry && entry.metrics ? entry.metrics : null
        if (!m) {
            return ""
        }
        var prefix = m.approx === true ? "~" : ""
        return prefix + qsTr("%1 tok/s · %2s TTFT · %3 out")
                .arg(Number(m.gen_tps ? m.gen_tps : 0).toFixed(1))
                .arg((Number(m.ttft_ms ? m.ttft_ms : 0) / 1000.0).toFixed(1))
                .arg(m.output_tokens ? m.output_tokens : 0)
    }

    function metricsDetail(entry) {
        var m = entry && entry.metrics ? entry.metrics : null
        if (!m) {
            return ""
        }
        var parts = []
        parts.push(qsTr("Input: %1 tokens").arg(m.input_tokens ? m.input_tokens : 0))
        parts.push(qsTr("Cache hit: %1% (%2 read / %3 write)")
                .arg(Number(m.cache_hit_percent ? m.cache_hit_percent : 0).toFixed(1))
                .arg(m.cache_read_input_tokens ? m.cache_read_input_tokens : 0)
                .arg(m.cache_creation_input_tokens ? m.cache_creation_input_tokens : 0))
        parts.push(qsTr("Total: %1s · E2E %2 tok/s")
                .arg((Number(m.total_duration_ms ? m.total_duration_ms : 0) / 1000.0).toFixed(1))
                .arg(Number(m.e2e_tps ? m.e2e_tps : 0).toFixed(1)))
        return parts.join(" · ")
    }

    function toolStatusColor(status) {
        if (status === "completed" || status === "succeeded") {
            return t.success
        }
        if (status === "failed" || status === "error") {
            return t.danger
        }
        if (status === "running" || status === "pending") {
            return t.accent
        }
        return t.textMuted
    }

    function toolStatusLabel(status) {
        if (status === "completed" || status === "succeeded") {
            return qsTr("Completed")
        }
        if (status === "failed" || status === "error") {
            return qsTr("Failed")
        }
        if (status === "running") {
            return qsTr("Running")
        }
        if (status === "pending") {
            return qsTr("Pending")
        }
        return status && status.length > 0 ? status : qsTr("Idle")
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Thread header (40px, aligned with inspector header)
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: t.headerHeight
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
                anchors.rightMargin: t.spaceMd
                spacing: t.spaceSm

                Text {
                    Layout.fillWidth: true
                    text: app.activeThreadId.length > 0 ? app.activeThreadTitle : qsTr("Conversation")
                    color: t.textPrimary
                    font.pixelSize: t.fontSizeTitle
                    font.weight: Font.DemiBold
                    font.letterSpacing: -0.2
                    elide: Text.ElideRight
                }
                Chip {
                    visible: app.activeThreadId.length > 0
                    label: conversation.activeDriver
                    mono: true
                    fg: t.textSecondary
                    bg: t.wellBg
                    outlined: true
                }
                Chip {
                    visible: conversation.activeBranch.length > 0
                    label: conversation.activeBranch
                    mono: true
                    fg: t.accent
                    bg: t.accentSoft
                }
                Chip {
                    visible: conversation.threadApprovals.length > 0
                    label: qsTr("%1 pending").arg(conversation.threadApprovals.length)
                    fg: t.warning
                    bg: t.warningSoft
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            // Empty state
            ColumnLayout {
                anchors.centerIn: parent
                visible: app.activeThreadId.length === 0
                spacing: t.spaceSm

                Image {
                    Layout.alignment: Qt.AlignHCenter
                    source: "qrc:/brand/app-icon-128.png"
                    sourceSize.width: 128
                    sourceSize.height: 128
                    Layout.preferredWidth: 56
                    Layout.preferredHeight: 56
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: qsTr("No thread selected")
                    color: t.textPrimary
                    font.pixelSize: 16
                    font.weight: Font.DemiBold
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.maximumWidth: 340
                    text: qsTr("Create a thread in the sidebar to start working with your local agent.")
                    color: t.textMuted
                    font.pixelSize: t.fontSizeBody
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }
                ActionButton {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 4
                    text: qsTr("New Thread")
                    variant: "secondary"
                    compact: true
                    iconName: "plus"
                    enabled: app.connected
                    onClicked: newThreadRequested()
                }
            }

            ColumnLayout {
                anchors.fill: parent
                visible: app.activeThreadId.length > 0
                spacing: 0

                // Pending approvals belonging to the active thread
                ScrollView {
                    id: approvalScroll
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? Math.min(contentHeight, 244) : 0
                    Layout.leftMargin: t.spaceLg
                    Layout.rightMargin: t.spaceLg
                    Layout.topMargin: visible ? t.spaceMd : 0
                    visible: conversation.threadApprovals.length > 0
                    clip: true
                    contentWidth: availableWidth
                    contentHeight: approvalColumn.implicitHeight
                    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                    ColumnLayout {
                        id: approvalColumn
                        width: approvalScroll.availableWidth
                        spacing: t.spaceSm

                        Repeater {
                            model: conversation.threadApprovals
                            delegate: ApprovalCard {
                                Layout.fillWidth: true
                                approval: modelData
                            }
                        }
                    }
                }

                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    ListView {
                        id: timeline
                        anchors.fill: parent
                        anchors.leftMargin: t.spaceLg
                        anchors.rightMargin: t.spaceLg
                        anchors.topMargin: t.spaceMd
                        anchors.bottomMargin: t.spaceMd
                        visible: app.timeline.length > 0
                        spacing: t.spaceMd
                        clip: true
                        model: app.timeline
                        verticalLayoutDirection: ListView.TopToBottom
                        onCountChanged: Qt.callLater(timeline.positionViewAtEnd)

                        delegate: Item {
                            id: row
                            width: timeline.width
                            height: rowLayout.implicitHeight
                            property var entry: modelData
                            property bool compactExpanded: false

                            RowLayout {
                                id: rowLayout
                                width: parent.width
                                spacing: 12

                                // Fixed 28px avatar column shared by every timeline entry
                                Rectangle {
                                    Layout.alignment: Qt.AlignTop
                                    Layout.preferredWidth: 28
                                    Layout.preferredHeight: 28
                                    radius: 8
                                    color: row.entry && row.entry.kind === "user"
                                           ? t.accentSoft
                                           : (row.entry && row.entry.kind === "tool" ? t.wellBg : t.cardBg)
                                    border.width: 1
                                    border.color: row.entry && row.entry.kind === "assistant" ? t.hairlineStrong : t.hairline

                                    Image {
                                        visible: row.entry && row.entry.kind === "assistant"
                                        anchors.centerIn: parent
                                        source: "qrc:/brand/app-icon-128.png"
                                        sourceSize.width: 48
                                        sourceSize.height: 48
                                        width: 20
                                        height: 20
                                        fillMode: Image.PreserveAspectFit
                                        smooth: true
                                    }
                                    Text {
                                        visible: row.entry && row.entry.kind === "user"
                                        anchors.centerIn: parent
                                        text: "YO"
                                        color: t.accent
                                        font.pixelSize: 9
                                        font.bold: true
                                        font.family: "monospace"
                                    }
                                    Text {
                                        visible: row.entry && row.entry.kind === "compaction"
                                        anchors.centerIn: parent
                                        text: "⟳"
                                        color: t.accent
                                        font.pixelSize: 14
                                        font.bold: true
                                    }
                                    Icon {
                                        visible: row.entry && row.entry.kind === "tool"
                                        anchors.centerIn: parent
                                        name: "terminal"
                                        iconSize: 14
                                        color: t.textSecondary
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: t.spaceXs

                                    // User message bubble
                                    Rectangle {
                                        visible: row.entry && row.entry.kind === "user"
                                        Layout.preferredWidth: Math.min(rowLayout.width - 40, 640)
                                        implicitHeight: userText.implicitHeight + 20
                                        radius: t.radiusCard
                                        color: t.accentSoft
                                        border.width: 1
                                        border.color: t.hairlineStrong

                                        Text {
                                            id: userText
                                            x: 12
                                            y: 10
                                            width: parent.width - 24
                                            text: row.entry ? row.entry.text : ""
                                            color: t.textPrimary
                                            font.pixelSize: t.fontSizeBody
                                            lineHeight: 1.28
                                            wrapMode: Text.Wrap
                                            textFormat: Text.PlainText
                                        }
                                    }

                                    // Assistant card
                                    Rectangle {
                                        visible: row.entry && row.entry.kind === "assistant"
                                        Layout.fillWidth: true
                                        implicitHeight: assistantColumn.implicitHeight + 20
                                        radius: t.radiusCard
                                        color: t.cardBg
                                        border.width: 1
                                        border.color: t.hairlineStrong

                                        ColumnLayout {
                                            id: assistantColumn
                                            x: 12
                                            y: 10
                                            width: parent.width - 24
                                            spacing: t.spaceSm

                                            Rectangle {
                                                visible: !!(row.entry && row.entry.thought && row.entry.thought.length > 0)
                                                Layout.fillWidth: true
                                                implicitHeight: thoughtText.implicitHeight + 14
                                                radius: t.radiusControl
                                                color: t.wellBg

                                                Text {
                                                    id: thoughtText
                                                    x: 10
                                                    y: 7
                                                    width: parent.width - 20
                                                    text: qsTr("Thinking") + "\n" + (row.entry && row.entry.thought ? row.entry.thought : "")
                                                    color: t.textMuted
                                                    font.pixelSize: t.fontSizeSmall
                                                    lineHeight: 1.3
                                                    wrapMode: Text.Wrap
                                                    textFormat: Text.PlainText
                                                }
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                text: row.entry && row.entry.text && row.entry.text.length > 0 ? row.entry.text : qsTr("…")
                                                color: t.textPrimary
                                                font.pixelSize: t.fontSizeBody
                                                lineHeight: 1.35
                                                wrapMode: Text.Wrap
                                                textFormat: Text.PlainText
                                            }

                                            RowLayout {
                                                visible: !!(row.entry && row.entry.streaming === true)
                                                spacing: t.spaceXs

                                                Rectangle {
                                                    implicitWidth: 6
                                                    implicitHeight: 14
                                                    radius: 2
                                                    color: t.accent
                                                }
                                                Text {
                                                    text: qsTr("Generating…")
                                                    color: t.textMuted
                                                    font.pixelSize: t.fontSizeSmall
                                                }
                                            }

                                            // Per-turn TPS footer with hover details
                                            Rectangle {
                                                id: metricsFooter
                                                visible: row.entry && row.entry.kind === "assistant"
                                                         && row.entry.metrics !== undefined
                                                         && ((row.entry.metrics.output_tokens || 0) > 0
                                                             || (row.entry.metrics.gen_tps || 0) > 0)
                                                Layout.fillWidth: true
                                                implicitHeight: metricsText.implicitHeight + 4
                                                color: "transparent"

                                                Text {
                                                    id: metricsText
                                                    anchors.left: parent.left
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: conversation.metricsSummary(row.entry)
                                                    color: t.textMuted
                                                    font.pixelSize: t.fontSizeCaption
                                                    font.family: "monospace"
                                                }
                                                MouseArea {
                                                    id: metricsHover
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                }
                                                ToolTip.visible: metricsHover.containsMouse
                                                ToolTip.delay: 300
                                                ToolTip.text: conversation.metricsDetail(row.entry)
                                            }
                                        }
                                    }

                                    // Compaction divider card (context.compacted)
                                    Rectangle {
                                        visible: row.entry && row.entry.kind === "compaction"
                                        Layout.fillWidth: true
                                        implicitHeight: compactionColumn.implicitHeight + 20
                                        radius: t.radiusCard
                                        color: t.cardBg
                                        border.width: 1
                                        border.color: t.accent

                                        ColumnLayout {
                                            id: compactionColumn
                                            x: 12
                                            y: 10
                                            width: parent.width - 24
                                            spacing: t.spaceXs

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: t.spaceSm

                                                Text {
                                                    text: "⟳"
                                                    color: t.accent
                                                    font.pixelSize: t.fontSizeSmall
                                                    font.bold: true
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: conversation.compactionHeader(row.entry)
                                                    color: t.accent
                                                    font.pixelSize: t.fontSizeSmall
                                                    font.weight: Font.DemiBold
                                                    wrapMode: Text.Wrap
                                                }
                                                Rectangle {
                                                    radius: t.radiusControl
                                                    color: t.wellBg
                                                    implicitWidth: compactionToggle.implicitWidth + 12
                                                    implicitHeight: 20

                                                    Text {
                                                        id: compactionToggle
                                                        anchors.centerIn: parent
                                                        text: row.compactExpanded ? qsTr("Hide summary") : qsTr("Show summary")
                                                        color: t.textSecondary
                                                        font.pixelSize: t.fontSizeCaption
                                                    }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        onClicked: row.compactExpanded = !row.compactExpanded
                                                    }
                                                }
                                            }

                                            Text {
                                                visible: !!(row.entry && row.entry.focus_note && row.entry.focus_note.length > 0)
                                                Layout.fillWidth: true
                                                text: qsTr("Focus: %1").arg(row.entry && row.entry.focus_note ? row.entry.focus_note : "")
                                                color: t.textMuted
                                                font.pixelSize: t.fontSizeCaption
                                                wrapMode: Text.Wrap
                                            }

                                            Text {
                                                visible: row.compactExpanded
                                                Layout.fillWidth: true
                                                text: row.entry ? row.entry.summary : ""
                                                color: t.textSecondary
                                                font.pixelSize: t.fontSizeSmall
                                                lineHeight: 1.3
                                                wrapMode: Text.Wrap
                                                textFormat: Text.PlainText
                                            }
                                        }
                                    }

                                    // Tool step row
                                    Rectangle {
                                        visible: row.entry && row.entry.kind === "tool"
                                        Layout.fillWidth: true
                                        implicitHeight: 32
                                        radius: t.radiusControl
                                        color: t.cardBg
                                        border.width: 1
                                        border.color: t.hairline

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 10
                                            spacing: t.spaceSm

                                            Rectangle {
                                                implicitWidth: 6
                                                implicitHeight: 6
                                                radius: 3
                                                color: conversation.toolStatusColor(row.entry ? row.entry.status : "")
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: row.entry && row.entry.title && row.entry.title.length > 0
                                                      ? row.entry.title
                                                      : (row.entry && row.entry.tool_kind ? row.entry.tool_kind : qsTr("Tool"))
                                                color: t.textSecondary
                                                font.pixelSize: t.fontSizeSmall
                                                font.family: "monospace"
                                                font.weight: Font.Medium
                                                elide: Text.ElideRight
                                            }
                                            Text {
                                                text: conversation.toolStatusLabel(row.entry ? row.entry.status : "")
                                                color: t.textMuted
                                                font.pixelSize: t.fontSizeCaption
                                                font.family: "monospace"
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        visible: app.timeline.length === 0
                        text: qsTr("Send a prompt below to start a new turn.")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeBody
                    }
                }

                Composer {
                    id: composer
                    Layout.fillWidth: true
                    running: conversation.running
                    driverLabel: conversation.activeDriver
                    branchLabel: conversation.activeBranch
                }
            }
        }
    }

}
