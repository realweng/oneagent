import AppKit
import OneAgentCore
import SwiftUI

extension WorkbenchView {
    @ViewBuilder
    func quotaRelayBanner(_ quota: QuotaHandoffState) -> some View {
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
    func noticeBanner(text: String, icon: String, tint: Color, bg: Color, onDismiss: @escaping () -> Void) -> some View {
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
    func handoffCard(_ msg: ConversationMessage, _ info: HandoffCardInfo) -> some View {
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
    func handoffSection(_ title: String, _ body: String, mono: Bool) -> some View {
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
}
