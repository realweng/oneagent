import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    func loadCheckpoints(threadID: String) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        do {
            let list = try await client.listCheckpoints(threadID: threadID)
            checkpointsByThread[threadID] = list
        } catch {
            if Diagnostics.isEnabled {
                Diagnostics.recordEvent(
                    layer: "macos.ui",
                    op: "checkpoint.list_error",
                    traceID: nil,
                    errCode: (error as? IPCError)?.errorCode,
                    extra: ["thread_id": threadID]
                )
            }
        }
    }

    func showCheckpointDiff(threadID: String, turnID: String) {
        if isScreenshotMode {
            let cp = checkpoint(forTurn: turnID, threadID: threadID)
            checkpointDiffState = CheckpointDiffState(
                threadID: threadID,
                turnID: turnID,
                title: cp?.label ?? turnID,
                diff: "diff --git a/internal/orchestrator/approval.go b/internal/orchestrator/approval.go\n+// checkpoint snapshot diff preview"
            )
            return
        }
        guard let client = daemonClient else { return }
        let cp = checkpoint(forTurn: turnID, threadID: threadID)
        Task {
            do {
                let res = try await client.checkpointDiff(
                    threadID: threadID,
                    checkpointID: cp?.id ?? "",
                    turnID: cp == nil ? turnID : ""
                )
                self.checkpointDiffState = CheckpointDiffState(
                    threadID: threadID,
                    turnID: turnID,
                    title: cp?.label ?? turnID,
                    diff: res.diff.isEmpty ? self.L("checkpoint.diff_empty") : res.diff
                )
            } catch {
                self.reportError(error)
            }
        }
    }

    func dismissCheckpointDiff() {
        checkpointDiffState = nil
    }

    func requestRestoreCheckpoint(threadID: String, turnID: String) {
        if let cp = checkpoint(forTurn: turnID, threadID: threadID) {
            pendingRestoreCheckpoint = cp
            return
        }
        guard let client = daemonClient, !isScreenshotMode else {
            pendingRestoreCheckpoint = TurnCheckpointInfo(
                id: "chk_demo_\(turnID)",
                threadID: threadID,
                turnID: turnID,
                ref: "",
                commitSHA: "",
                treeSHA: nil,
                parentSHA: nil,
                label: L("checkpoint.before_turn"),
                diffStat: nil,
                createdAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                restoredAtMs: nil
            )
            return
        }
        Task {
            do {
                let list = try await client.listCheckpoints(threadID: threadID)
                self.checkpointsByThread[threadID] = list
                if let cp = list.first(where: { $0.turnID == turnID }) {
                    self.pendingRestoreCheckpoint = cp
                }
            } catch {
                self.reportError(error)
            }
        }
    }

    func cancelRestoreCheckpoint() {
        pendingRestoreCheckpoint = nil
    }

    func confirmRestoreCheckpoint() {
        guard let cp = pendingRestoreCheckpoint else { return }
        pendingRestoreCheckpoint = nil
        let tid = cp.threadID.isEmpty ? activeThreadID : cp.threadID
        if isScreenshotMode {
            checkpointNotice = L("checkpoint.restored_notice")
            return
        }
        guard let client = daemonClient else { return }
        restoringCheckpointID = cp.id
        Task {
            defer { if self.restoringCheckpointID == cp.id { self.restoringCheckpointID = nil } }
            do {
                _ = try await client.restoreCheckpoint(threadID: tid, checkpointID: cp.id, turnID: cp.turnID)
                self.checkpointNotice = self.L("checkpoint.restored_notice")
                await self.refreshDiff(threadID: tid)
                await self.loadCheckpoints(threadID: tid)
                await self.reloadThreads()
            } catch {
                self.reportError(error)
            }
        }
    }

    func dismissCheckpointNotice() {
        checkpointNotice = nil
    }
}
