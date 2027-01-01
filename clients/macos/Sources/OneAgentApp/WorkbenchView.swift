import AppKit
import OneAgentCore
import SwiftUI

private enum WorktreeRemovePrompt: Identifiable {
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showSidebar = true
    @State private var activeSection: TopSection = .workbench
    @State private var collapsedToolMessageIDs: Set<String> = []
    @State private var collapsedCompactionMessageIDs: Set<String> = []
    @State private var expandedHandoffMessageIDs: Set<String> = []
    @State private var hoveredMetricsMessageID: String?
    @State private var slashSelectionIndex: Int = 0
    @State private var copiedMessageID: String?
    @FocusState private var isComposerFocused: Bool
    @FocusState private var isCommentFocused: Bool
    @State private var worktreeRemovePrompt: WorktreeRemovePrompt?

    private var isDark: Bool {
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

    private var unifiedTitleBar: some View {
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

    private func topNavTab(_ section: TopSection, title: String, badgeCount: Int = 0) -> some View {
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

    private var daemonStatusPill: some View {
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

    private func localeLabel(_ mode: AppLocaleMode) -> String {
        switch mode {
        case .system: return store.L("locale.system")
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }

    private func themeLabel(_ mode: AppThemeMode) -> String {
        switch mode {
        case .system: return store.L("theme.system")
        case .light: return store.L("theme.light")
        case .dark: return store.L("theme.dark")
        }
    }

    // MARK: - Left Vibrancy Sidebar (256pt)

    private var sidebarPane: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: OneAgentMetrics.s20) {
                    // Workspaces
                    VStack(alignment: .leading, spacing: OneAgentMetrics.s4) {
                        Text(store.L("sidebar.workspaces").uppercased())
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.5)
                            .foregroundStyle(OneAgentColors.textMuted)
                            .padding(.horizontal, OneAgentMetrics.s8)
                            .padding(.bottom, 2)

                        ForEach(store.projects) { project in
                            let count = store.threads.filter { $0.projectID == project.id }.count
                            SidebarWorkspaceRow(
                                name: project.name,
                                badgeText: count > 0 ? store.Lf("sidebar.thread_count", count) : store.L("sidebar.idle"),
                                isSelected: project.id == store.activeProjectID,
                                isDark: isDark
                            ) {
                                withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                                    store.selectProject(project.id)
                                }
                            }
                        }

                        if !store.isScreenshotMode {
                            Button {
                                store.chooseWorkspaceDirectory()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "folder.badge.plus")
                                        .font(.system(size: 11, weight: .medium))
                                    Text(store.L("sidebar.add_workspace"))
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                                .foregroundStyle(OneAgentColors.textSecondary)
                                .padding(.horizontal, OneAgentMetrics.s8)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                            .help(store.L("sidebar.add_workspace"))
                        }
                    }

                    // Parallel Threads
                    VStack(alignment: .leading, spacing: OneAgentMetrics.s8) {
                        HStack {
                            Text(store.L("sidebar.threads").uppercased())
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(OneAgentColors.textMuted)
                            Spacer()
                            Button {
                                store.showNewThreadSheet = true
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(), cornerRadius: OneAgentMetrics.pillRadius))
                            .help(store.L("sidebar.new_thread"))
                        }
                        .padding(.horizontal, OneAgentMetrics.s8)

                        ForEach(store.activeProjectThreads) { thread in
                            SidebarThreadCard(
                                thread: thread,
                                driverLabel: store.L("driver.\(thread.driver.rawValue)"),
                                statusLabel: store.L("status.\(thread.status.rawValue)"),
                                policyLabel: store.L(thread.enforcedByOneAgent ? "badge.enforced_short" : "badge.delegated_short"),
                                isSelected: thread.id == store.activeThreadID,
                                isDark: isDark
                            ) {
                                withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                                    store.selectThread(thread.id)
                                }
                            }
                            let children = store.subagentInfos(for: thread.id)
                            if !children.isEmpty {
                                subagentTreeSection(parent: thread, children: children)
                            }
                        }
                    }
                }
                .padding(.horizontal, OneAgentMetrics.s12)
                .padding(.vertical, OneAgentMetrics.s12)
            }

            OneAgentHairline(orientation: .horizontal)

            // Anchored Sidebar Footer (40pt)
            HStack(spacing: OneAgentMetrics.s8) {
                Button {
                    store.showSettingsSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 12, weight: .medium))
                        Text(store.L("sidebar.settings"))
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))

                Spacer()

                let pending = store.pendingApprovals.count
                HStack(spacing: 5) {
                    Circle()
                        .fill(pending > 0 ? OneAgentColors.warning : OneAgentColors.textMuted.opacity(0.45))
                        .frame(width: 6, height: 6)
                    Text(store.Lf("sidebar.approvals_footer", pending))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(pending > 0 ? OneAgentColors.warningSoft : OneAgentColors.elevatedHoverBg.opacity(0.6))
                )
                .foregroundStyle(pending > 0 ? OneAgentColors.warning : OneAgentColors.textMuted)
            }
            .padding(.horizontal, OneAgentMetrics.s12)
            .frame(height: OneAgentMetrics.paneHeaderHeight)
        }
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(OneAgentColors.sidebarTint)
            }
        }
    }

    // MARK: - Dedicated Approvals & Worktrees Sections

    private var approvalsFullPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: OneAgentMetrics.s8) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OneAgentColors.accent)
                Text(store.L("nav.approvals"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(OneAgentColors.textPrimary)
                Spacer()
                Button {
                    Task { await store.refreshApprovals(preserveDemoIfEmpty: false) }
                } label: {
                    Text(store.L("inspector.refresh"))
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .secondary, cornerRadius: OneAgentMetrics.innerRadius))
            }
            .padding(.horizontal, OneAgentMetrics.s20)
            .frame(height: OneAgentMetrics.paneHeaderHeight)
            .background(OneAgentColors.chromeBg)
            OneAgentHairline(orientation: .horizontal)

            if store.approvals.isEmpty {
                ContentUnavailableView(store.L("approvals.empty"), systemImage: "checkmark.shield")
            } else {
                ScrollView {
                    VStack(spacing: OneAgentMetrics.s12) {
                        ForEach(store.approvals) { apr in
                            approvalCard(apr, showActions: apr.decision == "pending")
                        }
                    }
                    .padding(OneAgentMetrics.s20)
                }
            }
        }
        .background(OneAgentColors.windowBg)
    }

    private var worktreesSectionPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: OneAgentMetrics.s8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OneAgentColors.accent)
                Text(store.L("nav.worktrees"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(OneAgentColors.textPrimary)
                if !store.worktreesCurrentBranch.isEmpty {
                    statusChip(
                        store.worktreesCurrentBranch,
                        fg: OneAgentColors.textSecondary,
                        bg: OneAgentColors.wellBg,
                        mono: true
                    )
                }
                Spacer(minLength: OneAgentMetrics.s8)
                if !store.worktreesRepoPath.isEmpty {
                    Text(store.worktreesRepoPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OneAgentColors.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 340, alignment: .trailing)
                }
                Button {
                    Task { await store.reloadWorktrees() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(), cornerRadius: OneAgentMetrics.pillRadius))
                .help(store.L("worktrees.refresh"))
            }
            .padding(.horizontal, OneAgentMetrics.s20)
            .frame(height: OneAgentMetrics.paneHeaderHeight)
            .background(OneAgentColors.chromeBg)
            OneAgentHairline(orientation: .horizontal)

            if let err = store.worktreeErrorBanner {
                HStack(spacing: OneAgentMetrics.s8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(OneAgentColors.danger)
                    Text(err)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(OneAgentColors.danger)
                    Spacer()
                    Button {
                        store.worktreeErrorBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(), cornerRadius: OneAgentMetrics.pillRadius))
                }
                .padding(.horizontal, OneAgentMetrics.s16)
                .padding(.vertical, OneAgentMetrics.s8)
                .background(OneAgentColors.dangerSoft)
                OneAgentHairline(orientation: .horizontal)
            }

            if let notice = store.worktreeNotice {
                HStack(spacing: OneAgentMetrics.s8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(OneAgentColors.success)
                    Text(notice)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(OneAgentColors.success)
                    Spacer()
                    Button {
                        store.worktreeNotice = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(), cornerRadius: OneAgentMetrics.pillRadius))
                }
                .padding(.horizontal, OneAgentMetrics.s16)
                .padding(.vertical, OneAgentMetrics.s8)
                .background(OneAgentColors.successSoft)
                OneAgentHairline(orientation: .horizontal)
            }

            if store.worktrees.isEmpty {
                if let unavailable = store.worktreesUnavailableMessage {
                    ContentUnavailableView(unavailable, systemImage: "folder.badge.questionmark")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(store.L("worktrees.empty"), systemImage: "arrow.triangle.branch")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: OneAgentMetrics.s12) {
                        ForEach(store.worktrees) { wt in
                            worktreeCard(wt)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(OneAgentMetrics.s20)
                }
            }
        }
        .background(OneAgentColors.windowBg)
        .task(id: store.activeProjectID) {
            await store.reloadWorktrees(resetMessages: true)
        }
        .alert(
            worktreeRemovePrompt?.isForce == true
                ? store.L("worktrees.force_remove_confirm_title")
                : store.L("worktrees.remove_confirm_title"),
            isPresented: Binding(
                get: { worktreeRemovePrompt != nil },
                set: { if !$0 { worktreeRemovePrompt = nil } }
            )
        ) {
            if let prompt = worktreeRemovePrompt {
                let wt = prompt.worktree
                if let tid = wt.threadID, !tid.isEmpty {
                    if prompt.isForce {
                        Button(store.L("worktrees.force_remove_confirm_action"), role: .destructive) {
                            worktreeRemovePrompt = nil
                            Task { _ = await store.removeWorktree(threadID: tid, force: true) }
                        }
                    } else {
                        Button(store.L("worktrees.remove_confirm_action"), role: .destructive) {
                            let force = wt.dirty
                            worktreeRemovePrompt = nil
                            Task {
                                let needsForce = await store.removeWorktree(threadID: tid, force: force)
                                if needsForce {
                                    worktreeRemovePrompt = .force(wt)
                                }
                            }
                        }
                    }
                }
                Button(store.L("new_thread.cancel"), role: .cancel) {
                    worktreeRemovePrompt = nil
                }
            }
        } message: {
            if let prompt = worktreeRemovePrompt {
                let wt = prompt.worktree
                Text(
                    (prompt.isForce || wt.dirty)
                        ? store.Lf("worktrees.remove_confirm_dirty_message", wt.branch)
                        : store.Lf("worktrees.remove_confirm_message", wt.branch)
                )
            }
        }
    }

    private func worktreeCard(_ wt: WorktreeInfo) -> some View {
        let threadID = wt.threadID ?? ""
        let isBusy = !threadID.isEmpty
            && (store.worktreeActionInFlight == "merge:\(threadID)" || store.worktreeActionInFlight == "remove:\(threadID)")
        return VStack(alignment: .leading, spacing: OneAgentMetrics.s12) {
            HStack(spacing: OneAgentMetrics.s8) {
                Image(systemName: wt.isMain ? "house" : "arrow.triangle.branch")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(wt.isMain ? OneAgentColors.textSecondary : OneAgentColors.accent)
                Text(wt.branch.isEmpty ? store.L("worktrees.detached") : wt.branch)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OneAgentColors.textPrimary)
                    .lineLimit(1)
                if wt.isMain {
                    statusChip(store.L("worktrees.badge.main"), fg: OneAgentColors.accent, bg: OneAgentColors.accentSoft)
                }
                if wt.dirty {
                    statusChip(store.L("worktrees.badge.dirty"), fg: OneAgentColors.warning, bg: OneAgentColors.warningSoft)
                }
                Spacer(minLength: OneAgentMetrics.s8)
                Text(String(wt.head.prefix(8)))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(OneAgentColors.textMuted)
            }

            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 10.5))
                    .foregroundStyle(OneAgentColors.textMuted)
                Text(wt.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(OneAgentColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if !threadID.isEmpty, let title = wt.threadTitle, !title.isEmpty {
                HStack(spacing: OneAgentMetrics.s8) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.system(size: 11))
                        .foregroundStyle(OneAgentColors.textMuted)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(OneAgentColors.textPrimary)
                        .lineLimit(1)
                    if let st = wt.threadStatus, !st.isEmpty {
                        statusChip(
                            store.L("worktrees.thread_status.\(st)"),
                            fg: st == "running" ? OneAgentColors.success : OneAgentColors.textMuted,
                            bg: st == "running" ? OneAgentColors.successSoft : OneAgentColors.elevatedHoverBg
                        )
                    }
                    Spacer(minLength: OneAgentMetrics.s8)
                    Button {
                        store.selectThread(threadID)
                        withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                            activeSection = .workbench
                            store.inspectorTab = 0
                        }
                    } label: {
                        Text(store.L("worktrees.open_thread"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                }
            }

            if !wt.isMain, !threadID.isEmpty {
                HStack(spacing: OneAgentMetrics.s8) {
                    Spacer()
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button {
                        Task { await store.mergeWorktree(threadID: threadID) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.merge")
                                .font(.system(size: 10.5))
                            Text(store.L("worktrees.merge"))
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .secondary, cornerRadius: OneAgentMetrics.pillRadius))
                    .disabled(store.worktreeActionInFlight != nil)

                    Button(role: .destructive) {
                        worktreeRemovePrompt = .confirm(wt)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "trash")
                                .font(.system(size: 10.5))
                            Text(store.L("worktrees.remove"))
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .dangerGhost, cornerRadius: OneAgentMetrics.pillRadius))
                    .disabled(store.worktreeActionInFlight != nil)
                }
            }
        }
        .padding(OneAgentMetrics.s16)
        .frame(maxWidth: 880, alignment: .leading)
        .oneAgentCard(
            cornerRadius: OneAgentMetrics.outerRadius,
            fill: OneAgentColors.cardBg,
            borderColor: OneAgentColors.hairline,
            isDark: isDark,
            elevated: !isDark
        )
    }

    // MARK: - Center Conversation, Approval & Floating Composer Pane

    private var centerConversationPane: some View {
        VStack(spacing: 0) {
            if let thread = store.activeThread {
                // Thread Header Bar (exact 40pt, flush with Right Inspector Header)
                HStack(spacing: OneAgentMetrics.s8) {
                    statusChip(
                        store.L("driver.\(thread.driver.rawValue)"),
                        fg: OneAgentColors.accent,
                        bg: OneAgentColors.accentSoft,
                        mono: true
                    )
                    Text(thread.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(OneAgentColors.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: OneAgentMetrics.s8)

                    if let branch = thread.worktreeBranch {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 10, weight: .medium))
                            Text(branch)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous)
                                .strokeBorder(OneAgentColors.hairline, lineWidth: 0.75)
                        )
                        .foregroundStyle(OneAgentColors.textSecondary)
                    }

                    statusChip(
                        store.L(thread.enforcedByOneAgent ? "badge.enforced" : "badge.delegated"),
                        fg: thread.enforcedByOneAgent ? OneAgentColors.success : OneAgentColors.textMuted,
                        bg: thread.enforcedByOneAgent ? OneAgentColors.successSoft : OneAgentColors.elevatedHoverBg
                    )
                }
                .padding(.horizontal, OneAgentMetrics.s16)
                .frame(height: OneAgentMetrics.paneHeaderHeight)
                .background(OneAgentColors.chromeBg)

                OneAgentHairline(orientation: .horizontal)

                if let err = store.errorBanner {
                    HStack(spacing: OneAgentMetrics.s8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(OneAgentColors.danger)
                        Text(err)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(OneAgentColors.danger)
                        Spacer()
                        Button {
                            withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                                store.errorBanner = nil
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(), cornerRadius: OneAgentMetrics.pillRadius))
                    }
                    .padding(.horizontal, OneAgentMetrics.s16)
                    .padding(.vertical, OneAgentMetrics.s8)
                    .background(OneAgentColors.dangerSoft)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    OneAgentHairline(orientation: .horizontal)
                }

                if let quota = store.quotaHandoff, quota.threadID == thread.id {
                    quotaRelayBanner(quota)
                }
                if let notice = store.handoffNotice {
                    noticeBanner(text: notice, icon: "arrow.left.arrow.right.circle.fill", tint: OneAgentColors.accent, bg: OneAgentColors.accentSoft) {
                        store.dismissHandoffNotice()
                    }
                }
                if let notice = store.checkpointNotice {
                    noticeBanner(text: notice, icon: "clock.arrow.circlepath", tint: OneAgentColors.success, bg: OneAgentColors.successSoft) {
                        store.dismissCheckpointNotice()
                    }
                }
                let parentSubagentID = thread.parentThreadID.isEmpty ? thread.id : thread.parentThreadID
                let subagents = store.subagentInfos(for: parentSubagentID)
                if !subagents.isEmpty {
                    parallelSubagentsCard(parentID: parentSubagentID, subagents: subagents)
                }

                // High-performance LazyVStack + AppKit NSTextView conversation stream (aligned 2-col grid)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: OneAgentMetrics.s16) {
                        ForEach(store.messagesByThread[thread.id] ?? []) { msg in
                            messageRow(msg)
                        }
                    }
                    .padding(.horizontal, OneAgentMetrics.s20)
                    .padding(.vertical, OneAgentMetrics.s16)
                }

                // Native Approval Confirmation Deck (spring transition)
                if !store.pendingApprovals.isEmpty {
                    approvalDeck
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                // Floating Elevated Prompt Composer Card
                composerCard(for: thread)
            } else {
                ContentUnavailableView(store.L("chat.empty"), systemImage: "bubble.left.and.bubble.right")
            }
        }
        .background(OneAgentColors.windowBg)
    }

    @ViewBuilder
    private func messageRow(_ msg: ConversationMessage) -> some View {
        if let info = msg.compaction {
            compactionCard(msg, info)
        } else if let handoff = msg.handoff {
            handoffCard(msg, handoff)
        } else {
        HStack(alignment: .top, spacing: OneAgentMetrics.s12) {
            // Fixed 28pt Avatar Column for clean vertical alignment across the entire stream
            avatarBadge(for: msg.role)

            VStack(alignment: .leading, spacing: OneAgentMetrics.s12) {
                if !msg.toolSteps.isEmpty {
                    ToolTimelineCard(
                        title: store.Lf("chat.tool_steps", msg.toolSteps.count),
                        steps: msg.toolSteps,
                        isCollapsed: collapsedToolMessageIDs.contains(msg.id),
                        isDark: isDark
                    ) {
                        withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                            if collapsedToolMessageIDs.contains(msg.id) {
                                collapsedToolMessageIDs.remove(msg.id)
                            } else {
                                collapsedToolMessageIDs.insert(msg.id)
                            }
                        }
                    }
                }

                if msg.role == .user {
                    VStack(alignment: .leading, spacing: OneAgentMetrics.s4) {
                        NativeSelectableTextView(text: msg.text, isCode: false, isDark: isDark)
                        HStack {
                            Spacer()
                            Text(msg.timestamp)
                                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(OneAgentColors.textMuted)
                        }
                    }
                    .padding(.horizontal, OneAgentMetrics.s16)
                    .padding(.vertical, OneAgentMetrics.s12)
                    .oneAgentCard(
                        cornerRadius: OneAgentMetrics.outerRadius,
                        fill: OneAgentColors.cardBg,
                        borderColor: OneAgentColors.hairline,
                        isDark: isDark,
                        elevated: !isDark
                    )
                } else {
                    VStack(alignment: .leading, spacing: OneAgentMetrics.s12) {
                        NativeSelectableTextView(text: msg.text, isCode: false, isDark: isDark)

                        if let code = msg.codeBody, let filename = msg.codeFilename {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: OneAgentMetrics.s8) {
                                    Image(systemName: "doc.text")
                                        .font(.system(size: 11))
                                        .foregroundStyle(OneAgentColors.textMuted)
                                    Text("\(filename) · \(msg.codeLanguage ?? "Code")")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundStyle(OneAgentColors.textSecondary)
                                    Spacer()
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(code, forType: .string)
                                        withAnimation(OneAgentMotion.hover(reduceMotion: reduceMotion)) {
                                            copiedMessageID = msg.id
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: copiedMessageID == msg.id ? "checkmark" : "doc.on.doc")
                                                .font(.system(size: 10.5))
                                            Text(copiedMessageID == msg.id ? store.L("chat.copied") : store.L("chat.copy"))
                                                .font(.system(size: 11, weight: .medium))
                                        }
                                    }
                                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                                }
                                .padding(.horizontal, OneAgentMetrics.s12)
                                .padding(.vertical, OneAgentMetrics.s8)
                                .background(OneAgentColors.cardBg)

                                OneAgentHairline(orientation: .horizontal)

                                NativeSelectableTextView(text: code, isCode: true, isDark: isDark)
                                    .padding(OneAgentMetrics.s12)
                                    .background(OneAgentColors.wellBg)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: OneAgentMetrics.outerRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: OneAgentMetrics.outerRadius, style: .continuous)
                                    .strokeBorder(OneAgentColors.hairline, lineWidth: 1)
                            )
                        }

                        if let metrics = msg.metrics {
                            assistantMetricsFooter(metrics, messageID: msg.id)
                        }
                        if let turnID = checkpointTurnID(from: msg.id), let threadID = store.activeThread?.id {
                            checkpointActions(threadID: threadID, turnID: turnID)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        }
    }

    @ViewBuilder
    private func avatarBadge(for role: ConversationMessage.Role) -> some View {
        switch role {
        case .user:
            Text("YO")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(OneAgentColors.textSecondary)
                .frame(width: 28, height: 28)
                .background(OneAgentColors.elevatedHoverBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                        .strokeBorder(OneAgentColors.hairline, lineWidth: 0.75)
                )
        case .assistant:
            Text("OA")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(OneAgentColors.accent)
                .frame(width: 28, height: 28)
                .background(OneAgentColors.accentSoft, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                        .strokeBorder(OneAgentColors.accentBorder, lineWidth: 0.75)
                )
        case .system:
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(OneAgentColors.textMuted)
                .frame(width: 28, height: 28)
        case .compaction:
            Image(systemName: "rectangle.compress.vertical")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(OneAgentColors.accent)
                .frame(width: 28, height: 28)
                .background(OneAgentColors.accentSoft, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
        case .handoff:
            Image(systemName: "arrow.left.arrow.right.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(OneAgentColors.accent)
                .frame(width: 28, height: 28)
                .background(OneAgentColors.accentSoft, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
        }
    }

    // MARK: - Wave 2: Assistant Metrics Footer, Compaction Card & Slash Popup

    @ViewBuilder
    private func assistantMetricsFooter(_ metrics: MessageMetrics, messageID: String) -> some View {
        let summary = String(
            format: "%.1f tok/s · %.1fs TTFT · %d out",
            metrics.genTPS,
            Double(metrics.ttftMs) / 1000.0,
            metrics.outputTokens
        )
        let detail = metricsDetailText(metrics)
        let hovering = hoveredMetricsMessageID == messageID
        VStack(alignment: .leading, spacing: OneAgentMetrics.s4) {
            HStack(spacing: 5) {
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .font(.system(size: 10))
                    .foregroundStyle(metrics.approx ? OneAgentColors.textMuted : OneAgentColors.accent)
                Text(summary)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(OneAgentColors.textSecondary)
                if metrics.approx {
                    Text("~")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(OneAgentColors.textMuted)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous)
                    .strokeBorder(OneAgentColors.hairline, lineWidth: 0.75)
            )

            if hovering {
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.Lf("chat.metrics_input", metrics.inputTokens))
                    Text(store.Lf(
                        "chat.metrics_cache",
                        metrics.cacheHitPercent,
                        metrics.cacheReadTokens,
                        metrics.cacheCreationTokens
                    ))
                    Text(store.Lf(
                        "chat.metrics_total",
                        Double(metrics.totalDurationMs) / 1000.0,
                        metrics.e2eTPS
                    ))
                }
                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(OneAgentColors.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(OneAgentColors.cardBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                        .strokeBorder(OneAgentColors.hairlineStrong, lineWidth: 0.75)
                )
                .transition(.opacity)
            }
        }
        .onHover { inside in
            withAnimation(OneAgentMotion.hover(reduceMotion: reduceMotion)) {
                if inside {
                    hoveredMetricsMessageID = messageID
                } else if hoveredMetricsMessageID == messageID {
                    hoveredMetricsMessageID = nil
                }
            }
        }
        .help(detail)
    }

    private func metricsDetailText(_ metrics: MessageMetrics) -> String {
        let input = store.Lf("chat.metrics_input", metrics.inputTokens)
        let cache = store.Lf(
            "chat.metrics_cache",
            metrics.cacheHitPercent,
            metrics.cacheReadTokens,
            metrics.cacheCreationTokens
        )
        let total = store.Lf("chat.metrics_total", Double(metrics.totalDurationMs) / 1000.0, metrics.e2eTPS)
        return "\(input) · \(cache) · \(total)"
    }

    private func compactionCard(_ msg: ConversationMessage, _ info: CompactionCardInfo) -> some View {
        let collapsed = collapsedCompactionMessageIDs.contains(msg.id)
        let methodKey = "chat.compacted_method.\(info.method)"
        let methodLabel = store.L(methodKey) == methodKey ? info.method : store.L(methodKey)
        return HStack(alignment: .top, spacing: OneAgentMetrics.s12) {
            avatarBadge(for: .compaction)
            VStack(alignment: .leading, spacing: OneAgentMetrics.s8) {
                HStack(spacing: OneAgentMetrics.s8) {
                    Image(systemName: "rectangle.compress.vertical")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(OneAgentColors.accent)
                    Text(store.L("chat.compacted_title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(OneAgentColors.textPrimary)
                    statusChip(methodLabel, fg: OneAgentColors.accent, bg: OneAgentColors.accentSoft, mono: true)
                    if info.automatic {
                        statusChip(store.L("chat.compacted_automatic"), fg: OneAgentColors.warning, bg: OneAgentColors.warningSoft, mono: true)
                    }
                    Spacer(minLength: OneAgentMetrics.s8)
                    Text(msg.timestamp)
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(OneAgentColors.textMuted)
                    Button {
                        withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                            if collapsed {
                                collapsedCompactionMessageIDs.remove(msg.id)
                            } else {
                                collapsedCompactionMessageIDs.insert(msg.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(store.L(collapsed ? "chat.compacted_expand" : "chat.compacted_collapse"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                }
                Text(store.Lf("chat.compacted_tokens", info.tokensBefore, info.tokensAfter, info.contextPercent))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(OneAgentColors.textSecondary)
                if !info.focusNote.isEmpty {
                    Text(store.Lf("chat.compacted_focus", info.focusNote))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OneAgentColors.textSecondary)
                }
                if !collapsed {
                    OneAgentHairline(orientation: .horizontal)
                    Text(info.summary)
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(OneAgentColors.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OneAgentMetrics.s12)
            .oneAgentCard(
                cornerRadius: OneAgentMetrics.outerRadius,
                fill: OneAgentColors.cardBg,
                borderColor: OneAgentColors.accentBorder,
                isDark: isDark,
                elevated: false
            )
        }
    }

    private func sourceBadgeLabel(_ source: String) -> String {
        let key = "slash.source.\(source)"
        let localized = store.L(key)
        return localized == key ? source.uppercased() : localized
    }

    private func slashSuggestionRow(_ cmd: SlashCommandCapability, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: OneAgentMetrics.s8) {
                Text(cmd.name)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OneAgentColors.textPrimary)
                if !cmd.argsHint.isEmpty {
                    Text(cmd.argsHint)
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(OneAgentColors.textMuted)
                        .lineLimit(1)
                }
                if !cmd.description.isEmpty {
                    Text(cmd.description)
                        .font(.system(size: 11))
                        .foregroundStyle(OneAgentColors.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: OneAgentMetrics.s8)
                badgeView(sourceBadgeLabel(cmd.source))
            }
            .padding(.horizontal, OneAgentMetrics.s12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? OneAgentColors.accentSoft.opacity(0.65) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func badgeView(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(OneAgentColors.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(OneAgentColors.accentSoft, in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous))
    }

    @ViewBuilder
    private func slashCompletionPopup(for thread: AgentThread) -> some View {
        let suggestions = store.slashSuggestions(for: thread)
        let selected = min(max(slashSelectionIndex, 0), max(suggestions.count - 1, 0))
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { offset, cmd in
                        slashSuggestionRow(cmd, isSelected: offset == selected) {
                            store.applySlashCommand(cmd)
                            slashSelectionIndex = 0
                        }
                    }
                }
            }
            .frame(maxHeight: 190)
        }
        .background(OneAgentColors.cardBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                .strokeBorder(OneAgentColors.hairlineStrong, lineWidth: 0.75)
        )
    }

    // MARK: - Native Approval Confirmation Deck

    private var approvalDeck: some View {
        VStack(spacing: OneAgentMetrics.s8) {
            ForEach(store.pendingApprovals) { apr in
                approvalCard(apr, showActions: true)
            }
        }
        .padding(.horizontal, OneAgentMetrics.s20)
        .padding(.top, OneAgentMetrics.s8)
        .padding(.bottom, OneAgentMetrics.s4)
    }

    private func approvalCard(_ apr: ApprovalRecord, showActions: Bool) -> some View {
        let remaining = store.remainingTTLSeconds(for: apr)
        let pending = apr.decision == "pending"
        let expired = pending && remaining <= 0
        return VStack(alignment: .leading, spacing: OneAgentMetrics.s12) {
            // Header: clear title + policy badge + decision/TTL pill
            HStack(spacing: OneAgentMetrics.s8) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(expired ? OneAgentColors.danger : OneAgentColors.accent)
                Text(store.L("approval.title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OneAgentColors.textPrimary)
                statusChip(
                    store.L("badge.enforced"),
                    fg: OneAgentColors.success,
                    bg: OneAgentColors.successSoft
                )
                if !pending {
                    statusChip(
                        store.L("approval.decision.\(apr.decision)"),
                        fg: apr.decision == "approved" ? OneAgentColors.success : OneAgentColors.danger,
                        bg: apr.decision == "approved" ? OneAgentColors.successSoft : OneAgentColors.dangerSoft
                    )
                }
                Spacer()
                HStack(spacing: 5) {
                    BreathingStatusDot(
                        color: expired ? OneAgentColors.danger : (pending ? OneAgentColors.warning : OneAgentColors.success),
                        isAnimating: pending && !expired
                    )
                    if pending {
                        Text(expired ? store.L("approval.expired") : store.Lf("approval.ttl", remaining))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                    } else {
                        Text(apr.actor ?? "—")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(expired ? OneAgentColors.dangerSoft : (pending ? OneAgentColors.warningSoft : OneAgentColors.successSoft))
                )
                .foregroundStyle(expired ? OneAgentColors.danger : (pending ? OneAgentColors.warning : OneAgentColors.success))
            }

            // Recessed concentric 8pt command well
            HStack(spacing: OneAgentMetrics.s8) {
                Text(apr.toolName)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OneAgentColors.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(OneAgentColors.accentSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                Text(apr.command ?? apr.targetPath ?? apr.id)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(OneAgentColors.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, OneAgentMetrics.s12)
            .padding(.vertical, OneAgentMetrics.s8)
            .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                    .strokeBorder(OneAgentColors.hairline, lineWidth: 0.75)
            )

            if showActions {
                // Action row: Touch ID guard + clear secondary Deny / primary Approve hierarchy
                HStack(spacing: OneAgentMetrics.s8) {
                    Toggle(isOn: $store.touchIDForHighRisk) {
                        HStack(spacing: 5) {
                            Image(systemName: "touchid")
                                .font(.system(size: 12))
                                .foregroundStyle(OneAgentColors.accent)
                            Text(store.L("approval.touchid_guard"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(OneAgentColors.textMuted)
                        }
                    }
                    .toggleStyle(.checkbox)

                    Spacer()

                    Button {
                        store.resolveApproval(apr, allow: false)
                    } label: {
                        Text(store.L("approval.deny"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .dangerGhost, cornerRadius: OneAgentMetrics.innerRadius))
                    .disabled(expired)

                    Button {
                        store.resolveApproval(apr, allow: true)
                    } label: {
                        HStack(spacing: 5) {
                            Text(store.L("approval.approve"))
                                .font(.system(size: 12, weight: .semibold))
                            Text("⌘↵")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .opacity(0.75)
                        }
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .primary, cornerRadius: OneAgentMetrics.innerRadius))
                    .disabled(expired)
                }
            }
        }
        .padding(OneAgentMetrics.s16)
        .oneAgentCard(
            cornerRadius: OneAgentMetrics.outerRadius,
            fill: OneAgentColors.cardBg,
            borderColor: expired ? OneAgentColors.dangerBorder : OneAgentColors.accentBorder,
            borderWidth: 1,
            isDark: isDark,
            elevated: true
        )
    }

    // MARK: - Floating Elevated Bottom Composer Card

    private func composerCard(for thread: AgentThread) -> some View {
        VStack(spacing: OneAgentMetrics.s8) {
            if !store.slashSuggestions(for: thread).isEmpty {
                slashCompletionPopup(for: thread)
            }

            TextField(store.L("chat.composer_placeholder"), text: $store.draftPrompt)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundStyle(OneAgentColors.textPrimary)
                .focused($isComposerFocused)
                .focusEffectDisabled()
                .onSubmit { store.sendPrompt() }
                .onKeyPress(.downArrow) {
                    let suggestions = store.slashSuggestions(for: thread)
                    guard !suggestions.isEmpty else { return .ignored }
                    slashSelectionIndex = min(slashSelectionIndex + 1, suggestions.count - 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    let suggestions = store.slashSuggestions(for: thread)
                    guard !suggestions.isEmpty else { return .ignored }
                    slashSelectionIndex = max(slashSelectionIndex - 1, 0)
                    return .handled
                }
                .onKeyPress(.tab) {
                    let suggestions = store.slashSuggestions(for: thread)
                    guard !suggestions.isEmpty else { return .ignored }
                    let idx = min(max(slashSelectionIndex, 0), suggestions.count - 1)
                    store.applySlashCommand(suggestions[idx])
                    slashSelectionIndex = 0
                    return .handled
                }
                .onKeyPress(.return) {
                    let suggestions = store.slashSuggestions(for: thread)
                    guard !suggestions.isEmpty else { return .ignored }
                    let idx = min(max(slashSelectionIndex, 0), suggestions.count - 1)
                    store.applySlashCommand(suggestions[idx])
                    slashSelectionIndex = 0
                    return .handled
                }
                .onChange(of: store.draftPrompt) { _, _ in
                    slashSelectionIndex = 0
                }
                .padding(.horizontal, 4)
                .padding(.top, 2)

            // Wave 2 dynamic config bar: driver / model / effort / permission mode + context ring.
            HStack(alignment: .center, spacing: OneAgentMetrics.s8) {
                driverSelector(for: thread)
                modelSelector(for: thread)
                effortSelector(for: thread)
                permissionSelector(for: thread)
                Spacer(minLength: OneAgentMetrics.s4)
                contextPill(for: thread)
            }

            // Baseline-aligned Composer toolbar: Worktree pill + New Thread + Stop + Send ↑
            HStack(alignment: .center, spacing: OneAgentMetrics.s8) {
                if let branch = thread.worktreeBranch {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10))
                        Text(branch)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
                    .foregroundStyle(OneAgentColors.textMuted)
                }

                Button {
                    store.showNewThreadSheet = true
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(), cornerRadius: OneAgentMetrics.innerRadius))
                .help(store.L("sidebar.new_thread"))

                Spacer()

                if store.isTurnRunning(threadID: thread.id) || thread.status == .running {
                    Button {
                        store.cancelActiveTurn()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 10))
                            Text(store.L("chat.cancel"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .dangerGhost, cornerRadius: OneAgentMetrics.innerRadius))
                }

                Button {
                    store.sendPrompt()
                } label: {
                    HStack(spacing: 5) {
                        Text(store.L("chat.send"))
                            .font(.system(size: 12, weight: .semibold))
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .bold))
                    }
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .primary, cornerRadius: OneAgentMetrics.innerRadius))
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, OneAgentMetrics.s12)
        .padding(.vertical, OneAgentMetrics.s12)
        .oneAgentCard(
            cornerRadius: OneAgentMetrics.outerRadius,
            fill: OneAgentColors.cardBg,
            borderColor: isComposerFocused ? OneAgentColors.accent : OneAgentColors.hairlineStrong,
            borderWidth: isComposerFocused ? 1.25 : 1,
            isDark: isDark,
            elevated: true
        )
        .shadow(
            color: isComposerFocused ? OneAgentColors.focusGlow : .clear,
            radius: isComposerFocused ? 8 : 0,
            x: 0,
            y: 0
        )
        .animation(OneAgentMotion.hover(reduceMotion: reduceMotion), value: isComposerFocused)
        .padding(.horizontal, OneAgentMetrics.s20)
        .padding(.top, OneAgentMetrics.s8)
        .padding(.bottom, OneAgentMetrics.s16)
    }

    private func selectorLabel(icon: String, text: String, warning: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(warning ? OneAgentColors.warning : OneAgentColors.accent)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(OneAgentColors.textMuted)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                .strokeBorder(warning ? OneAgentColors.warningBorder : OneAgentColors.hairline, lineWidth: 0.75)
        )
        .foregroundStyle(warning ? OneAgentColors.warning : OneAgentColors.textPrimary)
    }

    @ViewBuilder
    private func driverSelector(for thread: AgentThread) -> some View {
        Menu {
            ForEach(CLIDriver.allCases) { drv in
                Button {
                    store.requestDriverSwitch(drv)
                } label: {
                    HStack {
                        Text(store.L("driver.\(drv.rawValue)"))
                        if thread.driver == drv {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            selectorLabel(icon: "terminal", text: store.L("driver.\(thread.driver.rawValue)"))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    @ViewBuilder
    private func modelSelector(for thread: AgentThread) -> some View {
        if let caps = store.capabilities(for: thread.driver), !caps.models.isEmpty {
            let current = store.effectiveModel(for: thread)
            let currentLabel = caps.models.first(where: { $0.id == current })?.label ?? (current.isEmpty ? store.L("composer.model_default") : current)
            Menu {
                ForEach(caps.models) { model in
                    Button {
                        store.setActiveThreadModel(model.id)
                    } label: {
                        HStack {
                            Text("\(model.label) · \(model.contextWindow / 1000)k")
                            if current == model.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                selectorLabel(icon: "cpu", text: currentLabel)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(store.L("composer.model_tooltip"))
        }
    }

    @ViewBuilder
    private func effortSelector(for thread: AgentThread) -> some View {
        if let caps = store.capabilities(for: thread.driver), store.supportsEffort(for: thread), !caps.effortLevels.isEmpty {
            let current = store.effectiveEffort(for: thread)
            Menu {
                Button {
                    store.setActiveThreadEffort("")
                } label: {
                    HStack {
                        Text(store.L("composer.effort_default"))
                        if thread.reasoningEffort.isEmpty {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                ForEach(caps.effortLevels, id: \.self) { level in
                    Button {
                        store.setActiveThreadEffort(level)
                    } label: {
                        HStack {
                            Text(level.capitalized)
                            if thread.reasoningEffort == level {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                selectorLabel(icon: "dial.medium", text: current.isEmpty ? store.L("composer.effort_default") : current.capitalized)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(store.L("composer.effort_tooltip"))
        }
    }

    @ViewBuilder
    private func permissionSelector(for thread: AgentThread) -> some View {
        if let caps = store.capabilities(for: thread.driver), !caps.permissionModes.isEmpty {
            let current = store.effectivePermissionMode(for: thread)
            let currentLabel: String = {
                if let mode = caps.permissionModes.first(where: { $0.id == current }) {
                    return store.permissionModeLabel(mode, locale: store.effectiveLocale)
                }
                return current.isEmpty ? store.L("composer.permission_default") : current
            }()
            Menu {
                ForEach(caps.permissionModes) { mode in
                    Button {
                        store.setActiveThreadPermissionMode(mode.id)
                    } label: {
                        HStack {
                            Text(store.permissionModeLabel(mode, locale: store.effectiveLocale))
                            if current == mode.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                selectorLabel(icon: "lock.shield", text: currentLabel)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(store.L("composer.permission_tooltip"))
        }
    }

    @ViewBuilder
    private func contextPill(for thread: AgentThread) -> some View {
        let ctx = store.contextState(for: thread.id)
        let caps = store.capabilities(for: thread.driver)
        let percent = ctx?.percent ?? 0
        let window = ctx?.window ?? store.selectedModelCapability(for: thread)?.contextWindow ?? caps?.contextWindow ?? 200000
        let used = ctx?.usedTokens ?? 0
        let warning = percent >= 80.0
        let compacting = store.isCompacting(threadID: thread.id)
        let color = warning ? OneAgentColors.warning : OneAgentColors.accent
        Button {
            store.compactActiveThread()
        } label: {
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .stroke(OneAgentColors.hairline, lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: min(max(percent / 100.0, 0), 1))
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 14, height: 14)
                Text(compacting ? store.L("composer.context_compacting") : String(format: "%.0f%%", percent))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(warning ? OneAgentColors.warning : OneAgentColors.textPrimary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(warning ? OneAgentColors.warningSoft : OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous)
                    .strokeBorder(warning ? OneAgentColors.warningBorder : OneAgentColors.hairline, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .disabled(compacting)
        .help(warning
            ? store.Lf("composer.context_tooltip_warning", percent, used, window)
            : store.Lf("composer.context_tooltip", percent, used, window))
    }

    // MARK: - Right Inspector + SwiftTerm Drawer (392pt)

    private var rightInspectorAndTerminalPane: some View {
        VStack(spacing: 0) {
            if store.showInspector {
                VStack(spacing: 0) {
                    // Single 40pt unified header aligned to exact pixel height of center Thread Header
                    HStack(spacing: OneAgentMetrics.s8) {
                        HStack(spacing: 2) {
                            inspectorTabButton(title: store.L("inspector.tab.diff"), index: 0)
                            inspectorTabButton(title: store.L("inspector.tab.runtime"), index: 1)
                        }
                        .padding(2)
                        .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                                .strokeBorder(OneAgentColors.hairline, lineWidth: 0.75)
                        )

                        Spacer()

                        if store.inspectorTab == 0,
                           let tid = store.activeThread?.id,
                           let diff = store.diffsByThread[tid]
                        {
                            HStack(spacing: 4) {
                                Text("+\(diff.added)")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(OneAgentColors.success)
                                Text("-\(diff.removed)")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(OneAgentColors.danger)
                            }
                            Button {
                                store.revealPath(diff.filePath)
                            } label: {
                                Text(store.L("inspector.reveal"))
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                        }
                    }
                    .padding(.horizontal, OneAgentMetrics.s12)
                    .frame(height: OneAgentMetrics.paneHeaderHeight)
                    .background(OneAgentColors.chromeBg)

                    OneAgentHairline(orientation: .horizontal)

                    if store.inspectorTab == 0 {
                        diffInspectorView
                    } else {
                        runtimeInspectorView
                    }
                }
                .frame(maxHeight: .infinity)
            }

            if store.showTerminal {
                OneAgentHairline(orientation: .horizontal)
                VStack(spacing: 0) {
                    // Low-chrome 34pt Terminal Header
                    HStack(spacing: OneAgentMetrics.s8) {
                        Image(systemName: "terminal")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(OneAgentColors.accent)
                        Text(store.L("terminal.header"))
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OneAgentColors.textPrimary)
                        Circle()
                            .fill(OneAgentColors.success)
                            .frame(width: 6, height: 6)
                        Spacer()
                        Text(store.L("terminal.scrollback_hint"))
                            .font(.system(size: 10.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(OneAgentColors.textMuted)
                    }
                    .padding(.horizontal, OneAgentMetrics.s12)
                    .frame(height: 34)
                    .background(OneAgentColors.chromeBg)

                    OneAgentHairline(orientation: .horizontal)

                    let cwd = store.activeTerminalDirectory
                    NativeTerminalDrawerView(
                        workingDirectory: cwd,
                        isDark: isDark,
                        isScreenshotMode: store.isScreenshotMode
                    )
                    .id(cwd)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(OneAgentColors.wellBg)
                }
                .frame(height: OneAgentMetrics.terminalHeight)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(OneAgentColors.windowBg)
    }

    private func inspectorTabButton(title: String, index: Int) -> some View {
        let selected = store.inspectorTab == index
        return Button {
            withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                store.inspectorTab = index
            }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? OneAgentColors.textPrimary : OneAgentColors.textMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    selected ? OneAgentColors.cardBg : Color.clear,
                    in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }

    private var diffInspectorView: some View {
        ScrollView {
            if let tid = store.activeThread?.id, let diff = store.diffsByThread[tid] {
                let otherComments = store.otherFileComments(for: tid, excluding: diff.filePath)
                VStack(alignment: .leading, spacing: 0) {
                    // Compact File & Hunk bar
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(OneAgentColors.accent)
                        Text(diff.filePath)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(OneAgentColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(diff.hunkHeader.isEmpty ? "@@" : diff.hunkHeader)
                            .font(.system(size: 10.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(OneAgentColors.textMuted)
                    }
                    .padding(.horizontal, OneAgentMetrics.s12)
                    .padding(.vertical, OneAgentMetrics.s8)
                    .background(OneAgentColors.cardBg)

                    OneAgentHairline(orientation: .horizontal)

                    // Non-wrapping aligned diff lines (prevents broken line-number gutter alignment)
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(diff.lines) { line in
                                HStack(alignment: .center, spacing: OneAgentMetrics.s8) {
                                    Text("\(line.lineNumber)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .monospacedDigit()
                                        .frame(width: 28, alignment: .trailing)
                                        .foregroundStyle(OneAgentColors.textMuted.opacity(0.8))
                                    Text(line.kind == .addition ? "+" : (line.kind == .deletion ? "-" : " "))
                                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        .frame(width: 10)
                                    Text(line.content)
                                        .font(.system(size: 11, design: .monospaced))
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, OneAgentMetrics.s12)
                                .padding(.vertical, 3.5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    line.kind == .addition
                                        ? OneAgentColors.diffAddBg
                                        : (line.kind == .deletion ? OneAgentColors.diffDelBg : Color.clear)
                                )
                                .foregroundStyle(
                                    line.kind == .addition
                                        ? OneAgentColors.diffAddFg
                                        : (line.kind == .deletion ? OneAgentColors.diffDelFg : OneAgentColors.textSecondary)
                                )
                            }
                        }
                        .frame(minWidth: OneAgentMetrics.inspectorWidth - 2, alignment: .leading)
                    }
                    .padding(.vertical, OneAgentMetrics.s4)

                    // Inline Review Comments
                    VStack(alignment: .leading, spacing: OneAgentMetrics.s8) {
                        ForEach(diff.comments) { comment in
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(OneAgentColors.accent)
                                    .frame(width: 2.5)
                                VStack(alignment: .leading, spacing: OneAgentMetrics.s4) {
                                    HStack {
                                        Text(comment.author)
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(OneAgentColors.accent)
                                        Spacer()
                                        Text("L\(comment.lineNumber)")
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(OneAgentColors.textMuted)
                                        Button {
                                            store.deleteInlineComment(commentID: comment.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 10))
                                        }
                                        .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                                        .help(store.L("inspector.comment_delete"))
                                    }
                                    Text(comment.body)
                                        .font(.system(size: 12))
                                        .lineSpacing(3)
                                        .foregroundStyle(OneAgentColors.textPrimary)
                                }
                                .padding(.horizontal, OneAgentMetrics.s12)
                                .padding(.vertical, OneAgentMetrics.s8)
                            }
                            .background(OneAgentColors.accentSoft.opacity(0.65))
                            .clipShape(RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                                    .strokeBorder(OneAgentColors.accentBorder.opacity(0.45), lineWidth: 0.75)
                            )
                        }

                        if !otherComments.isEmpty {
                            VStack(alignment: .leading, spacing: OneAgentMetrics.s8) {
                                Text(store.L("inspector.other_comments_header"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(OneAgentColors.textMuted)
                                ForEach(otherComments) { comment in
                                    HStack(alignment: .top, spacing: OneAgentMetrics.s8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("\(comment.filePath):\(comment.lineNumber)")
                                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(OneAgentColors.accent)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Text(comment.body)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(OneAgentColors.textSecondary)
                                        }
                                        Spacer(minLength: OneAgentMetrics.s4)
                                        Button {
                                            store.deleteInlineComment(commentID: comment.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 10))
                                        }
                                        .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                                        .help(store.L("inspector.comment_delete"))
                                    }
                                    .padding(.horizontal, OneAgentMetrics.s8)
                                    .padding(.vertical, 6)
                                    .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
                                }
                            }
                        }

                        // Unified Inset Comment Composer (replaces detached roundedBorder + gray button)
                        HStack(spacing: OneAgentMetrics.s8) {
                            TextField(store.L("inspector.comment_placeholder"), text: $store.draftComment)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .focused($isCommentFocused)
                                .focusEffectDisabled()
                                .onSubmit { store.addInlineComment() }

                            Button {
                                store.addInlineComment()
                            } label: {
                                Text(store.L("inspector.comment_submit"))
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .buttonStyle(OneAgentInteractiveButtonStyle(variant: .secondary, cornerRadius: OneAgentMetrics.pillRadius))
                        }
                        .padding(.leading, OneAgentMetrics.s12)
                        .padding(.trailing, OneAgentMetrics.s4)
                        .padding(.vertical, OneAgentMetrics.s4)
                        .background(OneAgentColors.cardBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                                .strokeBorder(isCommentFocused ? OneAgentColors.accent : OneAgentColors.hairline, lineWidth: isCommentFocused ? 1.25 : 1)
                        )
                        .shadow(
                            color: isCommentFocused ? OneAgentColors.focusGlow : .clear,
                            radius: isCommentFocused ? 6 : 0
                        )

                        HStack(spacing: OneAgentMetrics.s8) {
                            Spacer()
                            Button {
                                store.assembleFixPrompt()
                            } label: {
                                HStack(spacing: 4) {
                                    if store.isAssemblingFixPrompt {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "wand.and.stars")
                                            .font(.system(size: 10.5))
                                    }
                                    Text(store.L("inspector.assemble_fix_prompt"))
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                            }
                            .buttonStyle(OneAgentInteractiveButtonStyle(variant: .primary, cornerRadius: OneAgentMetrics.pillRadius))
                            .disabled(!store.hasCommentsForActiveThread(fallback: !diff.comments.isEmpty) || store.isAssemblingFixPrompt)
                            .help(store.L("inspector.assemble_fix_prompt_help"))
                        }
                    }
                    .padding(OneAgentMetrics.s12)
                }
            } else {
                Text(store.L("inspector.diff_empty"))
                    .font(.system(size: 12))
                    .foregroundStyle(OneAgentColors.textMuted)
                    .padding(OneAgentMetrics.s16)
            }
        }
        .background(OneAgentColors.wellBg)
    }

    private var runtimeInspectorView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OneAgentMetrics.s12) {
                Text(store.L("inspector.runtime_title").uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(OneAgentColors.textMuted)

                VStack(spacing: OneAgentMetrics.s8) {
                    kvRow(store.L("inspector.connection"), store.connectionState.rawValue)
                    OneAgentHairline(orientation: .horizontal)
                    kvRow(store.L("inspector.version"), store.daemonStatus?.version ?? "0.1.0-dev")
                    OneAgentHairline(orientation: .horizontal)
                    kvRow(store.L("inspector.socket"), store.daemonStatus?.socketPath ?? "UDS")
                    OneAgentHairline(orientation: .horizontal)
                    kvRow(store.L("inspector.pending"), "\(store.pendingApprovals.count)")
                    OneAgentHairline(orientation: .horizontal)
                    kvRow(store.L("inspector.driver"), store.activeThread.map { store.L("driver.\($0.driver.rawValue)") } ?? "—")
                    OneAgentHairline(orientation: .horizontal)
                    kvRow(store.L("inspector.worktree"), store.activeThread?.worktreeBranch ?? store.L("inspector.worktree_off"))
                }
                .padding(OneAgentMetrics.s12)
                .oneAgentCard(
                    cornerRadius: OneAgentMetrics.outerRadius,
                    fill: OneAgentColors.cardBg,
                    borderColor: OneAgentColors.hairline,
                    isDark: isDark,
                    elevated: false
                )

                HStack(spacing: OneAgentMetrics.s8) {
                    Button {
                        Task { await store.refreshApprovals(preserveDemoIfEmpty: false) }
                    } label: {
                        Text(store.L("inspector.refresh"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .secondary, cornerRadius: OneAgentMetrics.innerRadius))

                    Button {
                        store.simulateApproval()
                    } label: {
                        Text(store.L("inspector.simulate"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .primary, cornerRadius: OneAgentMetrics.innerRadius))
                }
            }
            .padding(OneAgentMetrics.s16)
        }
        .background(OneAgentColors.wellBg)
    }

    private func kvRow(_ key: String, _ val: String) -> some View {
        HStack {
            Text(key)
                .font(.system(size: 12))
                .foregroundStyle(OneAgentColors.textMuted)
            Spacer()
            Text(val)
                .font(.system(size: 11.5, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(OneAgentColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func statusChip(_ text: String, fg: Color, bg: Color, mono: Bool = false) -> some View {
        Text(text)
            .font(mono ? .system(size: 11, weight: .medium, design: .monospaced) : .system(size: 11, weight: .medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(bg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous))
            .foregroundStyle(fg)
    }

    // MARK: - Wave 3: Handoff, Subagents, and Turn Checkpoint UI

    private func checkpointTurnID(from messageID: String) -> String? {
        guard messageID.hasPrefix("stream_") else { return nil }
        let turn = String(messageID.dropFirst("stream_".count))
        return turn.isEmpty ? nil : turn
    }

    private func subagentStatusColor(_ status: String) -> Color {
        switch status {
        case "approval_pending": return OneAgentColors.warning
        case "running": return OneAgentColors.success
        case "completed": return OneAgentColors.accent
        case "failed": return OneAgentColors.danger
        default: return OneAgentColors.textMuted
        }
    }

    private func subagentStatusLabel(_ status: String) -> String {
        switch status {
        case "approval_pending": return store.L("subagent.status.approval_pending")
        case "running": return store.L("subagent.status.running")
        case "completed": return store.L("subagent.status.completed")
        case "failed": return store.L("subagent.status.failed")
        case "interrupted": return store.L("subagent.status.interrupted")
        default: return store.L("subagent.status.idle")
        }
    }

    private func subagentIsolationLabel(_ mode: String) -> String {
        switch mode {
        case "worktree": return store.L("subagent.isolation.worktree")
        case "readonly": return store.L("subagent.isolation.readonly")
        default: return mode.isEmpty ? store.L("subagent.isolation.readonly") : mode
        }
    }

    @ViewBuilder
    private func subagentTreeSection(parent: AgentThread, children: [SubagentInfo]) -> some View {
        let collapsed = store.collapsedSubagentParents.contains(parent.id)
        let runningCount = children.filter { $0.status == "running" || $0.status == "approval_pending" }.count
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(OneAgentMotion.hover(reduceMotion: reduceMotion)) {
                    store.toggleSubagentExpansion(parent.id)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(OneAgentColors.textMuted)
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 10))
                        .foregroundStyle(OneAgentColors.accent)
                    Text(store.Lf("subagent.tree_count", children.count))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(OneAgentColors.textSecondary)
                    Spacer()
                    if runningCount > 0 {
                        Text(store.Lf("subagent.tree_active", runningCount))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(OneAgentColors.success)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)

            if !collapsed {
                ForEach(children) { child in
                    let selected = child.threadID == store.activeThreadID
                    Button {
                        withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                            store.selectThread(child.threadID)
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 7) {
                            Rectangle()
                                .fill(OneAgentColors.hairlineStrong)
                                .frame(width: 1.5)
                                .padding(.leading, 4)
                            Circle()
                                .fill(subagentStatusColor(child.status))
                                .frame(width: 6, height: 6)
                                .padding(.top, 4)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Text(store.L("driver.\(child.driverID)"))
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(selected ? OneAgentColors.accent : OneAgentColors.textSecondary)
                                    Text(subagentIsolationLabel(child.isolationMode))
                                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(OneAgentColors.textMuted)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    Spacer(minLength: 2)
                                    Text(subagentStatusLabel(child.status))
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(subagentStatusColor(child.status))
                                }
                                Text(child.title)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? OneAgentColors.textPrimary : OneAgentColors.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 5)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                                .fill(selected ? OneAgentColors.selectedBg : OneAgentColors.cardBg.opacity(isDark ? 0.35 : 0.5))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                                .strokeBorder(selected ? OneAgentColors.accentBorder : OneAgentColors.hairline, lineWidth: 0.75)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 12)
                }
            }
        }
    }

    @ViewBuilder
    private func parallelSubagentsCard(parentID: String, subagents: [SubagentInfo]) -> some View {
        let running = subagents.filter { $0.status == "running" || $0.status == "approval_pending" }.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(OneAgentColors.accent)
                Text(store.Lf("subagent.parallel_title", subagents.count, running))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(OneAgentColors.textPrimary)
                Spacer()
            }
            ForEach(subagents) { sub in
                HStack(alignment: .center, spacing: 8) {
                    BreathingStatusDot(color: subagentStatusColor(sub.status), isAnimating: sub.status == "running")
                    Text(store.L("driver.\(sub.driverID)"))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(OneAgentColors.textSecondary)
                    Text(sub.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OneAgentColors.textPrimary)
                        .lineLimit(1)
                    Text(subagentIsolationLabel(sub.isolationMode))
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(OneAgentColors.textMuted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Spacer(minLength: 4)
                    Text(subagentStatusLabel(sub.status))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(subagentStatusColor(sub.status))
                    if sub.status == "running" || sub.status == "approval_pending" {
                        Button(store.L("subagent.cancel")) {
                            store.cancelSubagent(parentThreadID: parentID, subagentThreadID: sub.threadID)
                        }
                        .buttonStyle(OneAgentInteractiveButtonStyle(variant: .dangerGhost, cornerRadius: OneAgentMetrics.pillRadius))
                    } else {
                        Button(store.L("subagent.collect")) {
                            store.collectSubagent(parentThreadID: parentID, subagentThreadID: sub.threadID)
                        }
                        .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                    }
                    Button(store.L("subagent.open")) {
                        store.selectThread(sub.threadID)
                    }
                    .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(OneAgentColors.wellBg.opacity(0.65), in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
            }
        }
        .padding(.horizontal, OneAgentMetrics.s16)
        .padding(.vertical, 10)
        .background(OneAgentColors.cardBg)
        .overlay(alignment: .bottom) { OneAgentHairline(orientation: .horizontal) }
    }

    @ViewBuilder
    private func quotaRelayBanner(_ quota: QuotaHandoffState) -> some View {
        HStack(alignment: .center, spacing: OneAgentMetrics.s8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(OneAgentColors.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.L("quota.banner_title"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(OneAgentColors.warning)
                if !quota.message.isEmpty {
                    Text(quota.message)
                        .font(.system(size: 11))
                        .foregroundStyle(OneAgentColors.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: OneAgentMetrics.s8)
            ForEach(quota.suggestedDrivers, id: \.self) { drv in
                Button(store.Lf("quota.relay_action", store.L("driver.\(drv)"))) {
                    store.relayAfterQuota(to: drv)
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                .disabled(store.handoffInFlightThreadID != nil)
            }
            Button {
                withAnimation(OneAgentMotion.spring(reduceMotion: reduceMotion)) {
                    store.dismissQuotaHandoff()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(), cornerRadius: OneAgentMetrics.pillRadius))
            .help(store.L("quota.dismiss"))
        }
        .padding(.horizontal, OneAgentMetrics.s16)
        .padding(.vertical, OneAgentMetrics.s8)
        .background(OneAgentColors.warningSoft)
        .overlay(alignment: .bottom) { OneAgentHairline(orientation: .horizontal) }
    }

    @ViewBuilder
    private func noticeBanner(text: String, icon: String, tint: Color, bg: Color, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: OneAgentMetrics.s8) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(2)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(OneAgentInteractiveButtonStyle(variant: .icon(), cornerRadius: OneAgentMetrics.pillRadius))
        }
        .padding(.horizontal, OneAgentMetrics.s16)
        .padding(.vertical, OneAgentMetrics.s8)
        .background(bg)
        .overlay(alignment: .bottom) { OneAgentHairline(orientation: .horizontal) }
    }

    @ViewBuilder
    private func handoffCard(_ msg: ConversationMessage, _ info: HandoffCardInfo) -> some View {
        let expanded = expandedHandoffMessageIDs.contains(msg.id)
        let fromLabel = store.L("driver.\(info.fromDriver)")
        let toLabel = store.L("driver.\(info.toDriver)")
        HStack(alignment: .top, spacing: OneAgentMetrics.s12) {
            avatarBadge(for: .handoff)
            VStack(alignment: .leading, spacing: OneAgentMetrics.s8) {
                Button {
                    withAnimation(OneAgentMotion.hover(reduceMotion: reduceMotion)) {
                        if expanded {
                            expandedHandoffMessageIDs.remove(msg.id)
                        } else {
                            expandedHandoffMessageIDs.insert(msg.id)
                        }
                    }
                } label: {
                    HStack(spacing: OneAgentMetrics.s8) {
                        Text(store.Lf("handoff.card_title", fromLabel, toLabel))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(OneAgentColors.textPrimary)
                        Text(store.Lf("handoff.card_bytes", info.capsuleBytes))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(OneAgentColors.textMuted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(OneAgentColors.textMuted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if expanded {
                    if !info.breakpoint.isEmpty {
                        handoffSection(store.L("handoff.breakpoint"), info.breakpoint, mono: false)
                    }
                    if !info.originalGoal.isEmpty {
                        handoffSection(store.L("handoff.goal"), info.originalGoal, mono: false)
                    }
                    if !info.decisions.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.L("handoff.decisions").uppercased())
                                .font(.system(size: 9.5, weight: .semibold))
                                .tracking(0.4)
                                .foregroundStyle(OneAgentColors.textMuted)
                            ForEach(Array(info.decisions.enumerated()), id: \.offset) { _, decision in
                                Text("• \(decision)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(OneAgentColors.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.L("handoff.worktree_status").uppercased())
                            .font(.system(size: 9.5, weight: .semibold))
                            .tracking(0.4)
                            .foregroundStyle(OneAgentColors.textMuted)
                        if info.gitStatus.isEmpty {
                            Text(store.L("handoff.clean_status"))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(OneAgentColors.textMuted)
                        } else {
                            Text(info.gitStatus.joined(separator: "\n"))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OneAgentColors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !info.gitDiffStat.isEmpty {
                            Text(info.gitDiffStat)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OneAgentColors.textSecondary)
                                .padding(OneAgentMetrics.s8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
                        }
                    }
                    if !info.comments.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.L("handoff.comments").uppercased())
                                .font(.system(size: 9.5, weight: .semibold))
                                .tracking(0.4)
                                .foregroundStyle(OneAgentColors.textMuted)
                            ForEach(Array(info.comments.enumerated()), id: \.offset) { _, comment in
                                Text("\(comment.filePath):\(comment.lineNumber) [\(comment.author)] \(comment.body)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(OneAgentColors.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        handoffSection(store.L("handoff.comments"), store.L("handoff.no_comments"), mono: false)
                    }
                }
            }
            .padding(OneAgentMetrics.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OneAgentColors.accentSoft.opacity(0.35), in: RoundedRectangle(cornerRadius: OneAgentMetrics.outerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OneAgentMetrics.outerRadius, style: .continuous)
                    .strokeBorder(OneAgentColors.accentBorder, lineWidth: 0.75)
            )
        }
    }

    @ViewBuilder
    private func handoffSection(_ title: String, _ body: String, mono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(OneAgentColors.textMuted)
            Text(body)
                .font(.system(size: 11.5, design: mono ? .monospaced : .default))
                .foregroundStyle(OneAgentColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func checkpointActions(threadID: String, turnID: String) -> some View {
        if let cp = store.checkpoint(forTurn: turnID, threadID: threadID) {
            HStack(spacing: OneAgentMetrics.s8) {
                Button {
                    store.showCheckpointDiff(threadID: threadID, turnID: turnID)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 10))
                        Text(store.L("checkpoint.view_diff"))
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))

                Button {
                    store.requestRestoreCheckpoint(threadID: threadID, turnID: turnID)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward.circle")
                            .font(.system(size: 10))
                        Text(store.L("checkpoint.restore"))
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
                .disabled(store.restoringCheckpointID != nil)

                if cp.restoredAtMs != nil {
                    Text(store.L("checkpoint.restored_badge"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(OneAgentColors.success)
                }
                Spacer()
            }
        }
    }
}

private struct CheckpointDiffSheet: View {
    let store: WorkbenchStore
    let state: CheckpointDiffState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(OneAgentColors.accent)
                Text(store.Lf("checkpoint.diff_sheet_title", state.title))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(OneAgentColors.textPrimary)
                Spacer()
                Button(store.L("common.close")) {
                    store.dismissCheckpointDiff()
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .ghost, cornerRadius: OneAgentMetrics.pillRadius))
            }
            OneAgentHairline(orientation: .horizontal)
            ScrollView {
                Text(state.diff)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(OneAgentColors.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                    .strokeBorder(OneAgentColors.hairline, lineWidth: 0.75)
            )
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 420)
        .background(OneAgentColors.windowBg)
    }
}



// MARK: - Interactive Sub-Components with Hover & Press Polish

private struct TopNavTabButton: View {
    let title: String
    let badgeCount: Int
    let isActive: Bool
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(
                            isActive
                                ? OneAgentColors.accent
                                : (isHovering ? OneAgentColors.textPrimary : OneAgentColors.textMuted)
                        )
                    if badgeCount > 0 {
                        Text("\(badgeCount)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(OneAgentColors.accentSoft, in: Capsule())
                            .foregroundStyle(OneAgentColors.accent)
                    }
                }
                Spacer(minLength: 0)
                Rectangle()
                    .fill(isActive ? OneAgentColors.accent : .clear)
                    .frame(height: 2)
                    .clipShape(Capsule())
            }
            .frame(height: OneAgentMetrics.topBarHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .animation(OneAgentMotion.hover(reduceMotion: reduceMotion), value: isHovering)
        .animation(OneAgentMotion.spring(reduceMotion: reduceMotion), value: isActive)
        .onHover { isHovering = $0 }
    }
}

private struct SidebarWorkspaceRow: View {
    let name: String
    let badgeText: String
    let isSelected: Bool
    let isDark: Bool
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: OneAgentMetrics.s8) {
                Image(systemName: isSelected ? "folder.fill" : "folder")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? OneAgentColors.accent : OneAgentColors.textMuted)
                Text(name)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(isSelected ? OneAgentColors.textPrimary : OneAgentColors.textSecondary)
                Spacer()
                Text(badgeText)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        isSelected ? OneAgentColors.accentSoft : OneAgentColors.elevatedHoverBg.opacity(0.65),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .foregroundStyle(isSelected ? OneAgentColors.accent : OneAgentColors.textMuted)
            }
            .padding(.horizontal, OneAgentMetrics.s8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                    .fill(isSelected ? OneAgentColors.selectedBg : (isHovering ? OneAgentColors.elevatedHoverBg.opacity(0.7) : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous)
                    .strokeBorder(isSelected ? OneAgentColors.hairline : .clear, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: OneAgentMetrics.innerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .animation(OneAgentMotion.hover(reduceMotion: reduceMotion), value: isHovering)
        .onHover { isHovering = $0 }
    }
}

private struct SidebarThreadCard: View {
    let thread: AgentThread
    let driverLabel: String
    let statusLabel: String
    let policyLabel: String
    let isSelected: Bool
    let isDark: Bool
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var statusColor: Color {
        switch thread.status {
        case .approvalPending: return OneAgentColors.warning
        case .running: return OneAgentColors.success
        case .idle, .completed: return OneAgentColors.textMuted
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: OneAgentMetrics.s8) {
                // Row 1: Clean 6pt dot + driver name + quiet status text (no badge soup)
                HStack(spacing: 6) {
                    BreathingStatusDot(color: statusColor, isAnimating: thread.status == .running)
                    Text(driverLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isSelected ? OneAgentColors.accent : OneAgentColors.textSecondary)
                    Spacer()
                    Text(statusLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(statusColor)
                }

                // Row 2: Thread Title
                Text(thread.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? OneAgentColors.textPrimary : OneAgentColors.textSecondary)
                    .lineLimit(1)

                // Row 3: Branch & Policy (clean single-line metadata without awkward truncation)
                HStack(spacing: 6) {
                    if let branch = thread.worktreeBranch {
                        Text(branch)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(OneAgentColors.textMuted)
                            .lineLimit(1)
                            .layoutPriority(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(OneAgentColors.wellBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 3) {
                        Image(systemName: thread.enforcedByOneAgent ? "checkmark.shield.fill" : "arrow.triangle.2.circlepath")
                            .font(.system(size: 9.5))
                        Text(policyLabel)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(thread.enforcedByOneAgent ? OneAgentColors.success : OneAgentColors.textMuted)
                    .lineLimit(1)
                }
            }
            .padding(OneAgentMetrics.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: OneAgentMetrics.outerRadius, style: .continuous)
                    .fill(
                        isSelected
                            ? OneAgentColors.selectedBg
                            : (isHovering ? OneAgentColors.elevatedHoverBg.opacity(0.65) : OneAgentColors.cardBg.opacity(isDark ? 0.42 : 0.55))
                    )
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(OneAgentColors.accent)
                        .frame(width: 2.5)
                        .padding(.vertical, 8)
                        .padding(.leading, 1)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: OneAgentMetrics.outerRadius, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? OneAgentColors.accentBorder
                            : (isHovering ? OneAgentColors.hairlineStrong : OneAgentColors.hairline),
                        lineWidth: isSelected ? 1 : 0.75
                    )
            )
            .shadow(
                color: isSelected && !isDark ? OneAgentColors.cardShadow : .clear,
                radius: 6,
                x: 0,
                y: 2
            )
            .contentShape(RoundedRectangle(cornerRadius: OneAgentMetrics.outerRadius, style: .continuous))
        }
        .buttonStyle(ScalePressPlainStyle())
        .animation(OneAgentMotion.hover(reduceMotion: reduceMotion), value: isHovering)
        .onHover { isHovering = $0 }
    }
}

private struct ToolTimelineCard: View {
    let title: String
    let steps: [ToolStepItem]
    let isCollapsed: Bool
    let isDark: Bool
    let onToggle: () -> Void

    @State private var isHoveringHeader = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let totalMs = steps.reduce(0) { $0 + $1.durationMs }
        VStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: OneAgentMetrics.s8) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(OneAgentColors.textMuted)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                        .animation(OneAgentMotion.spring(reduceMotion: reduceMotion), value: isCollapsed)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(OneAgentColors.textPrimary)
                    Spacer()
                    Text("\(totalMs)ms")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(OneAgentColors.success)
                }
                .padding(.horizontal, OneAgentMetrics.s12)
                .padding(.vertical, 9)
                .background(isHoveringHeader ? OneAgentColors.elevatedHoverBg : OneAgentColors.cardBg)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .animation(OneAgentMotion.hover(reduceMotion: reduceMotion), value: isHoveringHeader)
            .onHover { isHoveringHeader = $0 }

            if !isCollapsed {
                OneAgentHairline(orientation: .horizontal)
                VStack(alignment: .leading, spacing: OneAgentMetrics.s8) {
                    ForEach(steps) { step in
                        HStack(spacing: OneAgentMetrics.s8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(OneAgentColors.success)
                            Text(step.name)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(OneAgentColors.accent)
                            Text(step.detail)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(OneAgentColors.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text("\(step.durationMs)ms")
                                .font(.system(size: 11, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(OneAgentColors.textMuted)
                        }
                    }
                }
                .padding(OneAgentMetrics.s12)
                .background(OneAgentColors.wellBg)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: OneAgentMetrics.outerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: OneAgentMetrics.outerRadius, style: .continuous)
                .strokeBorder(OneAgentColors.hairline, lineWidth: 1)
        )
    }
}

private struct ScalePressPlainStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(OneAgentMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
            .focusEffectDisabled()
    }
}

/// Allows dragging the frameless macOS window from empty areas of the custom top title bar.
private struct WindowDragSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView { DragNSView() }
    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

// MARK: - New Thread Sheet

struct NewThreadSheet: View {
    @Bindable var store: WorkbenchStore
    @State private var title = ""
    @State private var driver: CLIDriver = .claude
    @State private var worktreeEnabled = true
    @State private var branch = "wt/agent-task"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(store.L("new_thread.title"))
                .font(.headline)

            Form {
                TextField(store.L("new_thread.name_label"), text: $title, prompt: Text(store.L("new_thread.name_placeholder")))
                Picker(store.L("new_thread.driver_label"), selection: $driver) {
                    ForEach(CLIDriver.allCases) { d in
                        Text(store.L("driver.\(d.rawValue)")).tag(d)
                    }
                }
                Toggle(store.L("new_thread.worktree_toggle"), isOn: $worktreeEnabled)
                if worktreeEnabled {
                    TextField(store.L("new_thread.branch_label"), text: $branch)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(store.L("new_thread.cancel")) {
                    store.showNewThreadSheet = false
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .secondary, cornerRadius: OneAgentMetrics.innerRadius))

                Button(store.L("new_thread.create")) {
                    store.createThread(title: title, driver: driver, worktreeEnabled: worktreeEnabled, branch: branch)
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .primary, cornerRadius: OneAgentMetrics.innerRadius))
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

// MARK: - Settings Sheet

struct SettingsSheet: View {
    @Bindable var store: WorkbenchStore
    @State private var sshLeaseTokenDraft = ""
    @State private var newSecretName = ""
    @State private var newSecretValue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(store.L("settings.title"))
                .font(.headline)

            Form {
                Picker(store.L("settings.appearance"), selection: Binding(
                    get: { store.themeMode },
                    set: { store.setTheme($0) }
                )) {
                    Text(store.L("theme.system")).tag(AppThemeMode.system)
                    Text(store.L("theme.light")).tag(AppThemeMode.light)
                    Text(store.L("theme.dark")).tag(AppThemeMode.dark)
                }

                Picker(store.L("settings.language"), selection: Binding(
                    get: { store.localeMode },
                    set: { store.setLocale($0) }
                )) {
                    Text(store.L("locale.system")).tag(AppLocaleMode.system)
                    Text("简体中文 (zh-CN)").tag(AppLocaleMode.zhHans)
                    Text("English (en-US)").tag(AppLocaleMode.en)
                }

                Section(store.L("settings.security")) {
                    Toggle(store.L("approval.touchid_guard"), isOn: $store.touchIDForHighRisk)
                    Text(store.L("settings.touchid_desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(store.L("settings.login.section")) {
                    Toggle(store.L("settings.login.toggle"), isOn: Binding(
                        get: { store.launchAtLoginEnabled },
                        set: { store.setLaunchAtLogin($0) }
                    ))
                    Text(store.L(store.launchAtLoginStatus == .requiresApproval
                        ? "settings.login.requires_approval_hint"
                        : "settings.login.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                sshRemoteSection
                driverSecretsSection
                skillLockSection
                updateSection
            }
            .formStyle(.grouped)

            if let message = store.settingsMessage, !message.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                    Text(message)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.green)
            }
            if let errorMessage = store.settingsErrorMessage, !errorMessage.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(errorMessage)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(store.L("settings.done")) {
                    store.showSettingsSheet = false
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .primary, cornerRadius: OneAgentMetrics.innerRadius))
            }
        }
        .padding(18)
        .frame(width: 640, height: 720)
        .task {
            await store.reloadSettingsState()
        }
        .onDisappear {
            store.handleSettingsSheetClosed()
        }
    }

    @ViewBuilder
    private var sshRemoteSection: some View {
        Section(store.L("settings.ssh.section")) {
            TextField(
                store.L("settings.ssh.host"),
                text: $store.sshRemoteHost,
                prompt: Text("devbox.example.com")
            )
            TextField(store.L("settings.ssh.port"), text: $store.sshRemotePort, prompt: Text("22"))
            TextField(
                store.L("settings.ssh.identity"),
                text: $store.sshRemoteIdentityFile,
                prompt: Text("~/.ssh/id_ed25519")
            )
            TextField(store.L("settings.ssh.binary"), text: $store.sshRemoteBinary, prompt: Text("oneagent"))
            TextField(
                store.L("settings.ssh.token_env"),
                text: $store.sshRemoteTokenEnv,
                prompt: Text("ONEAGENT_MCP_TOKEN")
            )

            HStack(spacing: 8) {
                SecureField(
                    store.L("settings.ssh.lease_token"),
                    text: $sshLeaseTokenDraft,
                    prompt: Text(store.L("settings.ssh.lease_token_placeholder"))
                )
                Button(store.L("settings.ssh.token_save")) {
                    if store.saveSSHLeaseToken(sshLeaseTokenDraft) {
                        sshLeaseTokenDraft = ""
                    }
                }
                .disabled(sshLeaseTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack(spacing: 8) {
                Text(
                    store.sshLeaseTokenStored
                        ? store.L("settings.ssh.token_stored")
                        : store.L("settings.ssh.token_missing")
                )
                .font(.caption)
                .foregroundStyle(store.sshLeaseTokenStored ? Color.secondary : Color.orange)
                Spacer()
                Button(store.L("settings.ssh.token_clear")) {
                    store.clearSSHLeaseToken()
                }
                .disabled(!store.sshLeaseTokenStored)
            }

            HStack(spacing: 8) {
                Button(store.L("settings.ssh.save")) {
                    _ = store.saveSSHRemoteSettings()
                }
                Button {
                    Task { await store.testSSHConnection() }
                } label: {
                    HStack(spacing: 6) {
                        if store.sshTesting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(store.sshTesting ? store.L("settings.ssh.testing") : store.L("settings.ssh.test"))
                    }
                }
                .disabled(
                    store.sshTesting
                        || store.sshRemoteHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            if let testMessage = store.sshTestMessage, !testMessage.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: store.sshTestSucceeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    Text(testMessage)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(store.sshTestSucceeded ? .green : .red)
            }

            Text(store.L("settings.ssh.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var driverSecretsSection: some View {
        Section(store.L("settings.secrets.section")) {
            if store.driverSecretEnvNames.isEmpty {
                Text(store.L("settings.secrets.empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.driverSecretEnvNames, id: \.self) { name in
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .foregroundStyle(.secondary)
                        Text(name)
                            .font(.callout.monospaced())
                        Spacer()
                        Button(store.L("settings.secrets.delete")) {
                            store.removeDriverSecret(envName: name)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(
                    store.L("settings.secrets.env_name"),
                    text: $newSecretName,
                    prompt: Text("ANTHROPIC_API_KEY")
                )
                SecureField(
                    store.L("settings.secrets.value"),
                    text: $newSecretValue,
                    prompt: Text(store.L("settings.secrets.value_placeholder"))
                )
            }

            Button(store.L("settings.secrets.save")) {
                if store.addDriverSecret(envName: newSecretName, value: newSecretValue) {
                    newSecretName = ""
                    newSecretValue = ""
                }
            }
            .disabled(
                newSecretName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || newSecretValue.isEmpty
            )

            Text(store.L("settings.secrets.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var skillLockSection: some View {
        Section(store.L("settings.skills.section")) {
            HStack(alignment: .firstTextBaseline) {
                Text(store.L("settings.skills.workspace"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(
                    store.skillWorkspacePath.isEmpty
                        ? store.L("settings.skills.no_workspace")
                        : store.skillWorkspacePath
                )
                .font(.caption.monospaced())
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            }

            if let state = store.skillLockState {
                HStack {
                    Text(store.L("settings.skills.status"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !state.locked {
                        Text(store.L("settings.skills.status_unlocked"))
                            .foregroundStyle(.orange)
                    } else if state.valid {
                        Text(store.Lf("settings.skills.status_valid_fmt", state.fileCount))
                            .foregroundStyle(.green)
                    } else {
                        Text(store.L("settings.skills.status_drift"))
                            .foregroundStyle(.red)
                    }
                }
                if let root = state.root, !root.isEmpty {
                    Text(store.Lf("settings.skills.root_fmt", root))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let drift = state.driftFiles, !drift.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.L("settings.skills.drift_files"))
                            .font(.caption)
                            .foregroundStyle(.red)
                        ForEach(drift, id: \.self) { file in
                            Text(file)
                                .font(.caption.monospaced())
                                .foregroundStyle(.red)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                if let stateMessage = state.message, !stateMessage.isEmpty {
                    Text(stateMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(store.L("settings.skills.no_status"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button(store.L("settings.skills.refresh")) {
                    Task { await store.refreshSkillLockStatus() }
                }
                Button(store.L("settings.skills.lock")) {
                    Task { await store.lockSkills() }
                }
                Button(store.L("settings.skills.verify")) {
                    Task { await store.verifySkills() }
                }
                if store.skillLockBusy {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .disabled(store.skillLockBusy || store.skillWorkspacePath.isEmpty)

            Text(store.L("settings.skills.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var updateSection: some View {
        Section(store.L("settings.update.section")) {
            updateHeaderRows
            updateCheckDetails
            updateDownloadDetails
            updateErrorDetails
            updateActionButtons
            updateLastInstallDetails
        }
    }

    @ViewBuilder
    private var updateHeaderRows: some View {
        if let status = store.updateStatus {
            HStack(alignment: .firstTextBaseline) {
                Text(store.L("settings.update.current_version"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(status.currentVersion)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(store.L("settings.update.state"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(store.localizedUpdateState(status.state))
                    .foregroundStyle(updateStateColor(status.state))
            }
        } else if store.connectionState != .connected {
            Text(store.L("settings.update.daemon_offline"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text(store.L("settings.update.no_status"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var updateCheckDetails: some View {
        if let check = store.effectiveUpdateCheck {
            if check.updateAvailable {
                Text(store.Lf("settings.update.latest_version_fmt", check.latestVersion))
            } else {
                Text(store.L("settings.update.up_to_date"))
                    .foregroundStyle(.secondary)
            }
            if let title = check.title, !title.isEmpty {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let notes = check.notes, !notes.isEmpty {
                // Release notes are rendered as plain truncated text only, never HTML.
                Text(notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
            }
            if !check.publisherVerified {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(store.L(check.checksumVerified
                                 ? "settings.update.publisher_not_verified"
                                 : "settings.update.publisher_not_configured"))
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.orange)
            }
            if let assetError = check.assetError {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "xmark.octagon.fill")
                    Text(store.localizedUpdateErrorInfo(assetError))
                        .lineLimit(3)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var updateDownloadDetails: some View {
        if let download = store.updateStatus?.download {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(max(0, min(100, download.percent))), total: 100)
                HStack {
                    Text(store.Lf("settings.update.progress_fmt", download.percent))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let downloadState = download.state, !downloadState.isEmpty {
                        Text(store.localizedUpdateDownloadState(downloadState))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var updateErrorDetails: some View {
        // Local action errors take priority over the daemon's last status error,
        // matching the Windows client so a fresh RPC failure is never hidden.
        if let rpcError = store.localizedUpdateError, !rpcError.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "xmark.octagon.fill")
                Text(rpcError)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.red)
        } else if let statusError = store.updateStatus?.error {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "xmark.octagon.fill")
                Text(store.localizedUpdateErrorInfo(statusError))
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var updateActionButtons: some View {
        HStack(spacing: 8) {
            Button(store.L("settings.update.check")) {
                Task { await store.checkForUpdates() }
            }
            .disabled(!canCheckForUpdates)

            Button(store.L("settings.update.download")) {
                Task { await store.downloadUpdate() }
            }
            .disabled(!canDownloadUpdate)

            if store.isUpdateDownloading {
                Button(store.L("settings.update.cancel")) {
                    Task { await store.cancelUpdate() }
                }
                .disabled(store.updateBusy)
            }

            Button(updateInstallButtonTitle) {
                Task { await store.installUpdate() }
            }
            .disabled(!canInstallUpdate)

            if store.isUpdateBusy {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var updateLastInstallDetails: some View {
        if let install = store.effectiveUpdateInstall {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(store.L("settings.update.last_install"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(store.localizedUpdateInstallStatus(install.status))
                }
                .font(.caption)
                if let message = install.message, !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.tail)
                }
                if install.manualInstallRequired {
                    Text(store.L("settings.update.manual_install_required"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if install.restartRequired {
                    Text(store.L("settings.update.restart_required"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let hint = install.commandHint, !hint.isEmpty {
                    Text(store.Lf("settings.update.command_hint_fmt", hint))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var canCheckForUpdates: Bool {
        guard store.connectionState == .connected, !store.isUpdateBusy else { return false }
        guard let state = store.updateStatus?.state else { return true }
        return state == "idle" || state == "ready" || state == "error"
    }

    private var canDownloadUpdate: Bool {
        guard store.connectionState == .connected, !store.isUpdateBusy else { return false }
        guard let check = store.effectiveUpdateCheck else { return false }
        return check.updateAvailable && check.asset != nil
    }

    private var canInstallUpdate: Bool {
        guard store.connectionState == .connected, !store.isUpdateBusy else { return false }
        return store.updateStatus?.staged?.verified == true
    }

    private var updateInstallButtonTitle: String {
        if canInstallUpdate,
           let status = store.effectiveUpdateInstall?.status,
           status == "installer_launched" {
            return store.L("settings.update.open_installer")
        }
        return store.L("settings.update.install")
    }

    private func updateStateColor(_ state: String) -> Color {
        switch state {
        case "ready":
            return .green
        case "error":
            return .red
        case "downloading", "checking", "installing":
            return .orange
        default:
            return .secondary
        }
    }
}
