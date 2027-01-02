import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    // MARK: - Approvals

    func simulateApproval() {
        let iso = ISO8601DateFormatter()
        let tid = activeThread?.id ?? (isScreenshotMode ? "thr_01_auth" : (threads.first?.id ?? ""))
        if let client = daemonClient, !isScreenshotMode {
            Task {
                do {
                    let reg = try await client.registerApproval(
                        threadID: tid,
                        turnID: "trn_sim",
                        toolName: "shell_exec",
                        targetPath: "internal/cli/daemon.go",
                        command: "git push --force-with-lease origin wt/auth-refactor",
                        riskLevel: "high",
                        ttlSeconds: 45
                    )
                    if let idx = self.approvals.firstIndex(where: { $0.id == reg.id }) {
                        self.approvals[idx] = reg
                    } else {
                        self.approvals.insert(reg, at: 0)
                    }
                    try? await self.notifier.notifyApprovalArrival(reg, localeIdentifier: self.effectiveLocale)
                } catch {
                    self.reportError(error)
                }
            }
        } else {
            let rec = ApprovalRecord(
                id: "apr_\(UUID().uuidString.prefix(8).lowercased())",
                threadID: tid,
                turnID: "trn_sim",
                toolName: "shell_exec",
                targetPath: "internal/cli/daemon.go",
                command: "git push --force-with-lease origin wt/auth-refactor",
                riskLevel: "high",
                decision: "pending",
                actor: nil,
                reason: nil,
                createdAt: iso.string(from: Date()),
                expiresAt: iso.string(from: Date().addingTimeInterval(45))
            )
            approvals.insert(rec, at: 0)
        }
    }

    func resolveApproval(_ record: ApprovalRecord, allow: Bool) {
        Task {
            if let client = daemonClient, !isScreenshotMode, !record.id.hasPrefix("apr_demo_") {
                do {
                    let resolved: ApprovalRecord
                    if allow && touchIDForHighRisk && record.riskLevel.lowercased() == "high" {
                        resolved = try await gateCoordinator.resolveWithGuard(
                            client: client,
                            record: record,
                            allow: allow,
                            reason: allow ? "approved in macos native app" : "denied in macos native app",
                            localeIdentifier: effectiveLocale
                        )
                    } else {
                        resolved = try await client.resolveApproval(
                            approvalID: record.id,
                            allow: allow,
                            actor: "macos-native",
                            reason: allow ? "approved" : "denied"
                        )
                    }
                    applyResolvedApproval(resolved)
                } catch {
                    reportError(error)
                }
            } else {
                let updated = ApprovalRecord(
                    id: record.id,
                    threadID: record.threadID,
                    turnID: record.turnID,
                    toolName: record.toolName,
                    targetPath: record.targetPath,
                    command: record.command,
                    riskLevel: record.riskLevel,
                    decision: allow ? "approved" : "denied",
                    actor: "macos-native",
                    reason: nil,
                    createdAt: record.createdAt,
                    expiresAt: record.expiresAt
                )
                applyResolvedApproval(updated)
            }
        }
    }

    func normalizedResolvedDecision(state: String?, decision: String?) -> String {
        let raw = (state?.isEmpty == false ? state : decision) ?? ""
        switch raw {
        case "approved": return "approved"
        case "expired": return "denied_timeout"
        case "denied": return "denied_by_user"
        case "denied_by_user", "denied_timeout", "cancelled_by_user": return raw
        default: return raw.isEmpty ? "denied_by_user" : raw
        }
    }

    func rebuildApproval(_ old: ApprovalRecord, decision: String?, actor: String?, reason: String?) -> ApprovalRecord {
        ApprovalRecord(
            id: old.id,
            threadID: old.threadID,
            turnID: old.turnID,
            toolName: old.toolName,
            targetPath: old.targetPath,
            command: old.command,
            riskLevel: old.riskLevel,
            decision: decision ?? old.decision,
            actor: actor ?? old.actor,
            reason: reason ?? old.reason,
            createdAt: old.createdAt,
            expiresAt: old.expiresAt
        )
    }

    func applyResolvedApproval(_ resolved: ApprovalRecord) {
        let normalized = rebuildApproval(
            resolved,
            decision: normalizedResolvedDecision(state: nil, decision: resolved.decision),
            actor: resolved.actor,
            reason: resolved.reason
        )
        if let idx = approvals.firstIndex(where: { $0.id == normalized.id }) {
            approvals[idx] = normalized
        } else {
            approvals.append(normalized)
        }
        if let tIdx = threads.firstIndex(where: { $0.id == normalized.threadID }),
           threads[tIdx].status == .approvalPending
        {
            threads[tIdx].status = normalized.decision == "approved" ? .running : .idle
        }
        if !isScreenshotMode, let tid = activeThread?.id, tid == normalized.threadID {
            Task { await refreshDiff(threadID: tid) }
        }
    }

    func applyResolvedApprovalFields(id: String, state: String?, decision: String?, actor: String?, reason: String?) {
        guard let idx = approvals.firstIndex(where: { $0.id == id }) else {
            if !isScreenshotMode {
                Task { await refreshApprovals() }
            }
            return
        }
        let updated = rebuildApproval(
            approvals[idx],
            decision: normalizedResolvedDecision(state: state, decision: decision),
            actor: actor,
            reason: reason
        )
        applyResolvedApproval(updated)
    }

    func remainingTTLSeconds(for record: ApprovalRecord) -> Int {
        guard let expStr = record.expiresAt else { return 0 }
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        let expDate = isoFrac.date(from: expStr) ?? isoPlain.date(from: expStr)
        guard let expDate else { return 0 }
        return max(0, Int(ceil(expDate.timeIntervalSince(nowTick))))
    }

    // MARK: - Threads & Turns

    func createThread(title: String, driver: CLIDriver, worktreeEnabled: Bool, branch: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let branchTrimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)

        if isScreenshotMode {
            let tid = "thr_\(UUID().uuidString.prefix(8).lowercased())"
            let wtBranch = worktreeEnabled ? (branchTrimmed.isEmpty ? "wt/\(tid)" : branchTrimmed) : nil
            let thread = AgentThread(
                id: tid,
                projectID: activeProjectID,
                title: trimmed,
                driver: driver,
                status: .idle,
                worktreeEnabled: worktreeEnabled,
                worktreeBranch: wtBranch,
                enforcedByOneAgent: driver.enforcedByOneAgent
            )
            threads.insert(thread, at: 0)
            messagesByThread[tid] = [
                ConversationMessage(
                    id: "msg_\(UUID().uuidString.prefix(6))",
                    role: .system,
                    text: "driver=\(driver.rawValue)\(wtBranch.map { " · worktree=\($0)" } ?? "")",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString()
                ),
            ]
            activeThreadID = tid
            showNewThreadSheet = false
            return
        }

        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        let projectID = activeProjectID
        Task {
            do {
                let info = try await client.createThread(
                    projectID: projectID,
                    title: trimmed,
                    driverID: driver.rawValue,
                    worktreeEnabled: worktreeEnabled,
                    branch: branchTrimmed
                )
                let thread = AgentThread(info: info, fallbackProjectID: projectID)
                if let idx = self.threads.firstIndex(where: { $0.id == thread.id }) {
                    self.threads[idx] = thread
                } else {
                    self.threads.insert(thread, at: 0)
                }
                self.activeProjectID = thread.projectID
                self.activeThreadID = thread.id
                self.showNewThreadSheet = false
                self.messagesByThread[thread.id] = []
                await self.refreshDiff(threadID: thread.id)
            } catch {
                self.reportError(error)
            }
        }
    }
}
