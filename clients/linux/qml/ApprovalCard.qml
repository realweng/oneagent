import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root
    property var approval: ({})
    readonly property var t: theme.tokens
    readonly property string risk: approval && approval.risk_level ? approval.risk_level : "medium"
    readonly property bool highRisk: risk === "high" || risk === "critical"

    implicitHeight: cardColumn.implicitHeight + 24
    radius: t.radiusCard
    color: t.cardBg
    border.width: 1
    border.color: highRisk ? t.warning : t.hairlineStrong

    ColumnLayout {
        id: cardColumn
        x: 12
        y: 12
        width: parent.width - 24
        spacing: t.spaceSm

        RowLayout {
            Layout.fillWidth: true
            spacing: t.spaceSm

            Rectangle {
                implicitWidth: 8
                implicitHeight: 8
                radius: 4
                color: root.highRisk ? t.warning : t.accent
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("Approval required")
                color: t.textPrimary
                font.pixelSize: t.fontSizeTitle
                font.bold: true
                elide: Text.ElideRight
            }
            Rectangle {
                implicitHeight: 20
                implicitWidth: riskLabel.implicitWidth + 14
                radius: t.radiusChip
                color: root.highRisk ? t.warningSoft : t.accentSoft

                Text {
                    id: riskLabel
                    anchors.centerIn: parent
                    text: root.highRisk ? qsTr("High risk") : qsTr("Review")
                    color: root.highRisk ? t.warning : t.accent
                    font.pixelSize: t.fontSizeSmall
                    font.bold: true
                }
            }
        }

        Text {
            Layout.fillWidth: true
            text: (root.approval && root.approval.tool_name ? root.approval.tool_name : qsTr("Tool request"))
                  + (root.approval && root.approval.target_path ? " · " + root.approval.target_path : "")
            color: t.textSecondary
            font.pixelSize: t.fontSizeSmall
            elide: Text.ElideMiddle
            textFormat: Text.PlainText
        }

        Rectangle {
            visible: root.approval && root.approval.command && root.approval.command.length > 0
            Layout.fillWidth: true
            implicitHeight: commandText.implicitHeight + 16
            radius: t.radiusControl
            color: t.wellBg

            Text {
                id: commandText
                x: 10
                y: 8
                width: parent.width - 20
                text: root.approval && root.approval.command ? root.approval.command : ""
                color: t.textPrimary
                font.family: "monospace"
                font.pixelSize: t.fontSizeSmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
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
                variant: "secondary"
                onClicked: app.resolveApproval(root.approval.id, false)
            }
            ActionButton {
                text: qsTr("Approve")
                compact: true
                variant: "primary"
                onClicked: app.resolveApproval(root.approval.id, true)
            }
        }
    }
}
