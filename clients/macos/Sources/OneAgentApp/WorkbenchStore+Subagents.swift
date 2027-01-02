import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    func loadSubagents(parentThreadID: String) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        do {
            let list = try await client.listSubagents(parentThreadID: parentThreadID)
            subagentsByParent[parentThreadID] = list
        } catch {
            if Diagnostics.isEnabled {
                Diagnostics.recordEvent(
                    layer: "macos.ui",
                    op: "subagent.list_error",
                    traceID: nil,
                    errCode: (error as? IPCError)?.errorCode,
                    extra: ["parent_thread_id": parentThreadID]
                )
            }
        }
    }

    func toggleSubagentCard(_ parentID: String) {
        toggleSubagentExpansion(parentID)
    }

    func cancelSubagent(parentThreadID: String, subagentThreadID: String) {
        guard let client = daemonClient, !isScreenshotMode else {
            if var list = subagentsByParent[parentThreadID],
               let idx = list.firstIndex(where: { $0.threadID == subagentThreadID }) {
                list[idx] = SubagentInfo(
                    threadID: list[idx].threadID,
                    parentThreadID: list[idx].parentThreadID,
                    title: list[idx].title,
                    driverID: list[idx].driverID,
                    isolationMode: list[idx].isolationMode,
                    status: "failed",
                    lastTurnState: list[idx].lastTurnState,
                    activeTurnID: nil,
                    worktreePath: list[idx].worktreePath,
                    worktreeBranch: list[idx].worktreeBranch,
                    lastAssistantText: list[idx].lastAssistantText,
                    createdAtMs: list[idx].createdAtMs,
                    updatedAtMs: list[idx].updatedAtMs
                )
                subagentsByParent[parentThreadID] = list
            }
            return
        }
        Task {
            do {
                let res = try await client.cancelSubagent(parentThreadID: parentThreadID, subagentThreadID: subagentThreadID)
                self.upsertSubagent(res.subagent, parentID: parentThreadID)
                await self.reloadThreads()
                await self.loadSubagents(parentThreadID: parentThreadID)
            } catch {
                self.reportError(error)
            }
        }
    }

    func collectSubagent(parentThreadID: String, subagentThreadID: String) {
        guard let client = daemonClient, !isScreenshotMode else {
            if let info = subagentInfos(for: parentThreadID).first(where: { $0.threadID == subagentThreadID }) {
                let text = info.lastAssistantText ?? ""
                var list = messagesByThread[parentThreadID] ?? []
                let msgID = "subagent_collect_\(subagentThreadID)_\(Int(Date().timeIntervalSince1970))"
                list.append(ConversationMessage(
                    id: msgID,
                    role: .system,
                    text: "\(info.title): \(text.isEmpty ? L("subagent.no_output") : text)",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString()
                ))
                messagesByThread[parentThreadID] = list
            }
            return
        }
        Task {
            do {
                let res = try await client.collectSubagent(parentThreadID: parentThreadID, subagentThreadID: subagentThreadID)
                self.upsertSubagent(res.subagent, parentID: parentThreadID)
                var list = self.messagesByThread[parentThreadID] ?? []
                let msgID = "subagent_collect_\(subagentThreadID)_\(Int(Date().timeIntervalSince1970 * 1000))"
                let output = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                list.append(ConversationMessage(
                    id: msgID,
                    role: .system,
                    text: "\(res.subagent.title): \(output.isEmpty ? self.L("subagent.no_output") : output)",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: self.currentTimeString()
                ))
                self.messagesByThread[parentThreadID] = list
            } catch {
                self.reportError(error)
            }
        }
    }
}
