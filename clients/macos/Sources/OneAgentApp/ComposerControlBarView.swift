import AppKit
import OneAgentCore
import SwiftUI

extension WorkbenchView {
    // MARK: - Floating Elevated Bottom Composer Card

    func composerCard(for thread: AgentThread) -> some View {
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

    func selectorLabel(icon: String, text: String, warning: Bool = false) -> some View {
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
    func driverSelector(for thread: AgentThread) -> some View {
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
    func modelSelector(for thread: AgentThread) -> some View {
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
    func effortSelector(for thread: AgentThread) -> some View {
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
    func permissionSelector(for thread: AgentThread) -> some View {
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
    func contextPill(for thread: AgentThread) -> some View {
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
}
