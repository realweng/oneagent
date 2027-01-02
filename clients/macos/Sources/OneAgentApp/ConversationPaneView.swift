import AppKit
import OneAgentCore
import SwiftUI

extension WorkbenchView {
    // MARK: - Center Conversation, Approval & Floating Composer Pane

    var centerConversationPane: some View {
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
    func messageRow(_ msg: ConversationMessage) -> some View {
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
    func avatarBadge(for role: ConversationMessage.Role) -> some View {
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
    func assistantMetricsFooter(_ metrics: MessageMetrics, messageID: String) -> some View {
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

    func metricsDetailText(_ metrics: MessageMetrics) -> String {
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

    func compactionCard(_ msg: ConversationMessage, _ info: CompactionCardInfo) -> some View {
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

    func sourceBadgeLabel(_ source: String) -> String {
        let key = "slash.source.\(source)"
        let localized = store.L(key)
        return localized == key ? source.uppercased() : localized
    }

    func slashSuggestionRow(_ cmd: SlashCommandCapability, isSelected: Bool, action: @escaping () -> Void) -> some View {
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

    func badgeView(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(OneAgentColors.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(OneAgentColors.accentSoft, in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous))
    }

    @ViewBuilder
    func slashCompletionPopup(for thread: AgentThread) -> some View {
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
}
