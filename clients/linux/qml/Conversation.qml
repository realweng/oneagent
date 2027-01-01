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

    function subagentStatusLabel(status) {
        if (status === "running") {
            return qsTr("Running")
        }
        if (status === "approval_pending") {
            return qsTr("Awaiting approval")
        }
        if (status === "completed") {
            return qsTr("Completed")
        }
        if (status === "failed") {
            return qsTr("Failed")
        }
        if (status === "interrupted") {
            return qsTr("Interrupted")
        }
        return qsTr("Idle")
    }

    function subagentStatusColor(status) {
        if (status === "approval_pending") {
            return t.warning
        }
        if (status === "running") {
            return t.success
        }
        if (status === "completed") {
            return t.accent
        }
        if (status === "failed") {
            return t.danger
        }
        return t.textMuted
    }

    function isolationLabel(mode) {
        if (mode === "worktree") {
            return qsTr("worktree")
        }
        if (mode === "readonly") {
            return qsTr("read-only")
        }
        return mode && mode.length > 0 ? mode : qsTr("read-only")
    }

    function activeSubagentCount() {
        var count = 0
        var list = app.subagents ? app.subagents : []
        for (var i = 0; i < list.length; ++i) {
            if (list[i].status === "running" || list[i].status === "approval_pending") {
                count += 1
            }
        }
        return count
    }

    function checkpointTurnId(entry) {
        if (!entry || entry.kind !== "assistant" || !entry.id) {
            return ""
        }
        if (entry.id.indexOf("stream_") !== 0) {
            return ""
        }
        return entry.id.substring(7)
    }

    function checkpointForTurn(turnId) {
        if (!turnId || !app.checkpoints) {
            return ({})
        }
        var list = app.checkpoints
        for (var i = 0; i < list.length; ++i) {
            if (list[i].turn_id === turnId) {
                return list[i]
            }
        }
        return ({})
    }

    function handoffCapsule(entry) {
        if (!entry || !entry.capsule || typeof entry.capsule !== "object") {
            return ({})
        }
        return entry.capsule
    }

    function handoffWorktree(entry) {
        var capsule = handoffCapsule(entry)
        if (!capsule.worktree || typeof capsule.worktree !== "object") {
            return ({})
        }
        return capsule.worktree
    }

    function handoffComments(entry) {
        var capsule = handoffCapsule(entry)
        return capsule.unresolved_comments && capsule.unresolved_comments.length
                ? capsule.unresolved_comments : []
    }

    function handoffDecisions(entry) {
        var capsule = handoffCapsule(entry)
        return capsule.recent_decisions && capsule.recent_decisions.length
                ? capsule.recent_decisions : []
    }

    function handoffGitStatus(entry) {
        var worktree = handoffWorktree(entry)
        return worktree.git_status && worktree.git_status.length
                ? worktree.git_status : []
    }

    function handoffBreakpoint(entry) {
        if (!entry) {
            return ""
        }
        if (entry.breakpoint && entry.breakpoint.length > 0) {
            return entry.breakpoint
        }
        var capsule = handoffCapsule(entry)
        return capsule.breakpoint_request && capsule.breakpoint_request.length > 0
                ? capsule.breakpoint_request : ""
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

                // Wave 3: driver quota/rate-limit relay banner
                Rectangle {
                    id: quotaBanner
                    readonly property var quota: app.quotaHandoff
                    visible: quota && quota.thread_id !== undefined && quota.thread_id === app.activeThreadId
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? quotaColumn.implicitHeight + 20 : 0
                    color: t.warningSoft

                    Rectangle {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: 1
                        color: t.warning
                        opacity: 0.25
                    }

                    ColumnLayout {
                        id: quotaColumn
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.leftMargin: t.spaceLg
                        anchors.rightMargin: t.spaceLg
                        anchors.topMargin: 10
                        spacing: 6

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: t.spaceSm

                            Icon {
                                name: "alert"
                                iconSize: 15
                                color: t.warning
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Driver quota or rate limit reached")
                                color: t.warning
                                font.pixelSize: t.fontSizeSmall
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }
                            ActionButton {
                                text: qsTr("Dismiss")
                                compact: true
                                variant: "ghost"
                                onClicked: app.dismissQuotaHandoff()
                            }
                        }
                        Text {
                            visible: !!(quotaBanner.quota && quotaBanner.quota.message
                                        && quotaBanner.quota.message.length > 0)
                            Layout.fillWidth: true
                            text: quotaBanner.quota && quotaBanner.quota.message ? quotaBanner.quota.message : ""
                            color: t.textSecondary
                            font.pixelSize: t.fontSizeCaption
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: t.spaceXs
                            visible: !!(quotaBanner.quota && quotaBanner.quota.suggested_drivers
                                        && quotaBanner.quota.suggested_drivers.length > 0)
                            Repeater {
                                model: quotaBanner.quota && quotaBanner.quota.suggested_drivers
                                       ? quotaBanner.quota.suggested_drivers : []
                                delegate: ActionButton {
                                    text: qsTr("Relay to %1").arg(conversation.driverLabel(modelData))
                                    compact: true
                                    variant: "primary"
                                    onClicked: app.relayAfterQuota(modelData)
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                    }
                }

                // Wave 3: handoff / checkpoint / collect notice banner
                Rectangle {
                    visible: app.wave3Notice.length > 0
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? noticeRow.implicitHeight + 16 : 0
                    color: t.accentSoft

                    Rectangle {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: 1
                        color: t.accent
                        opacity: 0.25
                    }

                    RowLayout {
                        id: noticeRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: t.spaceLg
                        anchors.rightMargin: t.spaceMd
                        spacing: t.spaceSm

                        Text {
                            Layout.fillWidth: true
                            text: app.wave3Notice
                            color: t.textPrimary
                            font.pixelSize: t.fontSizeSmall
                            wrapMode: Text.Wrap
                        }
                        ActionButton {
                            text: qsTr("Dismiss")
                            compact: true
                            variant: "ghost"
                            onClicked: app.dismissWave3Notice()
                        }
                    }
                }

                // Wave 3: parallel subagent progress card
                Rectangle {
                    visible: app.subagents.length > 0
                    Layout.fillWidth: true
                    Layout.leftMargin: t.spaceLg
                    Layout.rightMargin: t.spaceLg
                    Layout.topMargin: t.spaceMd
                    Layout.preferredHeight: visible ? subagentColumn.implicitHeight + 20 : 0
                    radius: t.radiusCard
                    color: t.cardBg
                    border.width: 1
                    border.color: t.hairlineStrong

                    ColumnLayout {
                        id: subagentColumn
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        anchors.topMargin: 10
                        spacing: 6

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: t.spaceXs

                            Text {
                                text: "⧉"
                                color: t.accent
                                font.pixelSize: t.fontSizeSmall
                                font.bold: true
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Parallel subagents · %1 (%2 active)")
                                        .arg(app.subagents.length)
                                        .arg(conversation.activeSubagentCount())
                                color: t.textPrimary
                                font.pixelSize: t.fontSizeSmall
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }
                        }

                        Repeater {
                            model: app.subagents
                            delegate: Rectangle {
                                property var sa: modelData
                                Layout.fillWidth: true
                                implicitHeight: subagentRow.implicitHeight + 12
                                radius: t.radiusControl
                                color: t.wellBg

                                RowLayout {
                                    id: subagentRow
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    anchors.topMargin: 6
                                    anchors.bottomMargin: 6
                                    spacing: 8

                                    Rectangle {
                                        implicitWidth: 6
                                        implicitHeight: 6
                                        radius: 3
                                        color: conversation.subagentStatusColor(sa.status)
                                    }
                                    Text {
                                        text: conversation.driverLabel(sa.driver_id)
                                        color: t.textSecondary
                                        font.pixelSize: t.fontSizeCaption
                                        font.weight: Font.DemiBold
                                        font.family: "monospace"
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: sa.title && sa.title.length > 0 ? sa.title : qsTr("New Thread")
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeSmall
                                        font.weight: Font.Medium
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: conversation.isolationLabel(sa.isolation_mode)
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                        font.family: "monospace"
                                    }
                                    Text {
                                        text: conversation.subagentStatusLabel(sa.status)
                                        color: conversation.subagentStatusColor(sa.status)
                                        font.pixelSize: t.fontSizeCaption
                                        font.weight: Font.DemiBold
                                    }
                                    ActionButton {
                                        visible: sa.status === "running" || sa.status === "approval_pending"
                                        text: qsTr("Cancel")
                                        compact: true
                                        variant: "secondary"
                                        onClicked: app.cancelSubagent(app.activeThreadId, sa.thread_id)
                                    }
                                    ActionButton {
                                        visible: !(sa.status === "running" || sa.status === "approval_pending")
                                        text: qsTr("Collect")
                                        compact: true
                                        variant: "ghost"
                                        onClicked: app.collectSubagent(app.activeThreadId, sa.thread_id)
                                    }
                                    ActionButton {
                                        text: qsTr("Open")
                                        compact: true
                                        variant: "ghost"
                                        onClicked: app.selectThread(sa.thread_id)
                                    }
                                }
                            }
                        }
                    }
                }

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
                            property bool handoffExpanded: false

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
                                    Text {
                                        visible: row.entry && row.entry.kind === "handoff"
                                        anchors.centerIn: parent
                                        text: "⇄"
                                        color: t.accent
                                        font.pixelSize: 14
                                        font.bold: true
                                    }
                                    Text {
                                        visible: row.entry && row.entry.kind === "system"
                                        anchors.centerIn: parent
                                        text: "i"
                                        color: t.textSecondary
                                        font.pixelSize: 12
                                        font.bold: true
                                        font.family: "monospace"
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

                                            // Wave 3: per-turn checkpoint actions
                                            RowLayout {
                                                visible: row.entry && row.entry.kind === "assistant"
                                                         && row.entry.streaming !== true
                                                         && conversation.checkpointTurnId(row.entry).length > 0
                                                         && conversation.checkpointForTurn(conversation.checkpointTurnId(row.entry)).id !== undefined
                                                Layout.fillWidth: true
                                                spacing: t.spaceXs

                                                ActionButton {
                                                    text: qsTr("View snapshot diff")
                                                    compact: true
                                                    variant: "ghost"
                                                    onClicked: app.showCheckpointDiff(app.activeThreadId, conversation.checkpointTurnId(row.entry))
                                                }
                                                ActionButton {
                                                    text: qsTr("Restore to this turn")
                                                    compact: true
                                                    variant: "ghost"
                                                    onClicked: app.requestRestoreCheckpoint(app.activeThreadId, conversation.checkpointTurnId(row.entry))
                                                }
                                                Text {
                                                    visible: conversation.checkpointForTurn(conversation.checkpointTurnId(row.entry)).restored_at_ms > 0
                                                    text: qsTr("restored")
                                                    color: t.success
                                                    font.pixelSize: t.fontSizeCaption
                                                    font.weight: Font.Medium
                                                }
                                                Item { Layout.fillWidth: true }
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

                                    // Wave 3: cross-driver handoff capsule card
                                    Rectangle {
                                        visible: row.entry && row.entry.kind === "handoff"
                                        Layout.fillWidth: true
                                        implicitHeight: handoffColumn.implicitHeight + 20
                                        radius: t.radiusCard
                                        color: t.cardBg
                                        border.width: 1
                                        border.color: t.accent

                                        ColumnLayout {
                                            id: handoffColumn
                                            x: 12
                                            y: 10
                                            width: parent.width - 24
                                            spacing: t.spaceXs

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: t.spaceSm

                                                Text {
                                                    text: "⇄"
                                                    color: t.accent
                                                    font.pixelSize: t.fontSizeSmall
                                                    font.bold: true
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: qsTr("Handoff %1 → %2")
                                                            .arg(conversation.driverLabel(row.entry ? row.entry.from_driver_id : ""))
                                                            .arg(conversation.driverLabel(row.entry ? row.entry.to_driver_id : ""))
                                                    color: t.textPrimary
                                                    font.pixelSize: t.fontSizeSmall
                                                    font.weight: Font.DemiBold
                                                    elide: Text.ElideRight
                                                }
                                                Rectangle {
                                                    radius: t.radiusControl
                                                    color: t.wellBg
                                                    implicitWidth: handoffBytes.implicitWidth + 12
                                                    implicitHeight: 20
                                                    Text {
                                                        id: handoffBytes
                                                        anchors.centerIn: parent
                                                        text: qsTr("%1 B capsule").arg(row.entry && row.entry.capsule_bytes ? row.entry.capsule_bytes : 0)
                                                        color: t.textMuted
                                                        font.pixelSize: t.fontSizeCaption
                                                        font.family: "monospace"
                                                    }
                                                }
                                                Rectangle {
                                                    radius: t.radiusControl
                                                    color: t.wellBg
                                                    implicitWidth: handoffToggle.implicitWidth + 12
                                                    implicitHeight: 20

                                                    Text {
                                                        id: handoffToggle
                                                        anchors.centerIn: parent
                                                        text: row.handoffExpanded ? qsTr("Hide details") : qsTr("Capsule details")
                                                        color: t.textSecondary
                                                        font.pixelSize: t.fontSizeCaption
                                                    }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        onClicked: row.handoffExpanded = !row.handoffExpanded
                                                    }
                                                }
                                            }

                                            Text {
                                                visible: row.handoffExpanded
                                                      && conversation.handoffBreakpoint(row.entry).length > 0
                                                Layout.fillWidth: true
                                                text: qsTr("Breakpoint request") + "\n"
                                                      + conversation.handoffBreakpoint(row.entry)
                                                color: t.textSecondary
                                                font.pixelSize: t.fontSizeSmall
                                                lineHeight: 1.3
                                                wrapMode: Text.Wrap
                                                textFormat: Text.PlainText
                                            }
                                            Text {
                                                visible: row.handoffExpanded
                                                      && (conversation.handoffCapsule(row.entry).original_goal
                                                          && conversation.handoffCapsule(row.entry).original_goal.length > 0)
                                                Layout.fillWidth: true
                                                text: qsTr("Original goal") + "\n"
                                                      + (conversation.handoffCapsule(row.entry).original_goal || "")
                                                color: t.textSecondary
                                                font.pixelSize: t.fontSizeSmall
                                                lineHeight: 1.3
                                                wrapMode: Text.Wrap
                                                textFormat: Text.PlainText
                                            }

                                            ColumnLayout {
                                                visible: row.handoffExpanded
                                                         && conversation.handoffDecisions(row.entry).length > 0
                                                Layout.fillWidth: true
                                                spacing: 2
                                                Text {
                                                    text: qsTr("Recent decisions")
                                                    color: t.textMuted
                                                    font.pixelSize: t.fontSizeCaption
                                                    font.weight: Font.DemiBold
                                                }
                                                Repeater {
                                                    model: row.handoffExpanded ? conversation.handoffDecisions(row.entry) : []
                                                    delegate: Text {
                                                        Layout.fillWidth: true
                                                        text: "• " + modelData
                                                        color: t.textSecondary
                                                        font.pixelSize: t.fontSizeSmall
                                                        lineHeight: 1.25
                                                        wrapMode: Text.Wrap
                                                        textFormat: Text.PlainText
                                                    }
                                                }
                                            }

                                            ColumnLayout {
                                                visible: row.handoffExpanded
                                                Layout.fillWidth: true
                                                spacing: 2
                                                Text {
                                                    text: qsTr("Worktree state")
                                                    color: t.textMuted
                                                    font.pixelSize: t.fontSizeCaption
                                                    font.weight: Font.DemiBold
                                                }
                                                Text {
                                                    visible: conversation.handoffGitStatus(row.entry).length === 0
                                                    text: qsTr("clean working tree")
                                                    color: t.textMuted
                                                    font.pixelSize: t.fontSizeSmall
                                                    font.family: "monospace"
                                                }
                                                Repeater {
                                                    model: row.handoffExpanded ? conversation.handoffGitStatus(row.entry) : []
                                                    delegate: Text {
                                                        Layout.fillWidth: true
                                                        text: modelData
                                                        color: t.textSecondary
                                                        font.pixelSize: t.fontSizeCaption
                                                        font.family: "monospace"
                                                        wrapMode: Text.Wrap
                                                        textFormat: Text.PlainText
                                                    }
                                                }
                                                Text {
                                                    visible: !!(conversation.handoffWorktree(row.entry).git_diff_stat
                                                                && conversation.handoffWorktree(row.entry).git_diff_stat.length > 0)
                                                    Layout.fillWidth: true
                                                    text: conversation.handoffWorktree(row.entry).git_diff_stat || ""
                                                    color: t.textSecondary
                                                    font.pixelSize: t.fontSizeCaption
                                                    font.family: "monospace"
                                                    wrapMode: Text.Wrap
                                                    textFormat: Text.PlainText
                                                }
                                            }

                                            ColumnLayout {
                                                visible: row.handoffExpanded
                                                Layout.fillWidth: true
                                                spacing: 2
                                                Text {
                                                    text: qsTr("Unresolved review comments")
                                                    color: t.textMuted
                                                    font.pixelSize: t.fontSizeCaption
                                                    font.weight: Font.DemiBold
                                                }
                                                Text {
                                                    visible: conversation.handoffComments(row.entry).length === 0
                                                    text: qsTr("None")
                                                    color: t.textMuted
                                                    font.pixelSize: t.fontSizeSmall
                                                }
                                                Repeater {
                                                    model: row.handoffExpanded ? conversation.handoffComments(row.entry) : []
                                                    delegate: Text {
                                                        Layout.fillWidth: true
                                                        text: (modelData.file_path || "") + ":" + (modelData.line_number || 0)
                                                              + " [" + (modelData.author || "") + "] " + (modelData.body || "")
                                                        color: t.textSecondary
                                                        font.pixelSize: t.fontSizeSmall
                                                        wrapMode: Text.Wrap
                                                        textFormat: Text.PlainText
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // Wave 3: collected subagent output / system notice
                                    Rectangle {
                                        visible: row.entry && row.entry.kind === "system"
                                        Layout.fillWidth: true
                                        implicitHeight: systemText.implicitHeight + 18
                                        radius: t.radiusControl
                                        color: t.wellBg
                                        border.width: 1
                                        border.color: t.hairline

                                        Text {
                                            id: systemText
                                            x: 10
                                            y: 8
                                            width: parent.width - 20
                                            text: row.entry ? row.entry.text : ""
                                            color: t.textSecondary
                                            font.pixelSize: t.fontSizeSmall
                                            lineHeight: 1.3
                                            wrapMode: Text.Wrap
                                            textFormat: Text.PlainText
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
