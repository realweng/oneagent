import AppKit
import OneAgentCore
import SwiftUI

extension WorkbenchView {
    @ViewBuilder
    func checkpointActions(threadID: String, turnID: String) -> some View {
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

struct CheckpointDiffSheet: View {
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
