import AppKit
import OneAgentCore
import SwiftUI

struct WorkbenchView: View {
    @Bindable var store: WorkbenchStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var collapsedToolMessageIDs: Set<String> = []
    @State private var copiedMessageID: String?

    private var isDark: Bool {
        switch store.themeMode {
        case .dark: return true
        case .light: return false
        case .system: return colorScheme == .dark
        }
    }

    var body: some View {
        NavigationSplitView {
            sidebarPane
                .navigationSplitViewColumnWidth(min: 240, ideal: 268, max: 320)
        } detail: {
            HStack(spacing: 0) {
                centerConversationPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if store.showInspector || store.showTerminal {
                    Divider()
                    rightInspectorAndTerminalPane
                        .frame(width: 396)
                }
            }
            .background(OneAgentColors.canvasBg)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                HStack(spacing: 8) {
                    KeystoneMonogramView(size: 22)
                    Text("OneAgent")
                        .font(.system(size: 13.5, weight: .semibold))
                    daemonStatusCapsule
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Picker("", selection: Binding(
                    get: { store.localeMode },
                    set: { store.setLocale($0) }
                )) {
                    Text(store.L("locale.system")).tag(AppLocaleMode.system)
                    Text(store.L("locale.zh")).tag(AppLocaleMode.zhHans)
                    Text(store.L("locale.en")).tag(AppLocaleMode.en)
                }
                .pickerStyle(.segmented)
                .frame(width: 152)

                Picker("", selection: Binding(
                    get: { store.themeMode },
                    set: { store.setTheme($0) }
                )) {
                    Text(store.L("theme.system")).tag(AppThemeMode.system)
                    Text(store.L("theme.light")).tag(AppThemeMode.light)
                    Text(store.L("theme.dark")).tag(AppThemeMode.dark)
                }
                .pickerStyle(.segmented)
                .frame(width: 162)

                Button {
                    store.showInspector.toggle()
                } label: {
                    Label(store.L("toolbar.inspector"), systemImage: "sidebar.right")
                }
                .help(store.L("toolbar.inspector"))

                Button {
                    store.showTerminal.toggle()
                } label: {
                    Label(store.L("toolbar.terminal"), systemImage: "terminal")
                }
                .help(store.L("toolbar.terminal"))

                Button {
                    store.showSettingsSheet = true
                } label: {
                    Label(store.L("sidebar.settings"), systemImage: "gearshape")
                }
                .help(store.L("sidebar.settings"))
            }
        }
        .sheet(isPresented: $store.showNewThreadSheet) {
            NewThreadSheet(store: store)
        }
        .sheet(isPresented: $store.showSettingsSheet) {
            SettingsSheet(store: store)
        }
        .preferredColorScheme(store.themeMode.swiftUIColorScheme)
    }

    // MARK: - Daemon Status Capsule

    private var daemonStatusCapsule: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(store.connectionState == .connected ? OneAgentColors.success : OneAgentColors.warning)
                .frame(width: 7, height: 7)
            Text(
                store.connectionState == .connected
                    ? store.L("conn.connected")
                    : (store.connectionState == .connecting ? store.L("conn.connecting") : store.L("conn.offline"))
            )
            .font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(store.connectionState == .connected ? OneAgentColors.successSoft : OneAgentColors.warningSoft)
        )
        .foregroundStyle(store.connectionState == .connected ? OneAgentColors.success : OneAgentColors.warning)
    }

    // MARK: - Left Vibrancy Sidebar

    private var sidebarPane: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Workspaces
                    VStack(alignment: .leading, spacing: 6) {
                        Text(store.L("sidebar.workspaces").uppercased())
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(OneAgentColors.textMuted)
                            .padding(.horizontal, 6)

                        ForEach(store.projects) { project in
                            let count = store.threads.filter { $0.projectID == project.id }.count
                            Button {
                                store.activeProjectID = project.id
                                if let first = store.activeProjectThreads.first {
                                    store.activeThreadID = first.id
                                }
                            } label: {
                                HStack {
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(project.id == store.activeProjectID ? OneAgentColors.accent : OneAgentColors.textMuted)
                                    Text(project.name)
                                        .font(.system(size: 12.5, weight: project.id == store.activeProjectID ? .semibold : .regular, design: .monospaced))
                                    Spacer()
                                    Text(count > 0 ? store.Lf("sidebar.thread_count", count) : store.L("sidebar.idle"))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(OneAgentColors.surface, in: RoundedRectangle(cornerRadius: 4))
                                        .foregroundStyle(OneAgentColors.textMuted)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    project.id == store.activeProjectID ? OneAgentColors.surfaceLowest.opacity(0.9) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // Parallel Threads
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(store.L("sidebar.threads").uppercased())
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(OneAgentColors.textMuted)
                            Spacer()
                            Button {
                                store.showNewThreadSheet = true
                            } label: {
                                Label(store.L("sidebar.new_thread"), systemImage: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(OneAgentColors.accent, in: RoundedRectangle(cornerRadius: 6))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 6)

                        ForEach(store.activeProjectThreads) { thread in
                            threadCard(thread)
                        }
                    }
                }
                .padding(10)
            }

            Divider()
            HStack {
                Text("v3.1 · Pure Native")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(OneAgentColors.textMuted)
                Spacer()
                let pending = store.pendingApprovals.count
                Text(store.Lf("sidebar.approvals_footer", pending))
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(pending > 0 ? OneAgentColors.warningSoft : OneAgentColors.surface, in: Capsule())
                    .foregroundStyle(pending > 0 ? OneAgentColors.warning : OneAgentColors.textMuted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .background(.ultraThinMaterial)
    }

    private func threadCard(_ thread: AgentThread) -> some View {
        let isSelected = thread.id == store.activeThreadID
        return Button {
            store.activeThreadID = thread.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    badgePill(store.L("driver.\(thread.driver.rawValue)"), fg: OneAgentColors.accent, bg: OneAgentColors.accentSoft, mono: true)
                    Spacer()
                    let statusFg = thread.status == .approvalPending ? OneAgentColors.warning : (thread.status == .running ? OneAgentColors.success : OneAgentColors.textMuted)
                    let statusBg = thread.status == .approvalPending ? OneAgentColors.warningSoft : (thread.status == .running ? OneAgentColors.successSoft : OneAgentColors.surface)
                    badgePill(store.L("status.\(thread.status.rawValue)"), fg: statusFg, bg: statusBg)
                }

                Text(thread.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(OneAgentColors.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if let branch = thread.worktreeBranch {
                        badgePill(branch, fg: OneAgentColors.textMuted, bg: OneAgentColors.surface, mono: true)
                    }
                    badgePill(
                        store.L(thread.enforcedByOneAgent ? "badge.enforced" : "badge.delegated"),
                        fg: thread.enforcedByOneAgent ? OneAgentColors.success : OneAgentColors.textMuted,
                        bg: thread.enforcedByOneAgent ? OneAgentColors.successSoft : OneAgentColors.surface
                    )
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OneAgentColors.surfaceLowest, in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? OneAgentColors.accent : OneAgentColors.borderSubtle, lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Center Conversation & Approval Pane

    private var centerConversationPane: some View {
        VStack(spacing: 0) {
            if let thread = store.activeThread {
                // Thread header
                HStack(spacing: 8) {
                    badgePill(store.L("driver.\(thread.driver.rawValue)"), fg: OneAgentColors.accent, bg: OneAgentColors.accentSoft, mono: true)
                    Text(thread.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OneAgentColors.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    if let branch = thread.worktreeBranch {
                        badgePill(branch, fg: OneAgentColors.textMuted, bg: OneAgentColors.surface, mono: true)
                    }
                    badgePill(
                        store.L(thread.enforcedByOneAgent ? "badge.enforced" : "badge.delegated"),
                        fg: thread.enforcedByOneAgent ? OneAgentColors.success : OneAgentColors.textMuted,
                        bg: thread.enforcedByOneAgent ? OneAgentColors.successSoft : OneAgentColors.surface
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(OneAgentColors.surfaceLow)
                Divider()

                if let err = store.errorBanner {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(OneAgentColors.danger)
                        Text(err)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(OneAgentColors.danger)
                        Spacer()
                        Button("×") { store.errorBanner = nil }
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(OneAgentColors.dangerSoft)
                    Divider()
                }

                // High-performance LazyVStack + AppKit NSTextView stream
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(store.messagesByThread[thread.id] ?? []) { msg in
                            messageRow(msg)
                        }
                    }
                    .padding(18)
                }

                // Native Approval Confirmation Deck
                if !store.pendingApprovals.isEmpty {
                    Divider()
                    approvalDeck
                }

                // Native Prompt Composer
                Divider()
                composerBar
            } else {
                ContentUnavailableView(store.L("chat.empty"), systemImage: "bubble.left.and.bubble.right")
            }
        }
    }

    private func messageRow(_ msg: ConversationMessage) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if msg.role == .assistant {
                Text("OA")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .frame(width: 26, height: 26)
                    .background(OneAgentColors.accentSoft, in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(OneAgentColors.accent)
            } else if msg.role == .user {
                Spacer(minLength: 48)
            }

            VStack(alignment: .leading, spacing: 8) {
                if !msg.toolSteps.isEmpty {
                    toolCallCard(messageID: msg.id, steps: msg.toolSteps)
                }

                NativeSelectableTextView(text: msg.text, isCode: false, isDark: isDark)

                if let code = msg.codeBody, let filename = msg.codeFilename {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("\(filename) · \(msg.codeLanguage ?? "Code")")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OneAgentColors.textMuted)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                                copiedMessageID = msg.id
                            } label: {
                                Text(copiedMessageID == msg.id ? store.L("chat.copied") : store.L("chat.copy"))
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(OneAgentColors.surfaceLow)
                        Divider()
                        NativeSelectableTextView(text: code, isCode: true, isDark: isDark)
                            .padding(10)
                            .background(OneAgentColors.surfaceLowest)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(OneAgentColors.borderSubtle, lineWidth: 1))
                }
            }
            .padding(msg.role == .user ? 12 : 0)
            .background(
                msg.role == .user ? OneAgentColors.surfaceLow : Color.clear,
                in: RoundedRectangle(cornerRadius: 11)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(msg.role == .user ? OneAgentColors.borderSubtle : Color.clear, lineWidth: 1)
            )
        }
    }

    private func toolCallCard(messageID: String, steps: [ToolStepItem]) -> some View {
        let isCollapsed = collapsedToolMessageIDs.contains(messageID)
        let totalMs = steps.reduce(0) { $0 + $1.durationMs }
        return VStack(spacing: 0) {
            Button {
                if isCollapsed {
                    collapsedToolMessageIDs.remove(messageID)
                } else {
                    collapsedToolMessageIDs.insert(messageID)
                }
            } label: {
                HStack {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                    Text(store.Lf("chat.tool_steps", steps.count))
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    badgePill("\(totalMs)ms", fg: OneAgentColors.success, bg: OneAgentColors.successSoft, mono: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(OneAgentColors.surfaceLow)

            if !isCollapsed {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(steps) { step in
                        HStack {
                            badgePill(step.name, fg: OneAgentColors.accent, bg: OneAgentColors.accentSoft, mono: true)
                            Text(step.detail)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(OneAgentColors.textSecondary)
                                .lineLimit(1)
                            Spacer()
                            Text("\(step.durationMs)ms")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OneAgentColors.textMuted)
                        }
                    }
                }
                .padding(10)
                .background(OneAgentColors.surfaceLowest)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(OneAgentColors.borderSubtle, lineWidth: 1))
    }

    private var approvalDeck: some View {
        VStack(spacing: 8) {
            ForEach(store.pendingApprovals) { apr in
                let remaining = store.remainingTTLSeconds(for: apr)
                let expired = remaining <= 0
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        let riskText = store.L("approval.risk.\(apr.riskLevel.lowercased())")
                        badgePill(store.Lf("approval.risk", riskText), fg: OneAgentColors.warning, bg: OneAgentColors.warningSoft)
                        badgePill(apr.toolName, fg: OneAgentColors.textSecondary, bg: OneAgentColors.surface, mono: true)
                        badgePill(store.L("badge.enforced"), fg: OneAgentColors.success, bg: OneAgentColors.successSoft)
                        Spacer()
                        badgePill(
                            expired ? store.L("approval.expired") : store.Lf("approval.ttl", remaining),
                            fg: expired ? OneAgentColors.danger : OneAgentColors.warning,
                            bg: expired ? OneAgentColors.dangerSoft : OneAgentColors.warningSoft,
                            mono: true
                        )
                    }

                    Text(apr.command ?? apr.targetPath ?? apr.id)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(OneAgentColors.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(OneAgentColors.surfaceLow, in: RoundedRectangle(cornerRadius: 7))

                    HStack {
                        Toggle(isOn: $store.touchIDForHighRisk) {
                            Label(store.L("approval.touchid_guard"), systemImage: "touchid")
                                .font(.system(size: 11.5))
                                .foregroundStyle(OneAgentColors.textMuted)
                        }
                        .toggleStyle(.checkbox)

                        Spacer()

                        Button(store.L("approval.deny")) {
                            store.resolveApproval(apr, allow: false)
                        }
                        .buttonStyle(.bordered)
                        .tint(OneAgentColors.danger)
                        .disabled(expired)

                        Button(store.L("approval.approve")) {
                            store.resolveApproval(apr, allow: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(OneAgentColors.accent)
                        .disabled(expired)
                    }
                }
                .padding(11)
                .background(OneAgentColors.surfaceLowest, in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(expired ? OneAgentColors.danger : OneAgentColors.warning.opacity(0.6), lineWidth: 1)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(OneAgentColors.surfaceLow)
    }

    private var composerBar: some View {
        HStack(spacing: 8) {
            TextField(store.L("chat.composer_placeholder"), text: $store.draftPrompt)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(OneAgentColors.surfaceLow, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(OneAgentColors.borderSubtle, lineWidth: 1))
                .onSubmit { store.sendPrompt() }

            Button(store.L("chat.send")) {
                store.sendPrompt()
            }
            .buttonStyle(.borderedProminent)
            .tint(OneAgentColors.accent)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(OneAgentColors.surfaceLowest)
    }

    // MARK: - Right Inspector + SwiftTerm Drawer

    private var rightInspectorAndTerminalPane: some View {
        VStack(spacing: 0) {
            if store.showInspector {
                VStack(spacing: 0) {
                    HStack {
                        Picker("", selection: $store.inspectorTab) {
                            Text(store.L("inspector.tab.diff")).tag(0)
                            Text(store.L("inspector.tab.runtime")).tag(1)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 190)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(OneAgentColors.surfaceLow)
                    Divider()

                    if store.inspectorTab == 0 {
                        diffInspectorView
                    } else {
                        runtimeInspectorView
                    }
                }
                .frame(maxHeight: .infinity)
            }

            if store.showTerminal {
                Divider()
                VStack(spacing: 0) {
                    HStack {
                        Label(store.L("terminal.title"), systemImage: "terminal")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        Spacer()
                        Text(store.L("terminal.scrollback_hint"))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(OneAgentColors.textMuted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(OneAgentColors.surface)
                    Divider()

                    let cwd = store.projects.first(where: { $0.id == store.activeProjectID })?.rootPath
                        ?? FileManager.default.homeDirectoryForCurrentUser.path
                    NativeTerminalDrawerView(
                        workingDirectory: cwd,
                        isDark: isDark,
                        isScreenshotMode: store.isScreenshotMode
                    )
                    .padding(6)
                    .background(OneAgentColors.surfaceLowest)
                }
                .frame(height: 225)
            }
        }
    }

    private var diffInspectorView: some View {
        ScrollView {
            if let tid = store.activeThread?.id, let diff = store.diffsByThread[tid] {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(diff.filePath)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                        Spacer()
                        badgePill("+\(diff.added)", fg: OneAgentColors.success, bg: OneAgentColors.successSoft, mono: true)
                        badgePill("-\(diff.removed)", fg: OneAgentColors.danger, bg: OneAgentColors.dangerSoft, mono: true)
                        Button(store.L("inspector.reveal")) {
                            store.revealPath(diff.filePath)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(10)
                    .background(OneAgentColors.surfaceLow)
                    Divider()

                    ForEach(diff.lines) { line in
                        HStack(alignment: .top, spacing: 6) {
                            Text("\(line.lineNumber)")
                                .frame(width: 28, alignment: .trailing)
                                .foregroundStyle(OneAgentColors.textMuted)
                            Text(line.kind == .addition ? "+" : (line.kind == .deletion ? "-" : " "))
                                .frame(width: 10)
                            Text(line.content)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.system(size: 11.5, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            line.kind == .addition ? OneAgentColors.diffAddBg : (line.kind == .deletion ? OneAgentColors.diffDelBg : Color.clear)
                        )
                        .foregroundStyle(
                            line.kind == .addition ? OneAgentColors.diffAddFg : (line.kind == .deletion ? OneAgentColors.diffDelFg : OneAgentColors.textSecondary)
                        )
                    }

                    ForEach(diff.comments) { comment in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(comment.author) · L\(comment.lineNumber)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(OneAgentColors.accent)
                            Text(comment.body)
                                .font(.system(size: 12))
                                .foregroundStyle(OneAgentColors.textPrimary)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(OneAgentColors.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                        .padding(10)
                    }

                    HStack(spacing: 6) {
                        TextField(store.L("inspector.comment_placeholder"), text: $store.draftComment)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { store.addInlineComment() }
                        Button(store.L("inspector.comment_submit")) {
                            store.addInlineComment()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(10)
                }
            } else {
                Text(store.L("inspector.diff_empty"))
                    .font(.system(size: 12))
                    .foregroundStyle(OneAgentColors.textMuted)
                    .padding(16)
            }
        }
        .background(OneAgentColors.surfaceLowest)
    }

    private var runtimeInspectorView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(store.L("inspector.runtime_title").uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(OneAgentColors.textMuted)

                kvRow(store.L("inspector.connection"), store.connectionState.rawValue)
                kvRow(store.L("inspector.version"), store.daemonStatus?.version ?? "0.1.0-dev")
                kvRow(store.L("inspector.socket"), store.daemonStatus?.socketPath ?? "UDS")
                kvRow(store.L("inspector.pending"), "\(store.pendingApprovals.count)")
                kvRow(store.L("inspector.driver"), store.activeThread.map { store.L("driver.\($0.driver.rawValue)") } ?? "—")
                kvRow(store.L("inspector.worktree"), store.activeThread?.worktreeBranch ?? store.L("inspector.worktree_off"))

                HStack(spacing: 8) {
                    Button(store.L("inspector.refresh")) {
                        Task { await store.refreshApprovals(preserveDemoIfEmpty: false) }
                    }
                    .buttonStyle(.bordered)

                    Button(store.L("inspector.simulate")) {
                        store.simulateApproval()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(OneAgentColors.accent)
                }
                .padding(.top, 6)
            }
            .padding(14)
        }
        .background(OneAgentColors.surfaceLowest)
    }

    private func kvRow(_ key: String, _ val: String) -> some View {
        HStack {
            Text(key)
                .font(.system(size: 12))
                .foregroundStyle(OneAgentColors.textMuted)
            Spacer()
            Text(val)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(OneAgentColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func badgePill(_ text: String, fg: Color, bg: Color, mono: Bool = false) -> some View {
        Text(text)
            .font(mono ? .system(size: 10.5, weight: .medium, design: .monospaced) : .system(size: 10.5, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(bg, in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(fg)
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
                Button(store.L("new_thread.create")) {
                    store.createThread(title: title, driver: driver, worktreeEnabled: worktreeEnabled, branch: branch)
                }
                .buttonStyle(.borderedProminent)
                .tint(OneAgentColors.accent)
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
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(store.L("settings.done")) {
                    store.showSettingsSheet = false
                }
                .buttonStyle(.borderedProminent)
                .tint(OneAgentColors.accent)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}
