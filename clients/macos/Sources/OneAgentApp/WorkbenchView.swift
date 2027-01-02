import AppKit
import OneAgentCore
import SwiftUI

enum WorktreeRemovePrompt: Identifiable {
    case confirm(WorktreeInfo)
    case force(WorktreeInfo)

    var id: String {
        switch self {
        case .confirm(let wt): return "confirm-\(wt.path)"
        case .force(let wt): return "force-\(wt.path)"
        }
    }

    var worktree: WorktreeInfo {
        switch self {
        case .confirm(let wt), .force(let wt): return wt
        }
    }

    var isForce: Bool {
        if case .force = self { return true }
        return false
    }
}

struct WorkbenchView: View {
    enum TopSection: String, CaseIterable, Identifiable {
        case workbench
        case approvals
        case worktrees

        var id: String { rawValue }
    }

    @Bindable var store: WorkbenchStore
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    @State var showSidebar = true
    @State var activeSection: TopSection = .workbench
    @State var collapsedToolMessageIDs: Set<String> = []
    @State var collapsedCompactionMessageIDs: Set<String> = []
    @State var expandedHandoffMessageIDs: Set<String> = []
    @State var hoveredMetricsMessageID: String?
    @State var slashSelectionIndex: Int = 0
    @State var copiedMessageID: String?
    @FocusState var isComposerFocused: Bool
    @FocusState var isCommentFocused: Bool
    @State var worktreeRemovePrompt: WorktreeRemovePrompt?

    var isDark: Bool {
        switch store.themeMode {
        case .dark: return true
        case .light: return false
        case .system: return colorScheme == .dark
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            unifiedTitleBar
            OneAgentHairline(orientation: .horizontal)

            HStack(spacing: 0) {
                if showSidebar && activeSection == .workbench {
                    sidebarPane
                        .frame(width: OneAgentMetrics.sidebarWidth)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    OneAgentHairline(orientation: .vertical)
                }

                switch activeSection {
                case .workbench:
                    centerConversationPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if store.showInspector || store.showTerminal {
                        OneAgentHairline(orientation: .vertical)
                        rightInspectorAndTerminalPane
                            .frame(width: OneAgentMetrics.inspectorWidth)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                case .approvals:
                    approvalsFullPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .worktrees:
                    worktreesSectionPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OneAgentColors.windowBg)
        }
        .background(OneAgentColors.windowBg)
        .ignoresSafeArea(.container, edges: .top)
        .animation(OneAgentMotion.spring(reduceMotion: reduceMotion), value: showSidebar)
        .animation(OneAgentMotion.spring(reduceMotion: reduceMotion), value: store.showInspector)
        .animation(OneAgentMotion.spring(reduceMotion: reduceMotion), value: store.showTerminal)
        .animation(OneAgentMotion.spring(reduceMotion: reduceMotion), value: store.pendingApprovals.map(\.id))
        .animation(OneAgentMotion.hover(reduceMotion: reduceMotion), value: store.themeMode)
        .animation(OneAgentMotion.hover(reduceMotion: reduceMotion), value: store.localeMode)
        .sheet(isPresented: $store.showNewThreadSheet) {
            NewThreadSheet(store: store)
        }
        .sheet(isPresented: $store.showSettingsSheet) {
            SettingsSheet(store: store)
        }
        .sheet(item: $store.checkpointDiffState) { state in
            CheckpointDiffSheet(store: store, state: state)
        }
        .alert(store.L("handoff.confirm_title"), isPresented: Binding(
            get: { store.pendingDriverSwitch != nil },
            set: { if !$0 { store.cancelDriverSwitch() } }
        )) {
            Button(store.L("common.cancel"), role: .cancel) { store.cancelDriverSwitch() }
            Button(store.L("handoff.confirm_action")) { store.confirmDriverSwitch() }
        } message: {
            if let target = store.pendingDriverSwitch {
                Text(store.Lf("handoff.confirm_message", store.L("driver.\(target.rawValue)")))
            }
        }
        .alert(store.L("checkpoint.restore_confirm_title"), isPresented: Binding(
            get: { store.pendingRestoreCheckpoint != nil },
            set: { if !$0 { store.cancelRestoreCheckpoint() } }
        )) {
            Button(store.L("common.cancel"), role: .cancel) { store.cancelRestoreCheckpoint() }
            Button(store.L("checkpoint.restore_action"), role: .destructive) { store.confirmRestoreCheckpoint() }
        } message: {
            if let cp = store.pendingRestoreCheckpoint {
                Text(store.Lf("checkpoint.restore_confirm_message", cp.label))
            }
        }
        .preferredColorScheme(store.themeMode.swiftUIColorScheme)
    }

    // MARK: - Unified Seamless macOS Titlebar (44pt)

    var unifiedTitleBar: some View {
        ZStack {
            // Subtle window-drag surface across empty areas of the title bar.
            WindowDragSurface()

            HStack(spacing: OneAgentMetrics.s12) {
                // Left: Traffic lights clearspace + Brand Anchor + Compact Daemon Dot
                HStack(spacing: OneAgentMetrics.s8) {
                    KeystoneMonogramView(size: 20)
                    Text("OneAgent")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(OneAgentColors.textPrimary)
                        .tracking(-0.2)
                    daemonStatusPill
                }
                .padding(.leading, OneAgentMetrics.trafficLightInset)

                Spacer(minLength: OneAgentMetrics.s16)

                // Center: Clean Top-Level View Tabs
                HStack(spacing: OneAgentMetrics.s20) {
                    topNavTab(.workbench, title: store.L("nav.workbench"))
                    topNavTab(
                        .approvals,
                        title: store.L("nav.approvals"),
                        badgeCount: store.pendingApprovals.count
                    )
                    topNavTab(.worktrees, title: store.L("nav.worktrees"))
                }

                Spacer(minLength: OneAgentMetrics.s16)

                // Right: Compact Icon Controls & Menus (replaces bulky segmented pickers)
                HStack(spacing: OneAgentMetrics.s4) {
                    Button {
                        withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                            showSidebar.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(active: showSidebar), cornerRadius: OneAgentMetrics.pillRadius))

                    Menu {
                        ForEach(AppLocaleMode.allCases) { mode in
                            Button {
                                store.setLocale(mode)
                            } label: {
                                HStack {
                                    Text(localeLabel(mode))
                                    if store.localeMode == mode {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                                .font(.system(size: 12, weight: .medium))
                            Text(store.localeMode.shortBadge)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .foregroundStyle(OneAgentColors.textSecondary)
                        .background(OneAgentColors.elevatedHoverBg.opacity(0.65), in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()

                    Menu {
                        ForEach(AppThemeMode.allCases) { mode in
                            Button {
                                store.setTheme(mode)
                            } label: {
                                HStack {
                                    Label(themeLabel(mode), systemImage: mode.sfSymbolName)
                                    if store.themeMode == mode {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: store.themeMode.sfSymbolName)
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 26, height: 24)
                            .foregroundStyle(OneAgentColors.textSecondary)
                            .background(OneAgentColors.elevatedHoverBg.opacity(0.65), in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()

                    OneAgentHairline(orientation: .vertical)
                        .frame(height: 14)
                        .padding(.horizontal, 4)

                    Button {
                        withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                            store.showInspector.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(active: store.showInspector), cornerRadius: OneAgentMetrics.pillRadius))
                    .help(store.L("toolbar.inspector"))

                    Button {
                        withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                            store.showTerminal.toggle()
                        }
                    } label: {
                        Image(systemName: "terminal")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(active: store.showTerminal), cornerRadius: OneAgentMetrics.pillRadius))
                    .help(store.L("toolbar.terminal"))

                    Button {
                        store.showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(active: store.showSettingsSheet), cornerRadius: OneAgentMetrics.pillRadius))
                    .help(store.L("sidebar.settings"))
                }
                .padding(.trailing, OneAgentMetrics.s12)
            }
        }
        .frame(height: OneAgentMetrics.topBarHeight)
        .background(OneAgentColors.chromeBg)
    }

    func topNavTab(_ section: TopSection, title: String, badgeCount: Int = 0) -> some View {
        let isActive = activeSection == section
        return TopNavTabButton(
            title: title,
            badgeCount: badgeCount,
            isActive: isActive,
            action: {
                withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                    activeSection = section
                    if section == .workbench {
                        store.inspectorTab = 0
                    }
                }
            }
        )
    }

    var daemonStatusPill: some View {
        let isConnected = store.connectionState == .connected
        let isConnecting = store.connectionState == .connecting
        let dotColor = isConnected ? OneAgentColors.success : OneAgentColors.warning
        let bgColor = isConnected ? OneAgentColors.successSoft : OneAgentColors.warningSoft
        return HStack(spacing: 5) {
            BreathingStatusDot(color: dotColor, isAnimating: isConnecting)
            Text(
                isConnected
                    ? store.L("conn.connected")
                    : (isConnecting ? store.L("conn.connecting") : store.L("conn.offline"))
            )
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(bgColor))
        .foregroundStyle(dotColor)
    }

    func localeLabel(_ mode: AppLocaleMode) -> String {
        switch mode {
        case .system: return store.L("locale.system")
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }

    func themeLabel(_ mode: AppThemeMode) -> String {
        switch mode {
        case .system: return store.L("theme.system")
        case .light: return store.L("theme.light")
        case .dark: return store.L("theme.dark")
        }
    }
}
