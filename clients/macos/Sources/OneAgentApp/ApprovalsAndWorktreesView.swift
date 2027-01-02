import AppKit
import OneAgentCore
import SwiftUI

extension WorkbenchView {
    // MARK: - Dedicated Approvals & Worktrees Sections

    var approvalsFullPane: some View {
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

    var worktreesSectionPane: some View {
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

    func worktreeCard(_ wt: WorktreeInfo) -> some View {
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

    // MARK: - Native Approval Confirmation Deck

    var approvalDeck: some View {
        VStack(spacing: OneAgentMetrics.s8) {
            ForEach(store.pendingApprovals) { apr in
                approvalCard(apr, showActions: true)
            }
        }
        .padding(.horizontal, OneAgentMetrics.s20)
        .padding(.top, OneAgentMetrics.s8)
        .padding(.bottom, OneAgentMetrics.s4)
    }

    func approvalCard(_ apr: ApprovalRecord, showActions: Bool) -> some View {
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
}
