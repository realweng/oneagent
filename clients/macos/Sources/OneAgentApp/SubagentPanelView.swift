import AppKit
import OneAgentCore
import SwiftUI

extension WorkbenchView {
    func checkpointTurnID(from messageID: String) -> String? {
        guard messageID.hasPrefix("stream_") else { return nil }
        let turn = String(messageID.dropFirst("stream_".count))
        return turn.isEmpty ? nil : turn
    }

    func subagentStatusColor(_ status: String) -> Color {
        switch status {
        case "approval_pending": return OneAgentColors.warning
        case "running": return OneAgentColors.success
        case "completed": return OneAgentColors.accent
        case "failed": return OneAgentColors.danger
        default: return OneAgentColors.textMuted
        }
    }

    func subagentStatusLabel(_ status: String) -> String {
        switch status {
        case "approval_pending": return store.L("subagent.status.approval_pending")
        case "running": return store.L("subagent.status.running")
        case "completed": return store.L("subagent.status.completed")
        case "failed": return store.L("subagent.status.failed")
        case "interrupted": return store.L("subagent.status.interrupted")
        default: return store.L("subagent.status.idle")
        }
    }

    func subagentIsolationLabel(_ mode: String) -> String {
        switch mode {
        case "worktree": return store.L("subagent.isolation.worktree")
        case "readonly": return store.L("subagent.isolation.readonly")
        default: return mode.isEmpty ? store.L("subagent.isolation.readonly") : mode
        }
    }

    @ViewBuilder
    func parallelSubagentsCard(parentID: String, subagents: [SubagentInfo]) -> some View {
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
}
