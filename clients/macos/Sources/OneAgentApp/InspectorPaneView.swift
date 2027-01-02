import AppKit
import OneAgentCore
import SwiftUI

extension WorkbenchView {
    // MARK: - Right Inspector + SwiftTerm Drawer (392pt)

    var rightInspectorAndTerminalPane: some View {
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

    func inspectorTabButton(title: String, index: Int) -> some View {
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

    var diffInspectorView: some View {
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

    var runtimeInspectorView: some View {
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

    func kvRow(_ key: String, _ val: String) -> some View {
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

    func statusChip(_ text: String, fg: Color, bg: Color, mono: Bool = false) -> some View {
        Text(text)
            .font(mono ? .system(size: 11, weight: .medium, design: .monospaced) : .system(size: 11, weight: .medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(bg, in: RoundedRectangle(cornerRadius: OneAgentMetrics.pillRadius, style: .continuous))
            .foregroundStyle(fg)
    }
}
