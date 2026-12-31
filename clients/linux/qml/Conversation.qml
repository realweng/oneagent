import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: conversation
    readonly property var t: theme.tokens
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

    color: t.windowBg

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
                    font.bold: true
                    elide: Text.ElideRight
                }
                Rectangle {
                    visible: app.approvals.length > 0
                    implicitHeight: 20
                    implicitWidth: pendingLabel.implicitWidth + 14
                    radius: t.radiusChip
                    color: t.warningSoft

                    Text {
                        id: pendingLabel
                        anchors.centerIn: parent
                        text: qsTr("%1 pending").arg(app.approvals.length)
                        color: t.warning
                        font.pixelSize: t.fontSizeSmall
                        font.bold: true
                    }
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.centerIn: parent
                visible: app.activeThreadId.length === 0
                spacing: t.spaceSm

                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    implicitWidth: 56
                    implicitHeight: 56
                    radius: 16
                    color: t.accentSoft
                    border.width: 1
                    border.color: t.hairlineStrong

                    Text {
                        anchors.centerIn: parent
                        text: "OA"
                        color: t.accent
                        font.pixelSize: 20
                        font.bold: true
                    }
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: qsTr("No thread selected")
                    color: t.textPrimary
                    font.pixelSize: 16
                    font.bold: true
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.maximumWidth: 320
                    text: qsTr("Create a thread in the sidebar to start working with your local agent.")
                    color: t.textMuted
                    font.pixelSize: t.fontSizeBody
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }
            }

            ColumnLayout {
                anchors.fill: parent
                visible: app.activeThreadId.length > 0
                spacing: 0

                ScrollView {
                    id: approvalScroll
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? Math.min(contentHeight, 230) : 0
                    Layout.leftMargin: t.spaceLg
                    Layout.rightMargin: t.spaceLg
                    Layout.topMargin: app.approvals.length > 0 ? t.spaceMd : 0
                    visible: app.approvals.length > 0
                    clip: true
                    contentWidth: availableWidth
                    contentHeight: approvalColumn.implicitHeight
                    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                    ColumnLayout {
                        id: approvalColumn
                        width: approvalScroll.availableWidth
                        spacing: t.spaceSm

                        Repeater {
                            model: app.approvals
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
                            width: timeline.width
                            height: delegateColumn.implicitHeight
                            property var entry: modelData

                            ColumnLayout {
                                id: delegateColumn
                                width: parent.width
                                spacing: t.spaceXs

                                Rectangle {
                                    visible: entry && entry.kind === "user"
                                    Layout.alignment: Qt.AlignRight
                                    Layout.preferredWidth: Math.min(delegateColumn.width * 0.78, 620)
                                    implicitHeight: userText.height + 24
                                    radius: t.radiusCard
                                    color: t.accentSoft
                                    border.width: 1
                                    border.color: t.hairlineStrong

                                    Text {
                                        id: userText
                                        x: 12
                                        y: 12
                                        width: parent.width - 24
                                        text: entry ? entry.text : ""
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeBody
                                        wrapMode: Text.Wrap
                                        textFormat: Text.PlainText
                                    }
                                }

                                Rectangle {
                                    visible: entry && entry.kind === "assistant"
                                    Layout.fillWidth: true
                                    implicitHeight: assistantColumn.implicitHeight + 24
                                    radius: t.radiusCard
                                    color: t.cardBg
                                    border.width: 1
                                    border.color: t.hairlineStrong

                                    ColumnLayout {
                                        id: assistantColumn
                                        x: 12
                                        y: 12
                                        width: parent.width - 24
                                        spacing: t.spaceSm

                                        Rectangle {
                                            visible: entry && entry.thought && entry.thought.length > 0
                                            Layout.fillWidth: true
                                            implicitHeight: thoughtText.implicitHeight + 16
                                            radius: t.radiusControl
                                            color: t.wellBg

                                            Text {
                                                id: thoughtText
                                                x: 10
                                                y: 8
                                                width: parent.width - 20
                                                text: qsTr("Thinking") + "\n" + (entry && entry.thought ? entry.thought : "")
                                                color: t.textMuted
                                                font.pixelSize: t.fontSizeSmall
                                                wrapMode: Text.Wrap
                                                textFormat: Text.PlainText
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: entry && entry.text && entry.text.length > 0 ? entry.text : qsTr("…")
                                            color: t.textPrimary
                                            font.pixelSize: t.fontSizeBody
                                            lineHeight: 1.35
                                            wrapMode: Text.Wrap
                                            textFormat: Text.PlainText
                                        }

                                        RowLayout {
                                            visible: entry && entry.streaming === true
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
                                    }
                                }

                                Rectangle {
                                    visible: entry && entry.kind === "tool"
                                    Layout.fillWidth: true
                                    implicitHeight: 34
                                    radius: t.radiusControl
                                    color: t.cardBg
                                    border.width: 1
                                    border.color: t.hairline

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: 12
                                        anchors.rightMargin: 12
                                        spacing: t.spaceSm

                                        Rectangle {
                                            implicitWidth: 6
                                            implicitHeight: 6
                                            radius: 3
                                            color: conversation.toolStatusColor(entry ? entry.status : "")
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: entry && entry.title && entry.title.length > 0
                                                  ? entry.title
                                                  : (entry && entry.tool_kind ? entry.tool_kind : qsTr("Tool"))
                                            color: t.textSecondary
                                            font.pixelSize: t.fontSizeSmall
                                            font.bold: true
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            text: conversation.toolStatusLabel(entry ? entry.status : "")
                                            color: t.textMuted
                                            font.pixelSize: t.fontSizeSmall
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
                    Layout.fillWidth: true
                    running: conversation.running
                }
            }
        }
    }
}
