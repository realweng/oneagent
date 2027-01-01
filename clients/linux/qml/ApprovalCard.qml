import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens
    property var approval: ({})
    property bool resolving: false
    property double nowMs: Date.now()

    readonly property string risk: approval && approval.risk_level ? approval.risk_level : "medium"
    readonly property bool highRisk: risk === "high" || risk === "critical"
    readonly property double expiresMs: parseTime(approval ? approval.expires_at : "")
    readonly property double createdMs: parseTime(approval ? approval.created_at : "")
    readonly property int remainingSeconds: expiresMs > 0
                                           ? Math.max(0, Math.ceil((expiresMs - nowMs) / 1000))
                                           : 0
    readonly property real ttlRatio: {
        if (expiresMs <= 0 || createdMs <= 0 || expiresMs <= createdMs) {
            return 0
        }
        return Math.max(0, Math.min(1, (expiresMs - nowMs) / (expiresMs - createdMs)))
    }
    readonly property string traceId: approval && approval.trace_id ? approval.trace_id : ""
    readonly property string approvalId: approval && approval.id ? approval.id : ""
    readonly property string toolName: approval && approval.tool_name && approval.tool_name.length > 0
                                       ? approval.tool_name : qsTr("Tool request")
    readonly property string commandText: approval && approval.command && approval.command.length > 0
                                          ? approval.command
                                          : (approval && approval.target_path ? approval.target_path : "")
    readonly property string targetPath: approval && approval.target_path ? approval.target_path : ""
    readonly property color ttlColor: {
        if (ttlRatio <= 0.15) {
            return t.danger
        }
        if (ttlRatio <= 0.4) {
            return t.warning
        }
        return t.accent
    }

    implicitHeight: cardColumn.implicitHeight + 28
    radius: t.radiusCard
    color: t.cardBg
    border.width: 1
    border.color: highRisk ? t.warning : t.hairlineStrong

    Timer {
        interval: 1000
        repeat: true
        running: root.visible && root.remainingSeconds > 0
        onTriggered: root.nowMs = Date.now()
    }

    Timer {
        id: resolveResetTimer
        interval: 4000
        repeat: false
        onTriggered: root.resolving = false
    }

    function parseTime(value) {
        if (!value) {
            return 0
        }
        var text = String(value)
        var match = text.match(/^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:\d{2})?$/)
        if (!match) {
            return Date.parse(text)
        }
        var fraction = match[2] ? match[2].substr(0, 3) : ""
        while (fraction.length < 3) {
            fraction += "0"
        }
        var zone = match[3] ? match[3] : "Z"
        return Date.parse(match[1] + "." + fraction + zone)
    }

    ColumnLayout {
        id: cardColumn
        x: 14
        y: 14
        width: parent.width - 28
        spacing: t.spaceSm

        RowLayout {
            Layout.fillWidth: true
            spacing: t.spaceSm

            Chip {
                label: root.highRisk ? qsTr("Priority · High risk") : qsTr("Approval required")
                fg: root.highRisk ? t.warning : t.accent
                bg: root.highRisk ? t.warningSoft : t.accentSoft
                uppercase: true
            }
            Chip {
                label: root.toolName
                mono: true
                fg: t.textSecondary
                bg: t.wellBg
                outlined: true
            }
            Item {
                Layout.fillWidth: true
            }
            Text {
                Layout.maximumWidth: 190
                text: root.traceId.length > 0
                      ? qsTr("trace_id") + ": " + root.traceId
                      : (root.approvalId.length > 0 ? qsTr("id") + ": " + root.approvalId : "")
                color: t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.family: "monospace"
                elide: Text.ElideMiddle
            }
        }

        Rectangle {
            visible: root.commandText.length > 0
            Layout.fillWidth: true
            implicitHeight: commandLabel.implicitHeight + 18
            radius: t.radiusControl
            color: t.wellBg
            border.width: 1
            border.color: t.hairline

            Text {
                id: commandLabel
                x: 10
                y: 9
                width: parent.width - 20
                text: root.commandText
                color: t.textPrimary
                font.family: "monospace"
                font.pixelSize: t.fontSizeSmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
                maximumLineCount: 4
                elide: Text.ElideRight
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: t.spaceSm

            Text {
                Layout.fillWidth: true
                text: {
                    var parts = []
                    if (root.targetPath.length > 0 && root.commandText !== root.targetPath) {
                        parts.push(root.targetPath)
                    }
                    if (root.approval && root.approval.thread_id) {
                        parts.push(qsTr("Thread") + " " + String(root.approval.thread_id).substr(0, 12))
                    }
                    return parts.join(" · ")
                }
                color: t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.family: "monospace"
                elide: Text.ElideMiddle
            }
            Text {
                text: root.remainingSeconds > 0
                      ? qsTr("%1s remaining").arg(root.remainingSeconds)
                      : qsTr("Expired")
                color: root.remainingSeconds > 0 ? ttlColor : t.danger
                font.pixelSize: t.fontSizeCaption
                font.family: "monospace"
                font.bold: true
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: t.spaceSm

            Text {
                text: qsTr("TTL Fail-Closed Window")
                color: t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.family: "monospace"
            }
            Item {
                Layout.fillWidth: true
            }
            Text {
                text: root.highRisk ? qsTr("Fail-Closed") : qsTr("Human approval")
                color: root.highRisk ? t.warning : t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.family: "monospace"
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 4
            radius: 2
            color: t.wellBg

            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: parent.width * root.ttlRatio
                radius: 2
                color: root.ttlColor
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: t.spaceSm

            Item {
                Layout.fillWidth: true
            }
            ActionButton {
                text: qsTr("Deny")
                compact: true
                variant: "danger"
                enabled: root.remainingSeconds > 0 && !root.resolving
                onClicked: {
                    root.resolving = true
                    resolveResetTimer.restart()
                    app.resolveApproval(root.approvalId, false)
                }
            }
            ActionButton {
                text: qsTr("Approve")
                compact: true
                variant: "primary"
                enabled: root.remainingSeconds > 0 && !root.resolving
                onClicked: {
                    root.resolving = true
                    resolveResetTimer.restart()
                    app.resolveApproval(root.approvalId, true)
                }
            }
        }
    }
}
