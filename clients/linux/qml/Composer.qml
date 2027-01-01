import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: composer
    readonly property var t: theme.tokens
    property bool running: false
    property string driverLabel: "Claude Code"
    property string branchLabel: ""

    readonly property var cfg: app.threadConfig
    readonly property var caps: app.capabilities
    readonly property var ctx: app.contextState
    readonly property bool hasThread: app.activeThreadId.length > 0
    readonly property string currentDriverId: cfg.driver_id && cfg.driver_id.length > 0 ? cfg.driver_id : "claude"
    readonly property string selectedModel: cfg.model && cfg.model.length > 0
                                          ? cfg.model
                                          : (caps.default_model ? caps.default_model : "")
    readonly property var modelOptions: {
        var out = []
        var models = caps.models ? caps.models : []
        for (var i = 0; i < models.length; ++i) {
            var m = models[i]
            var ctxWindow = m.context_window ? m.context_window : 0
            out.push({
                id: m.id,
                label: (m.label && m.label.length > 0 ? m.label : m.id)
                       + (ctxWindow > 0 ? " · " + Math.round(ctxWindow / 1000) + "k" : ""),
                supports_effort: m.supports_effort === true
            })
        }
        return out
    }
    readonly property bool currentModelSupportsEffort: {
        var models = caps.models ? caps.models : []
        for (var i = 0; i < models.length; ++i) {
            if (models[i].id === selectedModel) {
                return models[i].supports_effort === true
            }
        }
        return false
    }
    readonly property bool supportsEffort: (caps.effort_levels ? caps.effort_levels.length : 0) > 0
                                          && currentModelSupportsEffort
    readonly property var effortOptions: {
        var out = [{ id: "", label: qsTr("Default effort") }]
        var levels = caps.effort_levels ? caps.effort_levels : []
        for (var i = 0; i < levels.length; ++i) {
            var level = levels[i]
            out.push({
                id: level,
                label: level.length > 0 ? level.charAt(0).toUpperCase() + level.slice(1) : level
            })
        }
        return out
    }
    readonly property var permissionOptions: {
        var out = []
        var modes = caps.permission_modes ? caps.permission_modes : []
        for (var i = 0; i < modes.length; ++i) {
            var m = modes[i]
            out.push({ id: m.id, label: app.permissionModeLabel(m.id, m.label ? m.label : "") })
        }
        return out
    }
    readonly property string selectedEffort: cfg.reasoning_effort ? cfg.reasoning_effort : ""
    readonly property string selectedPermission: cfg.permission_mode && cfg.permission_mode.length > 0
                                               ? cfg.permission_mode
                                               : (caps.default_permission_mode ? caps.default_permission_mode : "")
    readonly property bool slashActive: input.text.length > 0
                                        && input.text.charAt(0) === "/"
                                        && input.text.indexOf(" ", 1) < 0
                                        && input.text.indexOf("\n", 1) < 0
                                        && input.text.indexOf("\t", 1) < 0
    readonly property var slashItems: {
        var c = caps
        var active = slashActive
        if (!active) {
            return []
        }
        return app.slashSuggestions(input.text)
    }
    property int slashIndex: 0

    onSlashItemsChanged: slashIndex = 0

    color: t.windowBg
    implicitHeight: composerCard.implicitHeight + t.spaceSm + t.spaceMd

    function indexOfId(list, id) {
        for (var i = 0; i < list.length; ++i) {
            if (list[i].id === id) {
                return i
            }
        }
        return 0
    }

    function applySlash(idx) {
        if (idx < 0 || idx >= slashItems.length) {
            return
        }
        var cmd = slashItems[idx]
        input.text = cmd.name + " "
        input.cursorPosition = input.text.length
        input.forceActiveFocus()
    }

    function submit() {
        if (app.connected && app.activeThreadId.length > 0 && input.text.trim().length > 0) {
            app.sendPrompt(input.text)
            input.text = ""
        }
    }

    Rectangle {
        id: composerCard
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: t.spaceLg
        anchors.rightMargin: t.spaceLg
        anchors.bottomMargin: t.spaceMd
        implicitHeight: composerColumn.implicitHeight + 16
        radius: t.radiusCard
        color: t.cardBg
        border.width: 1
        border.color: input.activeFocus ? t.accent : t.hairlineStrong

        ColumnLayout {
            id: composerColumn
            x: 12
            y: 8
            width: parent.width - 24
            spacing: 6

            // Slash command / skill completion popup
            Rectangle {
                visible: composer.slashItems.length > 0 && composer.hasThread
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(slashColumn.implicitHeight + 8, 190)
                radius: t.radiusControl
                color: t.cardBg
                border.width: 1
                border.color: t.hairlineStrong
                clip: true

                ScrollView {
                    anchors.fill: parent
                    anchors.margins: 4
                    clip: true
                    contentWidth: availableWidth
                    contentHeight: slashColumn.implicitHeight
                    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                    Column {
                        id: slashColumn
                        width: parent.width
                        spacing: 2

                        Repeater {
                            model: composer.slashItems
                            delegate: Rectangle {
                                width: slashColumn.width
                                height: 26
                                radius: t.radiusControl
                                color: index === composer.slashIndex ? t.accentSoft : "transparent"

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    spacing: 8

                                    Text {
                                        text: modelData.name ? modelData.name : ""
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeCaption
                                        font.family: "monospace"
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        visible: modelData.args_hint && modelData.args_hint.length > 0
                                        text: modelData.args_hint ? modelData.args_hint : ""
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                        font.family: "monospace"
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: modelData.description ? modelData.description : ""
                                        color: t.textSecondary
                                        font.pixelSize: t.fontSizeCaption
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: app.slashSourceLabel(modelData.source ? modelData.source : "")
                                        color: t.accent
                                        font.pixelSize: t.fontSizeCaption
                                        font.family: "monospace"
                                        font.weight: Font.DemiBold
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        composer.slashIndex = index
                                        composer.applySlash(index)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            TextArea {
                id: input
                Layout.fillWidth: true
                Layout.preferredHeight: 46
                leftPadding: 6
                rightPadding: 6
                topPadding: 5
                bottomPadding: 5
                placeholderText: qsTr("Describe what you want to build…")
                placeholderTextColor: t.textMuted
                color: t.textPrimary
                font.pixelSize: t.fontSizeBody
                wrapMode: TextEdit.Wrap
                selectByMouse: true
                enabled: app.connected && app.activeThreadId.length > 0
                background: Rectangle {
                    color: "transparent"
                    border.width: 0
                }
                Keys.onPressed: function (event) {
                    var ctrl = (event.modifiers & Qt.ControlModifier) !== 0
                    if (composer.slashItems.length > 0 && !ctrl) {
                        if (event.key === Qt.Key_Down) {
                            composer.slashIndex = Math.min(composer.slashIndex + 1, composer.slashItems.length - 1)
                            event.accepted = true
                            return
                        }
                        if (event.key === Qt.Key_Up) {
                            composer.slashIndex = Math.max(composer.slashIndex - 1, 0)
                            event.accepted = true
                            return
                        }
                        if (event.key === Qt.Key_Tab || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            composer.applySlash(composer.slashIndex)
                            event.accepted = true
                            return
                        }
                    }
                    if (event.key === Qt.Key_Return && ctrl) {
                        composer.submit()
                        event.accepted = true
                    }
                }
            }

            // Dynamic driver / model / effort / permission-mode control bar
            RowLayout {
                Layout.fillWidth: true
                spacing: t.spaceXs
                visible: composer.hasThread

                ComboBox {
                    id: driverCombo
                    Layout.preferredWidth: 108
                    Layout.preferredHeight: 26
                    implicitHeight: 26
                    font.pixelSize: t.fontSizeCaption
                    enabled: app.connected
                    model: [
                        { id: "claude", label: "Claude Code" },
                        { id: "codex", label: "Codex" },
                        { id: "kimi", label: "Kimi CLI" }
                    ]
                    textRole: "label"
                    currentIndex: composer.indexOfId(model, composer.currentDriverId)
                    onActivated: function (index) {
                        app.requestDriverSwitch(model[index].id)
                    }
                    background: Rectangle {
                        radius: t.radiusControl
                        color: t.wellBg
                        border.width: 1
                        border.color: driverCombo.activeFocus ? t.accent : t.hairlineStrong
                    }
                    contentItem: Text {
                        leftPadding: 4
                        text: driverCombo.displayText
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeCaption
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                    indicator: Text {
                        x: driverCombo.width - width - 6
                        y: (driverCombo.height - height) / 2
                        text: "▾"
                        color: t.textMuted
                        font.pixelSize: t.fontSizeCaption
                    }
                }

                ComboBox {
                    id: modelCombo
                    Layout.fillWidth: true
                    Layout.minimumWidth: 120
                    Layout.maximumWidth: 220
                    Layout.preferredHeight: 26
                    implicitHeight: 26
                    font.pixelSize: t.fontSizeCaption
                    enabled: app.connected && composer.modelOptions.length > 0
                    model: composer.modelOptions
                    textRole: "label"
                    currentIndex: composer.indexOfId(composer.modelOptions, composer.selectedModel)
                    onActivated: function (index) {
                        app.selectThreadModel(composer.modelOptions[index].id)
                    }
                    background: Rectangle {
                        radius: t.radiusControl
                        color: t.wellBg
                        border.width: 1
                        border.color: modelCombo.activeFocus ? t.accent : t.hairlineStrong
                    }
                    contentItem: Text {
                        leftPadding: 4
                        text: modelCombo.displayText
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeCaption
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                    indicator: Text {
                        x: modelCombo.width - width - 6
                        y: (modelCombo.height - height) / 2
                        text: "▾"
                        color: t.textMuted
                        font.pixelSize: t.fontSizeCaption
                    }
                }

                ComboBox {
                    id: effortCombo
                    visible: composer.supportsEffort
                    Layout.preferredWidth: 92
                    Layout.preferredHeight: 26
                    implicitHeight: 26
                    font.pixelSize: t.fontSizeCaption
                    enabled: app.connected
                    model: composer.effortOptions
                    textRole: "label"
                    currentIndex: composer.indexOfId(composer.effortOptions, composer.selectedEffort)
                    onActivated: function (index) {
                        app.selectThreadEffort(composer.effortOptions[index].id)
                    }
                    background: Rectangle {
                        radius: t.radiusControl
                        color: t.wellBg
                        border.width: 1
                        border.color: effortCombo.activeFocus ? t.accent : t.hairlineStrong
                    }
                    contentItem: Text {
                        leftPadding: 4
                        text: effortCombo.displayText
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeCaption
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                    indicator: Text {
                        x: effortCombo.width - width - 6
                        y: (effortCombo.height - height) / 2
                        text: "▾"
                        color: t.textMuted
                        font.pixelSize: t.fontSizeCaption
                    }
                }

                ComboBox {
                    id: permissionCombo
                    Layout.preferredWidth: 124
                    Layout.preferredHeight: 26
                    implicitHeight: 26
                    font.pixelSize: t.fontSizeCaption
                    enabled: app.connected
                    model: composer.permissionOptions
                    textRole: "label"
                    currentIndex: composer.indexOfId(composer.permissionOptions, composer.selectedPermission)
                    onActivated: function (index) {
                        app.selectThreadPermissionMode(composer.permissionOptions[index].id)
                    }
                    background: Rectangle {
                        radius: t.radiusControl
                        color: t.wellBg
                        border.width: 1
                        border.color: permissionCombo.activeFocus ? t.accent : t.hairlineStrong
                    }
                    contentItem: Text {
                        leftPadding: 4
                        text: permissionCombo.displayText
                        color: t.textSecondary
                        font.pixelSize: t.fontSizeCaption
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                    indicator: Text {
                        x: permissionCombo.width - width - 6
                        y: (permissionCombo.height - height) / 2
                        text: "▾"
                        color: t.textMuted
                        font.pixelSize: t.fontSizeCaption
                    }
                }

                Item { Layout.fillWidth: true }

                // Context usage pill (ring + percent, amber above 80%, click to compact)
                Rectangle {
                    id: contextPill
                    Layout.preferredHeight: 26
                    Layout.preferredWidth: contextRow.implicitWidth + 18
                    radius: 13
                    color: composer.ctx.warning ? t.warningSoft : t.wellBg
                    border.width: 1
                    border.color: composer.ctx.warning ? t.warning : t.hairlineStrong
                    opacity: composer.ctx.compacting ? 0.7 : 1.0

                    RowLayout {
                        id: contextRow
                        anchors.centerIn: parent
                        spacing: 5

                        Rectangle {
                            Layout.preferredWidth: 12
                            Layout.preferredHeight: 12
                            radius: 6
                            color: "transparent"
                            border.width: 2
                            border.color: composer.ctx.warning ? t.warning : t.accent
                        }
                        Text {
                            text: composer.ctx.compacting
                                  ? qsTr("Compacting…")
                                  : Math.round(Number(composer.ctx.context_percent ? composer.ctx.context_percent : 0)) + "%"
                            color: composer.ctx.warning ? t.warning : t.textPrimary
                            font.pixelSize: t.fontSizeCaption
                            font.family: "monospace"
                        }
                    }

                    MouseArea {
                        id: contextMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: composer.hasThread && app.connected && !composer.ctx.compacting
                        onClicked: app.compactActiveThread("")
                    }
                    ToolTip.visible: contextMouse.containsMouse
                    ToolTip.delay: 300
                    ToolTip.text: composer.ctx.warning
                                  ? qsTr("Context %1% (above 80% warning) · %2 / %3 tokens · click to compact")
                                        .arg(Math.round(Number(composer.ctx.context_percent ? composer.ctx.context_percent : 0)))
                                        .arg(composer.ctx.used_tokens ? composer.ctx.used_tokens : 0)
                                        .arg(composer.ctx.context_window ? composer.ctx.context_window : 200000)
                                  : qsTr("Context %1% · %2 / %3 tokens · click to compact")
                                        .arg(Math.round(Number(composer.ctx.context_percent ? composer.ctx.context_percent : 0)))
                                        .arg(composer.ctx.used_tokens ? composer.ctx.used_tokens : 0)
                                        .arg(composer.ctx.context_window ? composer.ctx.context_window : 200000)
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: t.spaceSm

                Chip {
                    label: composer.driverLabel
                    mono: true
                    fg: t.accent
                    bg: t.accentSoft
                }
                Chip {
                    visible: composer.branchLabel.length > 0
                    label: composer.branchLabel
                    mono: true
                    fg: t.textSecondary
                    bg: t.wellBg
                    outlined: true
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTr("Ctrl+Enter to send")
                    color: t.textMuted
                    font.pixelSize: t.fontSizeCaption
                    elide: Text.ElideRight
                }
                ActionButton {
                    visible: composer.running
                    text: qsTr("Stop")
                    variant: "danger"
                    compact: true
                    iconName: "stop"
                    onClicked: app.cancelTurn()
                }
                ActionButton {
                    text: qsTr("Send")
                    variant: "primary"
                    compact: true
                    iconName: "arrowRight"
                    enabled: app.connected && app.activeThreadId.length > 0 && input.text.trim().length > 0
                    onClicked: composer.submit()
                }
            }
        }
    }
}
