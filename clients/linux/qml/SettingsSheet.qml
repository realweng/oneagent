import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root
    readonly property var t: theme.tokens
    property string filterText: ""
    property string page: "general"
    property string leaseScope: "read"
    property double leaseNowMs: Date.now()

    readonly property var navPages: {
        var query = filterText.trim().toLowerCase()
        var defs = [
            { id: "general", label: qsTr("General"), icon: "settings" },
            { id: "appearance", label: qsTr("Appearance"), icon: "sun" },
            { id: "drivers", label: qsTr("CLI Drivers"), icon: "terminal" },
            { id: "outbound", label: qsTr("Outbound MCP"), icon: "globe" },
            { id: "ssh", label: qsTr("SSH Remote Leases"), icon: "shield" },
            { id: "diagnostics", label: qsTr("Diagnostics"), icon: "pulse" }
        ]
        if (query.length === 0) {
            return defs
        }
        var out = []
        for (var i = 0; i < defs.length; ++i) {
            if (defs[i].label.toLowerCase().indexOf(query) >= 0) {
                out.push(defs[i])
            }
        }
        return out
    }

    readonly property var visibleDrivers: {
        var query = filterText.trim().toLowerCase()
        var list = app.drivers
        var out = []
        for (var i = 0; i < list.length; ++i) {
            var driver = list[i]
            var haystack = [
                driver.label || "",
                driver.driver_id || "",
                driver.adapter || "",
                driver.status || "",
                driver.detail || ""
            ].join(" ").toLowerCase()
            if (query.length === 0 || haystack.indexOf(query) >= 0) {
                out.push(driver)
            }
        }
        return out
    }

    readonly property var visibleLeases: {
        var query = filterText.trim().toLowerCase()
        var list = app.leases
        var out = []
        for (var i = 0; i < list.length; ++i) {
            var lease = list[i]
            var haystack = [
                lease.token_masked || "",
                lease.thread_id || "",
                lease.scope || ""
            ].join(" ").toLowerCase()
            if (query.length === 0 || haystack.indexOf(query) >= 0) {
                out.push(lease)
            }
        }
        return out
    }

    color: t.windowBg

    function prefillLeaseThreadId() {
        if (root.page === "ssh" && leaseThreadField.text.trim().length === 0
                && app.activeThreadId.length > 0) {
            leaseThreadField.text = app.activeThreadId
        }
    }

    onPageChanged: {
        prefillLeaseThreadId()
        if (root.page === "general") {
            app.refreshUpdateStatus()
        }
    }

    onVisibleChanged: {
        if (root.visible && root.page === "general") {
            app.refreshUpdateStatus()
        }
    }

    Connections {
        target: app
        function onActiveThreadIdChanged() {
            root.prefillLeaseThreadId()
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.visible && root.page === "ssh"
        onTriggered: root.leaseNowMs = Date.now()
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // Settings navigation sidebar (256px)
        Rectangle {
            Layout.preferredWidth: t.sidebarWidth
            Layout.fillHeight: true
            color: t.sidebarTint

            ColumnLayout {
                anchors.fill: parent
                spacing: 0

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: t.spaceXl
                    Layout.rightMargin: t.spaceXl
                    Layout.topMargin: t.spaceLg
                    Layout.bottomMargin: t.spaceMd
                    spacing: 2

                    Text {
                        text: qsTr("Settings & Diagnostics")
                        color: t.textPrimary
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                        font.letterSpacing: -0.2
                    }
                    Text {
                        text: qsTr("Local Workbench v%1").arg(app.appVersion)
                        color: t.textMuted
                        font.pixelSize: t.fontSizeCaption
                        font.family: "monospace"
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: t.spaceSm
                    Layout.rightMargin: t.spaceSm
                    spacing: 2

                    Repeater {
                        model: root.navPages
                        delegate: SidebarNavItem {
                            Layout.fillWidth: true
                            iconName: modelData.icon
                            label: modelData.label
                            active: root.page === modelData.id
                            onClicked: root.page = modelData.id
                        }
                    }
                }

                Text {
                    visible: root.navPages.length === 0
                    Layout.fillWidth: true
                    Layout.leftMargin: t.spaceXl
                    Layout.rightMargin: t.spaceLg
                    Layout.topMargin: t.spaceSm
                    text: qsTr("No matching settings")
                    color: t.textMuted
                    font.pixelSize: t.fontSizeSmall
                }

                Item {
                    Layout.fillHeight: true
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: t.hairline
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: t.spaceXl
                    Layout.rightMargin: t.spaceMd
                    Layout.topMargin: t.spaceSm
                    Layout.bottomMargin: t.spaceSm
                    spacing: t.spaceSm

                    Rectangle {
                        implicitWidth: 6
                        implicitHeight: 6
                        radius: 3
                        color: app.connected ? t.success : t.danger
                    }
                    Text {
                        Layout.fillWidth: true
                        text: app.connected
                              ? (app.daemonPid > 0 ? qsTr("Daemon Online · PID %1").arg(app.daemonPid) : qsTr("Daemon Online"))
                              : app.statusMessage
                        color: app.connected ? t.textSecondary : t.textMuted
                        font.pixelSize: t.fontSizeCaption
                        font.family: "monospace"
                        elide: Text.ElideRight
                    }
                }
            }
        }

        Rectangle {
            Layout.preferredWidth: 1
            Layout.fillHeight: true
            color: t.hairline
        }

        // Settings content
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            color: t.windowBg

            ScrollView {
                id: settingsScroll
                anchors.fill: parent
                clip: true
                contentWidth: availableWidth
                contentHeight: contentColumn.implicitHeight + 44
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                ColumnLayout {
                    id: contentColumn
                    x: 24
                    y: 20
                    width: Math.max(320, settingsScroll.availableWidth - 48)
                    spacing: t.spaceLg

                    // ---------------- General ----------------
                    ColumnLayout {
                        visible: root.page === "general"
                        Layout.fillWidth: true
                        spacing: t.spaceMd

                        Text {
                            text: qsTr("General")
                            color: t.textPrimary
                            font.pixelSize: t.fontSizeHero
                            font.weight: Font.DemiBold
                            font.letterSpacing: -0.3
                        }
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Language, workspace selection and local daemon overview.")
                            color: t.textMuted
                            font.pixelSize: t.fontSizeSmall
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "globe"
                                    iconSize: 16
                                    color: t.accent
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: qsTr("Interface language")
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeBody
                                        font.weight: Font.Medium
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Switch immediately between English and Simplified Chinese.")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                        wrapMode: Text.Wrap
                                    }
                                }
                                SegmentButton {
                                    label: qsTr("English")
                                    active: app.language === "en_US"
                                    onClicked: app.setLanguage("en_US")
                                }
                                SegmentButton {
                                    label: qsTr("简体中文")
                                    active: app.language === "zh_CN"
                                    onClicked: app.setLanguage("zh_CN")
                                }
                            }
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "folder"
                                    iconSize: 16
                                    color: t.accent
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: qsTr("Workspace")
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeBody
                                        font.weight: Font.Medium
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: app.activeWorkspacePath.length > 0
                                              ? app.activeWorkspacePath
                                              : qsTr("No workspace selected")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                        font.family: "monospace"
                                        elide: Text.ElideMiddle
                                    }
                                }
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                AppTextField {
                                    id: generalWorkspaceField
                                    Layout.fillWidth: true
                                    placeholderText: qsTr("Workspace path")
                                    onAccepted: {
                                        if (text.trim().length > 0) {
                                            app.addWorkspace(text)
                                            text = ""
                                        }
                                    }
                                }
                                ActionButton {
                                    text: qsTr("Add Workspace")
                                    compact: true
                                    variant: "primary"
                                    enabled: app.connected && generalWorkspaceField.text.trim().length > 0
                                    onClicked: {
                                        app.addWorkspace(generalWorkspaceField.text)
                                        generalWorkspaceField.text = ""
                                    }
                                }
                            }
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "server"
                                    iconSize: 16
                                    color: t.accent
                                }
                                Text {
                                    text: qsTr("Local daemon")
                                    color: t.textPrimary
                                    font.pixelSize: t.fontSizeBody
                                    font.weight: Font.Medium
                                }
                                Item {
                                    Layout.fillWidth: true
                                }
                                Chip {
                                    label: app.connected ? qsTr("Online") : qsTr("Offline")
                                    fg: app.connected ? t.success : t.danger
                                    bg: app.connected ? t.successSoft : t.dangerSoft
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Version %1 · PID %2")
                                      .arg(app.daemonVersion.length > 0 ? app.daemonVersion : app.appVersion)
                                      .arg(app.daemonPid > 0 ? app.daemonPid : "—")
                                color: t.textSecondary
                                font.pixelSize: t.fontSizeSmall
                                font.family: "monospace"
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Local UDS socket: %1").arg(app.daemonSocketPath)
                                color: t.textMuted
                                font.pixelSize: t.fontSizeCaption
                                font.family: "monospace"
                                elide: Text.ElideMiddle
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("No TCP listener, no embedded web view, no Rust runtime; all IPC stays on the local Unix domain socket.")
                                color: t.textMuted
                                font.pixelSize: t.fontSizeSmall
                                wrapMode: Text.Wrap
                            }
                        }

                        SettingsCard {
                            id: updateCard

                            readonly property var updateState: app.updateStatus
                            readonly property var check: updateState.check || ({})
                            readonly property var download: updateState.download || ({})
                            readonly property var staged: updateState.staged || ({})
                            readonly property var lastInstall: updateState.last_install || ({})
                            readonly property string phase: updateState.state || ""
                            readonly property bool hasCheck: !!(check.latest_version && check.latest_version.length > 0)
                            readonly property bool hasTitle: !!(check.title && check.title.length > 0)
                            readonly property bool hasNotes: !!(check.notes && check.notes.length > 0)
                            readonly property bool hasAsset: !!(check.asset && check.asset.name && check.asset.name.length > 0)
                            readonly property bool canStart: app.connected && !app.updateBusy
                                                              && (phase === "idle" || phase === "ready" || phase === "error")

                            function phaseLabel(value) {
                                if (value === "checking") {
                                    return qsTr("Checking…")
                                }
                                if (value === "downloading") {
                                    return qsTr("Downloading")
                                }
                                if (value === "ready") {
                                    return qsTr("Ready to install")
                                }
                                if (value === "installing") {
                                    return qsTr("Installing")
                                }
                                if (value === "error") {
                                    return qsTr("Error")
                                }
                                return qsTr("Idle")
                            }

                            function installNotice(install) {
                                if (!install || !install.status) {
                                    return ""
                                }
                                if (install.status === "installer_launched") {
                                    return qsTr("The installer was opened. Finish the installation manually, then restart OneAgent.")
                                }
                                if (install.status === "staged") {
                                    return qsTr("The installer could not be opened. Run the command below manually to install the update.")
                                }
                                if (install.status === "installed") {
                                    return qsTr("The update was installed. Restart OneAgent to use the new version.")
                                }
                                return install.message || ""
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "refresh"
                                    iconSize: 16
                                    color: t.accent
                                }
                                Text {
                                    text: qsTr("Application updates")
                                    color: t.textPrimary
                                    font.pixelSize: t.fontSizeBody
                                    font.weight: Font.Medium
                                }
                                Item {
                                    Layout.fillWidth: true
                                }
                                Chip {
                                    label: updateCard.phaseLabel(updateCard.phase, app.language)
                                    fg: updateCard.phase === "error"
                                        ? t.danger
                                        : (updateCard.phase === "ready"
                                           ? t.success
                                           : (updateCard.phase === "idle" || updateCard.phase === ""
                                              ? t.textSecondary : t.accent))
                                    bg: updateCard.phase === "error"
                                        ? t.dangerSoft
                                        : (updateCard.phase === "ready"
                                           ? t.successSoft
                                           : (updateCard.phase === "idle" || updateCard.phase === ""
                                              ? t.wellBg : t.accentSoft))
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Installed version: %1")
                                      .arg(updateCard.updateState.current_version
                                           && updateCard.updateState.current_version.length > 0
                                           ? updateCard.updateState.current_version
                                           : app.appVersion)
                                color: t.textSecondary
                                font.pixelSize: t.fontSizeSmall
                                font.family: "monospace"
                            }

                            Text {
                                visible: updateCard.hasCheck
                                Layout.fillWidth: true
                                text: updateCard.check.update_available === true
                                      ? qsTr("Latest version: %1 · update available").arg(updateCard.check.latest_version || "")
                                      : qsTr("Latest version: %1 · up to date").arg(updateCard.check.latest_version || "")
                                color: updateCard.check.update_available === true ? t.accent : t.textSecondary
                                font.pixelSize: t.fontSizeSmall
                                font.family: "monospace"
                            }

                            Text {
                                visible: updateCard.hasCheck && updateCard.hasTitle
                                Layout.fillWidth: true
                                text: updateCard.check.title || ""
                                color: t.textPrimary
                                font.pixelSize: t.fontSizeSmall
                                font.weight: Font.Medium
                                wrapMode: Text.Wrap
                                maximumLineCount: 1
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                            }

                            Text {
                                visible: updateCard.hasCheck && updateCard.hasNotes
                                Layout.fillWidth: true
                                text: updateCard.check.notes || ""
                                color: t.textMuted
                                font.pixelSize: t.fontSizeCaption
                                wrapMode: Text.Wrap
                                maximumLineCount: 6
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                            }

                            Text {
                                visible: updateCard.hasCheck && updateCard.check.publisher_verified !== true
                                Layout.fillWidth: true
                                text: updateCard.check.checksum_verified === true
                                      ? qsTr("Checksum verified — publisher signature not configured.")
                                      : qsTr("Publisher signature is not configured for this release.")
                                color: t.warning
                                font.pixelSize: t.fontSizeCaption
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                            }

                            Text {
                                visible: app.updateAssetErrorText.length > 0
                                Layout.fillWidth: true
                                text: app.updateAssetErrorText
                                color: t.danger
                                font.pixelSize: t.fontSizeCaption
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                            }

                            Text {
                                visible: app.updateErrorText.length > 0
                                Layout.fillWidth: true
                                text: app.updateErrorText
                                color: t.danger
                                font.pixelSize: t.fontSizeCaption
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                            }

                            ColumnLayout {
                                visible: updateCard.phase === "downloading"
                                Layout.fillWidth: true
                                spacing: 4
                                Text {
                                    Layout.fillWidth: true
                                    text: updateCard.download.state === "verifying"
                                          ? qsTr("Verifying downloaded file…")
                                          : qsTr("Downloading… %1%").arg(updateCard.download.percent || 0)
                                    color: t.textSecondary
                                    font.pixelSize: t.fontSizeCaption
                                }
                                Rectangle {
                                    Layout.fillWidth: true
                                    implicitHeight: 6
                                    radius: 3
                                    color: t.wellBg
                                    Rectangle {
                                        width: parent.width * Math.max(0, Math.min(100, updateCard.download.percent || 0)) / 100
                                        height: parent.height
                                        radius: 3
                                        color: t.accent
                                    }
                                }
                            }

                            Text {
                                visible: updateCard.staged.verified === true
                                Layout.fillWidth: true
                                text: qsTr("Verified package ready to install: %1").arg(updateCard.staged.name || "")
                                color: t.textSecondary
                                font.pixelSize: t.fontSizeCaption
                                font.family: "monospace"
                                elide: Text.ElideMiddle
                            }

                            Text {
                                visible: updateCard.installNotice(updateCard.lastInstall, app.language).length > 0
                                Layout.fillWidth: true
                                text: updateCard.installNotice(updateCard.lastInstall, app.language)
                                color: t.textSecondary
                                font.pixelSize: t.fontSizeCaption
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                            }

                            Text {
                                visible: !!updateCard.lastInstall.command_hint
                                         && updateCard.lastInstall.command_hint.length > 0
                                Layout.fillWidth: true
                                text: updateCard.lastInstall.command_hint || ""
                                color: t.textPrimary
                                font.pixelSize: t.fontSizeCaption
                                font.family: "monospace"
                                wrapMode: Text.WrapAnywhere
                                textFormat: Text.PlainText
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                ActionButton {
                                    text: qsTr("Check for updates")
                                    compact: true
                                    variant: "primary"
                                    iconName: "refresh"
                                    enabled: updateCard.canStart
                                    onClicked: app.checkForUpdate()
                                }
                                ActionButton {
                                    text: qsTr("Download")
                                    compact: true
                                    variant: "secondary"
                                    iconName: "arrowRight"
                                    visible: updateCard.check.update_available === true && updateCard.hasAsset
                                    enabled: updateCard.canStart
                                    onClicked: app.downloadUpdate()
                                }
                                ActionButton {
                                    text: qsTr("Cancel")
                                    compact: true
                                    variant: "danger"
                                    iconName: "close"
                                    visible: updateCard.phase === "downloading"
                                    enabled: app.connected && !app.updatePending
                                    onClicked: app.cancelUpdate()
                                }
                                ActionButton {
                                    text: qsTr("Install / Open Installer")
                                    compact: true
                                    variant: "primary"
                                    iconName: "play"
                                    visible: updateCard.staged.verified === true
                                    enabled: app.connected && !app.updateBusy
                                    onClicked: app.installUpdate()
                                }
                                Item {
                                    Layout.fillWidth: true
                                }
                            }
                        }
                    }

                    // ---------------- Appearance ----------------
                    ColumnLayout {
                        visible: root.page === "appearance"
                        Layout.fillWidth: true
                        spacing: t.spaceMd

                        Text {
                            text: qsTr("Appearance")
                            color: t.textPrimary
                            font.pixelSize: t.fontSizeHero
                            font.weight: Font.DemiBold
                            font.letterSpacing: -0.3
                        }
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Choose a light or dark workspace theme. Both keep every pane on the same cool colour temperature.")
                            color: t.textMuted
                            font.pixelSize: t.fontSizeSmall
                            wrapMode: Text.Wrap
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: t.spaceMd

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 122
                                radius: t.radiusCard
                                color: t.cardBg
                                border.width: app.themeMode === "light" ? 2 : 1
                                border.color: app.themeMode === "light" ? t.accent : t.hairlineStrong

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 14
                                    spacing: t.spaceSm

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Icon {
                                            name: "sun"
                                            iconSize: 16
                                            color: app.themeMode === "light" ? t.accent : t.textSecondary
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: qsTr("Light")
                                            color: t.textPrimary
                                            font.pixelSize: t.fontSizeBody
                                            font.weight: Font.DemiBold
                                        }
                                        Icon {
                                            visible: app.themeMode === "light"
                                            name: "check"
                                            iconSize: 14
                                            color: t.accent
                                        }
                                    }
                                    RowLayout {
                                        spacing: 6
                                        Rectangle { implicitWidth: 28; implicitHeight: 18; radius: 4; color: "#F8FAFC"; border.width: 1; border.color: "#160F172A" }
                                        Rectangle { implicitWidth: 28; implicitHeight: 18; radius: 4; color: "#FFFFFF"; border.width: 1; border.color: "#240F172A" }
                                        Rectangle { implicitWidth: 28; implicitHeight: 18; radius: 4; color: "#F3F6FB"; border.width: 1; border.color: "#160F172A" }
                                        Rectangle { implicitWidth: 28; implicitHeight: 18; radius: 4; color: "#4F46E5" }
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Daylight Slate · high-clarity daylight workspace")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeSmall
                                        wrapMode: Text.Wrap
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: app.setThemeMode("light")
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 122
                                radius: t.radiusCard
                                color: t.cardBg
                                border.width: app.themeMode === "dark" ? 2 : 1
                                border.color: app.themeMode === "dark" ? t.accent : t.hairlineStrong

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 14
                                    spacing: t.spaceSm

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Icon {
                                            name: "moon"
                                            iconSize: 16
                                            color: app.themeMode === "dark" ? t.accent : t.textSecondary
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: qsTr("Dark")
                                            color: t.textPrimary
                                            font.pixelSize: t.fontSizeBody
                                            font.weight: Font.DemiBold
                                        }
                                        Icon {
                                            visible: app.themeMode === "dark"
                                            name: "check"
                                            iconSize: 14
                                            color: t.accent
                                        }
                                    }
                                    RowLayout {
                                        spacing: 6
                                        Rectangle { implicitWidth: 28; implicitHeight: 18; radius: 4; color: "#0B1222"; border.width: 1; border.color: "#24FFFFFF" }
                                        Rectangle { implicitWidth: 28; implicitHeight: 18; radius: 4; color: "#131C31"; border.width: 1; border.color: "#24FFFFFF" }
                                        Rectangle { implicitWidth: 28; implicitHeight: 18; radius: 4; color: "#070D1A"; border.width: 1; border.color: "#24FFFFFF" }
                                        Rectangle { implicitWidth: 28; implicitHeight: 18; radius: 4; color: "#6366F1" }
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Obsidian Navy · low-glare dark workspace")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeSmall
                                        wrapMode: Text.Wrap
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: app.setThemeMode("dark")
                                }
                            }
                        }

                    }

                    // ---------------- CLI Drivers ----------------
                    ColumnLayout {
                        visible: root.page === "drivers"
                        Layout.fillWidth: true
                        spacing: t.spaceMd

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: t.spaceSm
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                Text {
                                    text: qsTr("CLI Drivers & Doctor")
                                    color: t.textPrimary
                                    font.pixelSize: t.fontSizeHero
                                    font.weight: Font.DemiBold
                                    font.letterSpacing: -0.3
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("Manage local agent adapters and run a live doctor against the daemon.")
                                    color: t.textMuted
                                    font.pixelSize: t.fontSizeSmall
                                    wrapMode: Text.Wrap
                                }
                            }
                            Chip {
                                label: qsTr("Local-First Sandbox Active")
                                fg: t.success
                                bg: t.successSoft
                                outlined: true
                            }
                            ActionButton {
                                text: qsTr("Run Doctor")
                                compact: true
                                variant: "primary"
                                iconName: "pulse"
                                enabled: app.connected
                                onClicked: app.refreshDrivers()
                            }
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "terminal"
                                    iconSize: 16
                                    color: t.accent
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: qsTr("Tier-1 CLI Drivers & Doctor")
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeBody
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Native and built-in adapters enforced by the OneAgent runtime.")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                        wrapMode: Text.Wrap
                                    }
                                }
                                Text {
                                    visible: app.drivers.length > 0
                                    text: qsTr("%1 drivers checked").arg(app.drivers.length)
                                    color: t.textMuted
                                    font.pixelSize: t.fontSizeCaption
                                    font.family: "monospace"
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 1
                                color: t.hairline
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 12
                                Text {
                                    Layout.fillWidth: false
                                    Layout.preferredWidth: 150
                                    Layout.minimumWidth: 150
                                    Layout.maximumWidth: 150
                                    text: qsTr("DRIVER")
                                    color: t.textMuted
                                    font.pixelSize: 10
                                    font.bold: true
                                    font.letterSpacing: 0.6
                                }
                                Text {
                                    Layout.fillWidth: false
                                    Layout.preferredWidth: 160
                                    Layout.minimumWidth: 160
                                    Layout.maximumWidth: 160
                                    text: qsTr("ADAPTER")
                                    color: t.textMuted
                                    font.pixelSize: 10
                                    font.bold: true
                                    font.letterSpacing: 0.6
                                }
                                Text {
                                    Layout.fillWidth: false
                                    Layout.preferredWidth: 104
                                    Layout.minimumWidth: 104
                                    Layout.maximumWidth: 104
                                    text: qsTr("STATUS")
                                    color: t.textMuted
                                    font.pixelSize: 10
                                    font.bold: true
                                    font.letterSpacing: 0.6
                                }
                                Text {
                                    Layout.fillWidth: false
                                    Layout.preferredWidth: 84
                                    Layout.minimumWidth: 84
                                    Layout.maximumWidth: 84
                                    text: qsTr("PROTOCOL")
                                    color: t.textMuted
                                    font.pixelSize: 10
                                    font.bold: true
                                    font.letterSpacing: 0.6
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("POLICY")
                                    color: t.textMuted
                                    font.pixelSize: 10
                                    font.bold: true
                                    font.letterSpacing: 0.6
                                }
                            }

                            Text {
                                visible: app.drivers.length === 0
                                Layout.fillWidth: true
                                text: app.connected
                                      ? qsTr("Run Doctor to inspect adapter availability.")
                                      : qsTr("Connect to the local daemon to run the driver doctor.")
                                color: t.textMuted
                                font.pixelSize: t.fontSizeSmall
                            }
                            Text {
                                visible: app.drivers.length > 0 && root.visibleDrivers.length === 0
                                Layout.fillWidth: true
                                text: qsTr("No drivers match this filter.")
                                color: t.textMuted
                                font.pixelSize: t.fontSizeSmall
                            }

                            Repeater {
                                model: root.visibleDrivers
                                delegate: ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 6

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 1
                                        color: t.hairline
                                    }
                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 12

                                        ColumnLayout {
                                            Layout.fillWidth: false
                                            Layout.preferredWidth: 150
                                            Layout.minimumWidth: 150
                                            Layout.maximumWidth: 150
                                            spacing: 0
                                            Text {
                                                Layout.fillWidth: true
                                                text: modelData.label || modelData.driver_id || ""
                                                color: t.textPrimary
                                                font.pixelSize: t.fontSizeSmall
                                                font.weight: Font.DemiBold
                                                elide: Text.ElideRight
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: modelData.driver_id || ""
                                                color: t.textMuted
                                                font.pixelSize: 10
                                                font.family: "monospace"
                                                elide: Text.ElideRight
                                            }
                                        }
                                        Text {
                                            Layout.fillWidth: false
                                            Layout.preferredWidth: 160
                                            Layout.minimumWidth: 160
                                            Layout.maximumWidth: 160
                                            text: modelData.adapter || ""
                                            color: t.textSecondary
                                            font.pixelSize: t.fontSizeSmall
                                            elide: Text.ElideRight
                                        }
                                        Item {
                                            Layout.fillWidth: false
                                            Layout.preferredWidth: 104
                                            Layout.minimumWidth: 104
                                            Layout.maximumWidth: 104
                                            Layout.preferredHeight: 20
                                            Chip {
                                                anchors.verticalCenter: parent.verticalCenter
                                                label: modelData.status === "ready" ? qsTr("Ready") : qsTr("Unavailable")
                                                fg: modelData.status === "ready" ? t.success : t.warning
                                                bg: modelData.status === "ready" ? t.successSoft : t.warningSoft
                                            }
                                        }
                                        Text {
                                            Layout.fillWidth: false
                                            Layout.preferredWidth: 84
                                            Layout.minimumWidth: 84
                                            Layout.maximumWidth: 84
                                            text: modelData.protocol || ""
                                            color: t.textSecondary
                                            font.pixelSize: t.fontSizeCaption
                                            font.family: "monospace"
                                            elide: Text.ElideRight
                                        }
                                        Item {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 20
                                            Chip {
                                                anchors.left: parent.left
                                                anchors.verticalCenter: parent.verticalCenter
                                                visible: modelData.status === "ready"
                                                label: modelData.policy || ""
                                                fg: t.textSecondary
                                                bg: t.elevatedHoverBg
                                            }
                                            Text {
                                                anchors.left: parent.left
                                                anchors.verticalCenter: parent.verticalCenter
                                                visible: modelData.status !== "ready"
                                                text: "—"
                                                color: t.textMuted
                                                font.pixelSize: t.fontSizeSmall
                                            }
                                        }
                                    }
                                    Text {
                                        visible: !!(modelData.detail && modelData.detail.length > 0)
                                        Layout.fillWidth: true
                                        Layout.leftMargin: 0
                                        text: modelData.detail || ""
                                        color: t.warning
                                        font.pixelSize: 10
                                        font.family: "monospace"
                                        elide: Text.ElideMiddle
                                    }
                                }
                            }
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "layers"
                                    iconSize: 16
                                    color: t.accent
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: qsTr("Custom ACP profiles")
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeBody
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Hot-patch profiles are loaded from ONEAGENT_ADAPTERS_DIR (default ~/.oneagent/adapters) and must match their sha256 pin before use.")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeSmall
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }
                        }
                    }

                    // ---------------- Outbound MCP ----------------
                    ColumnLayout {
                        visible: root.page === "outbound"
                        Layout.fillWidth: true
                        spacing: t.spaceMd

                        Text {
                            text: qsTr("Outbound MCP")
                            color: t.textPrimary
                            font.pixelSize: t.fontSizeHero
                            font.weight: Font.DemiBold
                            font.letterSpacing: -0.3
                        }
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Local-first MCP bridge and the daemon capability surface.")
                            color: t.textMuted
                            font.pixelSize: t.fontSizeSmall
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "globe"
                                    iconSize: 16
                                    color: t.accent
                                }
                                Text {
                                    text: qsTr("Daemon capabilities")
                                    color: t.textPrimary
                                    font.pixelSize: t.fontSizeBody
                                    font.weight: Font.DemiBold
                                }
                            }
                            Flow {
                                Layout.fillWidth: true
                                spacing: 6
                                Repeater {
                                    model: app.daemonInfo && app.daemonInfo.capabilities ? app.daemonInfo.capabilities : []
                                    delegate: Chip {
                                        label: String(modelData)
                                        mono: true
                                        fg: t.textSecondary
                                        bg: t.wellBg
                                        outlined: true
                                    }
                                }
                            }
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "terminal"
                                    iconSize: 16
                                    color: t.accent
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 4
                                    Text {
                                        text: qsTr("Local stdio bridge")
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeBody
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("External agents connect through oneagent mcp-stdio. Every outbound remote SSH call is gated by the local approval engine and fails closed if a lease cannot be verified.")
                                        color: t.textSecondary
                                        font.pixelSize: t.fontSizeSmall
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }
                        }
                    }

                    // ---------------- SSH Remote Leases ----------------
                    ColumnLayout {
                        visible: root.page === "ssh"
                        Layout.fillWidth: true
                        spacing: t.spaceMd

                        Text {
                            text: qsTr("SSH Remote Leases")
                            color: t.textPrimary
                            font.pixelSize: t.fontSizeHero
                            font.weight: Font.DemiBold
                            font.letterSpacing: -0.3
                        }
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Issue scoped, short-lived MCP lease tokens for remote SSH agent tool invocation.")
                            color: t.textMuted
                            font.pixelSize: t.fontSizeSmall
                            wrapMode: Text.Wrap
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "shield"
                                    iconSize: 16
                                    color: t.accent
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: qsTr("Issue lease token")
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeBody
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Raw tokens are kept only in the native client process and are never written to logs or disk.")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                Layout.topMargin: 2
                                spacing: t.spaceMd

                                ColumnLayout {
                                    Layout.preferredWidth: 280
                                    spacing: 4
                                    Text {
                                        text: qsTr("Thread ID")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                    }
                                    AppTextField {
                                        id: leaseThreadField
                                        Layout.fillWidth: true
                                        placeholderText: qsTr("Thread ID")
                                        Component.onCompleted: root.prefillLeaseThreadId()
                                    }
                                }
                                ColumnLayout {
                                    spacing: 4
                                    Text {
                                        text: qsTr("Scope")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                    }
                                    RowLayout {
                                        spacing: 4
                                        SegmentButton {
                                            label: qsTr("Read-only")
                                            active: root.leaseScope === "read"
                                            onClicked: root.leaseScope = "read"
                                        }
                                        SegmentButton {
                                            label: qsTr("Write")
                                            active: root.leaseScope === "write"
                                            onClicked: root.leaseScope = "write"
                                        }
                                    }
                                }
                                ColumnLayout {
                                    Layout.preferredWidth: 120
                                    spacing: 4
                                    Text {
                                        text: qsTr("TTL (seconds)")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                    }
                                    AppTextField {
                                        id: leaseTtlField
                                        Layout.fillWidth: true
                                        text: "900"
                                        placeholderText: qsTr("TTL seconds")
                                        inputMethodHints: Qt.ImhDigitsOnly
                                        validator: IntValidator { bottom: 30; top: 86400 }
                                    }
                                }
                                Item {
                                    Layout.fillWidth: true
                                }
                                ActionButton {
                                    text: qsTr("Issue Token")
                                    compact: true
                                    variant: "primary"
                                    iconName: "plus"
                                    enabled: app.connected && leaseThreadField.text.trim().length > 0
                                             && leaseTtlField.text.length > 0
                                    onClicked: {
                                        var ttl = parseInt(leaseTtlField.text)
                                        if (isNaN(ttl)) {
                                            ttl = 900
                                        }
                                        app.issueLease(leaseThreadField.text.trim(), root.leaseScope, ttl)
                                    }
                                }
                            }
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("Active leases")
                                    color: t.textPrimary
                                    font.pixelSize: t.fontSizeBody
                                    font.weight: Font.DemiBold
                                }
                                Text {
                                    text: qsTr("%1 in this session").arg(app.leases.length)
                                    color: t.textMuted
                                    font.pixelSize: t.fontSizeCaption
                                    font.family: "monospace"
                                }
                            }
                            Text {
                                visible: app.leases.length === 0
                                Layout.fillWidth: true
                                text: qsTr("No leases issued in this session.")
                                color: t.textMuted
                                font.pixelSize: t.fontSizeSmall
                            }
                            Text {
                                visible: app.leases.length > 0 && root.visibleLeases.length === 0
                                Layout.fillWidth: true
                                text: qsTr("No leases match this filter.")
                                color: t.textMuted
                                font.pixelSize: t.fontSizeSmall
                            }
                            Repeater {
                                model: root.visibleLeases
                                delegate: Rectangle {
                                    property double nowMs: root.leaseNowMs
                                    readonly property double expiresMs: modelData.expires_ms ? modelData.expires_ms : 0
                                    readonly property int remainingSeconds: expiresMs > 0
                                                                           ? Math.max(0, Math.ceil((expiresMs - nowMs) / 1000))
                                                                           : 0
                                    Layout.fillWidth: true
                                    implicitHeight: leaseRow.implicitHeight + 20
                                    radius: t.radiusControl
                                    color: t.wellBg
                                    border.width: 1
                                    border.color: t.hairline

                                    RowLayout {
                                        id: leaseRow
                                        anchors.fill: parent
                                        anchors.margins: 10
                                        spacing: t.spaceSm

                                        Icon {
                                            name: "link"
                                            iconSize: 15
                                            color: t.accent
                                        }
                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 2
                                            Text {
                                                Layout.fillWidth: true
                                                text: modelData.token_masked || ""
                                                color: t.textPrimary
                                                font.pixelSize: t.fontSizeSmall
                                                font.family: "monospace"
                                                elide: Text.ElideMiddle
                                            }
                                            RowLayout {
                                                spacing: 6
                                                Chip {
                                                    label: modelData.scope || "read"
                                                    mono: true
                                                    fg: t.accent
                                                    bg: t.accentSoft
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: (modelData.thread_id && modelData.thread_id.length > 0
                                                           ? modelData.thread_id : qsTr("unbound thread"))
                                                          + " · " + qsTr("expires in %1s").arg(remainingSeconds)
                                                    color: t.textMuted
                                                    font.pixelSize: t.fontSizeCaption
                                                    font.family: "monospace"
                                                    elide: Text.ElideMiddle
                                                }
                                            }
                                        }
                                        ActionButton {
                                            text: qsTr("Revoke")
                                            compact: true
                                            variant: "danger"
                                            iconName: "trash"
                                            onClicked: app.revokeLease(modelData.id)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ---------------- Diagnostics ----------------
                    ColumnLayout {
                        visible: root.page === "diagnostics"
                        Layout.fillWidth: true
                        spacing: t.spaceMd

                        Text {
                            text: qsTr("Diagnostics")
                            color: t.textPrimary
                            font.pixelSize: t.fontSizeHero
                            font.weight: Font.DemiBold
                            font.letterSpacing: -0.3
                        }
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Structured traces, local runtime paths and daemon status.")
                            color: t.textMuted
                            font.pixelSize: t.fontSizeSmall
                        }

                        SettingsCard {
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: t.spaceSm
                                Icon {
                                    name: "pulse"
                                    iconSize: 16
                                    color: t.accent
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: qsTr("Debug diagnostics")
                                        color: t.textPrimary
                                        font.pixelSize: t.fontSizeBody
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Writes structured diagnostics to linux-debug.jsonl. Restart the daemon with --debug to capture daemon logs.")
                                        color: t.textMuted
                                        font.pixelSize: t.fontSizeCaption
                                        wrapMode: Text.Wrap
                                    }
                                }
                                ActionButton {
                                    text: app.debugEnabled ? qsTr("Disable debug") : qsTr("Enable debug")
                                    compact: true
                                    variant: app.debugEnabled ? "primary" : "secondary"
                                    onClicked: app.setDebugEnabled(!app.debugEnabled)
                                }
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 1
                                color: t.hairline
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Log file: %1").arg(app.diagnosticsLogPath)
                                color: t.textSecondary
                                font.pixelSize: t.fontSizeCaption
                                font.family: "monospace"
                                elide: Text.ElideMiddle
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Data directory: %1").arg(app.dataDir)
                                color: t.textSecondary
                                font.pixelSize: t.fontSizeCaption
                                font.family: "monospace"
                                elide: Text.ElideMiddle
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Daemon socket: %1").arg(app.daemonSocketPath)
                                color: t.textSecondary
                                font.pixelSize: t.fontSizeCaption
                                font.family: "monospace"
                                elide: Text.ElideMiddle
                            }
                        }

                        SettingsCard {
                            Text {
                                text: qsTr("Daemon status")
                                color: t.textPrimary
                                font.pixelSize: t.fontSizeBody
                                font.weight: Font.DemiBold
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: daemonStatusText.implicitHeight + 20
                                radius: t.radiusControl
                                color: t.wellBg
                                border.width: 1
                                border.color: t.hairline

                                Text {
                                    id: daemonStatusText
                                    x: 10
                                    y: 10
                                    width: parent.width - 20
                                    text: JSON.stringify(app.daemonInfo, null, 2)
                                    color: t.textPrimary
                                    font.family: "monospace"
                                    font.pixelSize: t.fontSizeCaption
                                    lineHeight: 1.25
                                    wrapMode: Text.WrapAnywhere
                                    textFormat: Text.PlainText
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
