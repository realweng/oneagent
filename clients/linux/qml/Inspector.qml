import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: inspector
    readonly property var t: theme.tokens
    readonly property string monoFont: "monospace"
    property string tab: "diff"

    color: t.windowBg

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 40px header shared with Conversation, with inline Diff / Skills / Diagnostics switch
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
                anchors.rightMargin: t.spaceSm
                spacing: t.spaceXs

                Text {
                    text: qsTr("Inspector")
                    color: t.textPrimary
                    font.pixelSize: t.fontSizeTitle
                    font.weight: Font.DemiBold
                    font.letterSpacing: -0.2
                }
                Item {
                    Layout.fillWidth: true
                }
                SegmentButton {
                    label: qsTr("Diff")
                    active: inspector.tab === "diff"
                    onClicked: inspector.tab = "diff"
                }
                SegmentButton {
                    label: qsTr("Skills")
                    active: inspector.tab === "skills"
                    onClicked: inspector.tab = "skills"
                }
                SegmentButton {
                    label: qsTr("Diagnostics")
                    active: inspector.tab === "diagnostics"
                    onClicked: inspector.tab = "diagnostics"
                }
                IconButton {
                    iconName: "refresh"
                    buttonSize: 26
                    text: qsTr("Refresh")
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
        }

        // Diff tab
        ColumnLayout {
            visible: inspector.tab === "diff"
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: t.spaceMd
            Layout.rightMargin: t.spaceMd
            Layout.topMargin: t.spaceMd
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
                clip: true

                Flickable {
                    id: diffFlick
                    anchors.fill: parent
                    anchors.margins: 1
                    clip: true
                    contentWidth: Math.max(width, diffText.width + 24)
                    contentHeight: Math.max(height, diffText.height + 20)
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                    ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AsNeeded }

                    Text {
                        id: diffText
                        x: 12
                        y: 10
                        width: Math.max(implicitWidth, 200)
                        text: app.diffText.length > 0 ? app.diffText : qsTr("No changes yet")
                        color: app.diffText.length > 0 ? t.textPrimary : t.textMuted
                        font.family: inspector.monoFont
                        font.pixelSize: t.fontSizeSmall
                        lineHeight: 1.3
                        wrapMode: Text.NoWrap
                        textFormat: Text.PlainText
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
            Layout.topMargin: t.spaceMd
            Layout.bottomMargin: t.spaceMd
            spacing: t.spaceSm

            Text {
                Layout.fillWidth: true
                text: app.activeWorkspacePath.length > 0 ? app.activeWorkspacePath : qsTr("No workspace selected")
                color: t.textMuted
                font.pixelSize: t.fontSizeSmall
                font.family: inspector.monoFont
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
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: t.spaceXs

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: t.spaceSm

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Skill pinning")
                            color: t.textPrimary
                            font.pixelSize: t.fontSizeTitle
                            font.weight: Font.DemiBold
                        }
                        Chip {
                            visible: !!(app.skillStatus && app.skillStatus.locked)
                            label: app.skillStatus && app.skillStatus.locked
                                   ? (app.skillStatus.valid ? qsTr("Locked") : qsTr("Drifted"))
                                   : qsTr("Unlocked")
                            fg: app.skillStatus && app.skillStatus.valid ? t.success : t.warning
                            bg: app.skillStatus && app.skillStatus.valid ? t.successSoft : t.warningSoft
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: app.skillStatus && app.skillStatus.locked
                              ? qsTr("%1 pinned files").arg(app.skillStatus.file_count || 0)
                              : qsTr("No lockfile is present for this workspace.")
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeSmall
                        wrapMode: Text.Wrap
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: !!(app.skillStatus && app.skillStatus.lock_path
                                    && app.skillStatus.lock_path.length > 0)
                        text: qsTr("Lockfile: %1").arg(app.skillStatus && app.skillStatus.lock_path
                                                       ? app.skillStatus.lock_path : "")
                        color: t.textMuted
                        font.pixelSize: t.fontSizeSmall
                        font.family: inspector.monoFont
                        elide: Text.ElideMiddle
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: !!(app.skillStatus && app.skillStatus.message
                                    && app.skillStatus.message.length > 0)
                        text: app.skillStatus && app.skillStatus.message ? app.skillStatus.message : ""
                        color: t.warning
                        font.pixelSize: t.fontSizeSmall
                        wrapMode: Text.Wrap
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: !!(app.skillStatus && app.skillStatus.drift_files
                            && app.skillStatus.drift_files.length > 0)
                text: qsTr("Drifted files")
                color: t.textMuted
                font.pixelSize: t.fontSizeCaption
                font.bold: true
                font.letterSpacing: 0.5
            }

            ListView {
                Layout.fillWidth: true
                visible: !!(app.skillStatus && app.skillStatus.drift_files
                            && app.skillStatus.drift_files.length > 0)
                Layout.preferredHeight: Math.min(contentHeight, 120)
                clip: true
                spacing: 2
                model: app.skillStatus && app.skillStatus.drift_files ? app.skillStatus.drift_files : []

                delegate: Text {
                    width: ListView.view.width
                    text: modelData
                    color: t.warning
                    font.family: inspector.monoFont
                    font.pixelSize: t.fontSizeSmall
                    elide: Text.ElideMiddle
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: t.spaceSm

                ActionButton {
                    Layout.fillWidth: true
                    text: qsTr("Lock Skills")
                    compact: true
                    variant: "secondary"
                    enabled: app.connected
                    onClicked: app.lockSkills()
                }
                ActionButton {
                    Layout.fillWidth: true
                    text: qsTr("Verify Skills")
                    compact: true
                    variant: "primary"
                    enabled: app.connected
                    onClicked: app.verifySkills()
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
            Layout.topMargin: t.spaceMd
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
                    font.weight: Font.DemiBold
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

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: diagInfoColumn.implicitHeight + 20
                radius: t.radiusCard
                color: t.cardBg
                border.width: 1
                border.color: t.hairlineStrong

                ColumnLayout {
                    id: diagInfoColumn
                    anchors.fill: parent
                    anchors.margins: 10
                    spacing: 4

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Log file: %1").arg(app.diagnosticsLogPath)
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeCaption
                        font.family: inspector.monoFont
                        elide: Text.ElideMiddle
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Data directory: %1").arg(app.dataDir)
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeCaption
                        font.family: inspector.monoFont
                        elide: Text.ElideMiddle
                    }
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Daemon socket: %1").arg(app.daemonSocketPath)
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeCaption
                        font.family: inspector.monoFont
                        elide: Text.ElideMiddle
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: t.radiusControl
                color: t.wellBg
                border.width: 1
                border.color: t.hairline
                clip: true

                Flickable {
                    id: daemonInfoFlick
                    anchors.fill: parent
                    anchors.margins: 1
                    clip: true
                    contentWidth: Math.max(width, daemonInfoText.width + 20)
                    contentHeight: Math.max(height, daemonInfoText.height + 16)
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                    ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AsNeeded }

                    Text {
                        id: daemonInfoText
                        x: 10
                        y: 8
                        text: JSON.stringify(app.daemonInfo, null, 2)
                        color: t.textPrimary
                        font.family: inspector.monoFont
                        font.pixelSize: t.fontSizeCaption
                        lineHeight: 1.25
                        wrapMode: Text.NoWrap
                        textFormat: Text.PlainText
                    }
                }
            }
        }
    }
}
