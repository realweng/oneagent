import AppKit
import OneAgentCore
import SwiftUI

extension WorkbenchView {
    // MARK: - Left Vibrancy Sidebar (256pt)

    var sidebarPane: some View {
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

    @ViewBuilder
    func subagentTreeSection(parent: AgentThread, children: [SubagentInfo]) -> some View {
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
}

struct SidebarWorkspaceRow: View {
    let name: String
    let badgeText: String
    let isSelected: Bool
    let isDark: Bool
    let action: () -> Void

    @State var isHovering = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion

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

struct SidebarThreadCard: View {
    let thread: AgentThread
    let driverLabel: String
    let statusLabel: String
    let policyLabel: String
    let isSelected: Bool
    let isDark: Bool
    let action: () -> Void

    @State var isHovering = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var statusColor: Color {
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
