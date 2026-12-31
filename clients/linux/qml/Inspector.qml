import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: inspector
    readonly property var t: theme.tokens
    property string tab: "diff"

    color: t.windowBg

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
                    text: qsTr("Inspector")
                    color: t.textPrimary
                    font.pixelSize: t.fontSizeTitle
                    font.bold: true
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.topMargin: t.spaceSm
            Layout.bottomMargin: t.spaceXs
            spacing: t.spaceXs

            ActionButton {
                text: qsTr("Diff")
                compact: true
                variant: inspector.tab === "diff" ? "primary" : "ghost"
                onClicked: inspector.tab = "diff"
            }
            ActionButton {
                text: qsTr("Skills")
                compact: true
                variant: inspector.tab === "skills" ? "primary" : "ghost"
                onClicked: inspector.tab = "skills"
            }
            ActionButton {
                text: qsTr("Diagnostics")
                compact: true
                variant: inspector.tab === "diagnostics" ? "primary" : "ghost"
                onClicked: inspector.tab = "diagnostics"
            }
            Item {
                Layout.fillWidth: true
            }
            ActionButton {
                text: qsTr("Refresh")
                compact: true
                variant: "ghost"
                enabled: app.connected
                onClicked: {
                    if (inspector.tab === "skills") {
                        app.refreshSkillStatus()
                    } else if (inspector.tab === "diagnostics") {
                        app.refreshAll()
                    } else {
                        app.refreshDiff()
                    }
                }
            }
        }

        // Diff tab
        ColumnLayout {
            visible: inspector.tab === "diff"
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.bottomMargin: t.spaceMd
            spacing: t.spaceSm

            Text {
                Layout.fillWidth: true
                text: app.diffSummary.length > 0 ? app.diffSummary : qsTr("Working tree changes for the active thread")
                color: t.textMuted
                font.pixelSize: t.fontSizeSmall
                elide: Text.ElideRight
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: t.radiusControl
                color: t.wellBg
                border.width: 1
                border.color: t.hairline

                ScrollView {
                    id: diffScroll
                    anchors.fill: parent
                    anchors.margins: 1
                    clip: true
                    contentWidth: diffArea.width
                    contentHeight: diffArea.height
                    ScrollBar.horizontal.policy: ScrollBar.AsNeeded
                    ScrollBar.vertical.policy: ScrollBar.AsNeeded

                    TextArea {
                        id: diffArea
                        width: Math.max(diffScroll.availableWidth, contentWidth + leftPadding + rightPadding)
                        height: Math.max(diffScroll.availableHeight, contentHeight + topPadding + bottomPadding)
                        readOnly: true
                        text: app.diffText
                        placeholderText: qsTr("No changes yet")
                        placeholderTextColor: t.textMuted
                        color: t.textPrimary
                        font.family: "monospace"
                        font.pixelSize: t.fontSizeSmall
                        wrapMode: TextEdit.NoWrap
                        selectByMouse: true
                        background: Rectangle {
                            color: "transparent"
                        }
                    }
                }
            }
        }

        // Skills tab
        ColumnLayout {
            visible: inspector.tab === "skills"
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.bottomMargin: t.spaceMd
            spacing: t.spaceSm

            Text {
                Layout.fillWidth: true
                text: app.activeWorkspacePath.length > 0 ? app.activeWorkspacePath : qsTr("No workspace selected")
                color: t.textMuted
                font.pixelSize: t.fontSizeSmall
                elide: Text.ElideMiddle
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: skillsColumn.implicitHeight + 24
                radius: t.radiusCard
                color: t.cardBg
                border.width: 1
                border.color: t.hairlineStrong

                ColumnLayout {
                    id: skillsColumn
                    x: 12
                    y: 12
                    width: parent.width - 24
                    spacing: t.spaceXs

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: t.spaceSm

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Skill pinning")
                            color: t.textPrimary
                            font.pixelSize: t.fontSizeTitle
                            font.bold: true
                        }
                        Rectangle {
                            implicitHeight: 20
                            implicitWidth: skillStateLabel.implicitWidth + 14
                            radius: t.radiusChip
                            color: app.skillStatus && app.skillStatus.valid ? t.successSoft : t.warningSoft

                            Text {
                                id: skillStateLabel
                                anchors.centerIn: parent
                                text: app.skillStatus && app.skillStatus.locked
                                      ? (app.skillStatus.valid ? qsTr("Locked") : qsTr("Drifted"))
                                      : qsTr("Unlocked")
                                color: app.skillStatus && app.skillStatus.valid ? t.success : t.warning
                                font.pixelSize: t.fontSizeSmall
                                font.bold: true
                            }
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: app.skillStatus && app.skillStatus.locked
                              ? qsTr("%1 pinned files").arg(app.skillStatus.file_count || 0)
                              : qsTr("No lockfile is present for this workspace.")
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeSmall
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: app.skillStatus && app.skillStatus.lock_path && app.skillStatus.lock_path.length > 0
                        text: qsTr("Lockfile: %1").arg(app.skillStatus && app.skillStatus.lock_path ? app.skillStatus.lock_path : "")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        elide: Text.ElideMiddle
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: app.skillStatus && app.skillStatus.message && app.skillStatus.message.length > 0
                        text: app.skillStatus && app.skillStatus.message ? app.skillStatus.message : ""
                        color: t.warning
                        font.pixelSize: t.fontSizeSmall
                        wrapMode: Text.Wrap
                    }
                }
            }

            Text {
                visible: app.skillStatus && app.skillStatus.drift_files && app.skillStatus.drift_files.length > 0
                text: qsTr("Drifted files")
                color: t.textMuted
                font.pixelSize: t.fontSizeSmall
                font.bold: true
            }

            ListView {
                visible: app.skillStatus && app.skillStatus.drift_files && app.skillStatus.drift_files.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(contentHeight, 120)
                clip: true
                spacing: 2
                model: app.skillStatus && app.skillStatus.drift_files ? app.skillStatus.drift_files : []

                delegate: Text {
                    width: ListView.view.width
                    text: modelData
                    color: t.warning
                    font.family: "monospace"
                    font.pixelSize: t.fontSizeSmall
                    elide: Text.ElideMiddle
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: t.spaceSm

                ActionButton {
                    text: qsTr("Lock Skills")
                    compact: true
                    variant: "secondary"
                    enabled: app.connected
                    onClicked: app.lockSkills()
                }
                ActionButton {
                    text: qsTr("Verify Skills")
                    compact: true
                    variant: "primary"
                    enabled: app.connected
                    onClicked: app.verifySkills()
                }
                Item {
                    Layout.fillWidth: true
                }
            }

            Item {
                Layout.fillHeight: true
            }
        }

        // Diagnostics tab
        ColumnLayout {
            visible: inspector.tab === "diagnostics"
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.bottomMargin: t.spaceMd
            spacing: t.spaceSm

            RowLayout {
                Layout.fillWidth: true
                spacing: t.spaceSm

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Client diagnostics")
                    color: t.textPrimary
                    font.pixelSize: t.fontSizeTitle
                    font.bold: true
                }
                ActionButton {
                    text: app.debugEnabled ? qsTr("Disable debug") : qsTr("Enable debug")
                    compact: true
                    variant: app.debugEnabled ? "primary" : "secondary"
                    onClicked: app.setDebugEnabled(!app.debugEnabled)
                }
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("Structured JSONL events with trace_id, duration, bytes, error codes and process RSS.")
                color: t.textMuted
                font.pixelSize: t.fontSizeSmall
                wrapMode: Text.Wrap
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("Log file: %1").arg(app.diagnosticsLogPath)
                color: t.textSecondary
                font.pixelSize: t.fontSizeSmall
                elide: Text.ElideMiddle
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("Data directory: %1").arg(app.dataDir)
                color: t.textSecondary
                font.pixelSize: t.fontSizeSmall
                elide: Text.ElideMiddle
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("Daemon socket: %1").arg(app.daemonSocketPath)
                color: t.textSecondary
                font.pixelSize: t.fontSizeSmall
                elide: Text.ElideMiddle
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: t.radiusControl
                color: t.wellBg
                border.width: 1
                border.color: t.hairline

                ScrollView {
                    id: daemonInfoScroll
                    anchors.fill: parent
                    anchors.margins: 1
                    clip: true
                    contentWidth: availableWidth
                    contentHeight: daemonInfoArea.height

                    TextArea {
                        id: daemonInfoArea
                        width: daemonInfoScroll.availableWidth
                        height: Math.max(daemonInfoScroll.availableHeight, contentHeight + topPadding + bottomPadding)
                        readOnly: true
                        text: JSON.stringify(app.daemonInfo, null, 2)
                        color: t.textPrimary
                        font.family: "monospace"
                        font.pixelSize: t.fontSizeSmall
                        wrapMode: TextEdit.WrapAnywhere
                        selectByMouse: true
                        background: Rectangle {
                            color: "transparent"
                        }
                    }
                }
            }
        }
    }
}
