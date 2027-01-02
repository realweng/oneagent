import AppKit
import OneAgentCore
import SwiftUI

// MARK: - Interactive Sub-Components with Hover & Press Polish

struct TopNavTabButton: View {
    let title: String
    let badgeCount: Int
    let isActive: Bool
    let action: () -> Void

    @State var isHovering = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion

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

struct ToolTimelineCard: View {
    let title: String
    let steps: [ToolStepItem]
    let isCollapsed: Bool
    let isDark: Bool
    let onToggle: () -> Void

    @State var isHoveringHeader = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion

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

struct ScalePressPlainStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(OneAgentMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
            .focusEffectDisabled()
    }
}

/// Allows dragging the frameless macOS window from empty areas of the custom top title bar.
struct WindowDragSurface: NSViewRepresentable {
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
    @State var title = ""
    @State var driver: CLIDriver = .claude
    @State var worktreeEnabled = true
    @State var branch = "wt/agent-task"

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
