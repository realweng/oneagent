import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    // MARK: - Server Push Event Handling

    private struct TurnStartedPayload: Decodable, Sendable {
        let turnID: String?
        let threadID: String?
        let driverID: String?
        let state: String?
        let model: String?
        let reasoningEffort: String?
        let permissionMode: String?

        enum CodingKeys: String, CodingKey {
            case turnID = "turn_id"
            case threadID = "thread_id"
            case driverID = "driver_id"
            case state
            case model
            case reasoningEffort = "reasoning_effort"
            case permissionMode = "permission_mode"
        }
    }

    private struct TurnDeltaPayload: Decodable, Sendable {
        let threadID: String?
        let turnID: String?
        let text: String?
        let thought: Bool?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case turnID = "turn_id"
            case text
            case thought
        }
    }

    private struct ToolUpdatePayload: Decodable, Sendable {
        let threadID: String?
        let turnID: String?
        let toolCallID: String?
        let title: String?
        let kind: String?
        let status: String?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case turnID = "turn_id"
            case toolCallID = "tool_call_id"
            case title
            case kind
            case status
        }
    }

    private struct TurnCompletedPayload: Decodable, Sendable {
        let turnID: String?
        let threadID: String?
        let state: String?
        let stopReason: String?
        let errorCode: String?
        let error: String?
        let model: String?
        let reasoningEffort: String?
        let permissionMode: String?
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheReadInputTokens: Int?
        let cacheCreationInputTokens: Int?
        let contextUsedTokens: Int?
        let contextWindow: Int?
        let contextPercent: Double?
        let cacheHitPercent: Double?
        let ttftMs: Int64?
        let genTPS: Double?
        let e2eTPS: Double?
        let totalDurationMs: Int64?
        let approx: Bool?
        let suggestedHandoffDrivers: [String]?

        enum CodingKeys: String, CodingKey {
            case turnID = "turn_id"
            case threadID = "thread_id"
            case state
            case stopReason = "stop_reason"
            case errorCode = "error_code"
            case error
            case model
            case reasoningEffort = "reasoning_effort"
            case permissionMode = "permission_mode"
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
            case contextUsedTokens = "context_used_tokens"
            case contextWindow = "context_window"
            case contextPercent = "context_percent"
            case cacheHitPercent = "cache_hit_percent"
            case ttftMs = "ttft_ms"
            case genTPS = "gen_tps"
            case e2eTPS = "e2e_tps"
            case totalDurationMs = "total_duration_ms"
            case approx
            case suggestedHandoffDrivers = "suggested_handoff_drivers"
        }
    }

    struct DriverHandoffPayload: Decodable, Sendable {
        let threadID: String?
        let segmentID: String?
        let fromDriverID: String?
        let toDriverID: String?
        let capsule: HandoffCapsuleInfo?
        let capsuleBytes: Int?
        let breakpoint: String?
        let createdAtMs: Int64?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case segmentID = "segment_id"
            case fromDriverID = "from_driver_id"
            case toDriverID = "to_driver_id"
            case capsule
            case capsuleBytes = "capsule_bytes"
            case breakpoint
            case createdAtMs = "created_at_ms"
        }
    }

    private struct SubagentSpawnedPayload: Decodable, Sendable {
        let parentThreadID: String?
        let threadID: String?
        let subagent: SubagentInfo?
        let turnID: String?

        enum CodingKeys: String, CodingKey {
            case parentThreadID = "parent_thread_id"
            case threadID = "thread_id"
            case subagent
            case turnID = "turn_id"
        }
    }

    private struct ContextUsagePayload: Decodable, Sendable {
        let threadID: String?
        let turnID: String?
        let driverID: String?
        let model: String?
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheReadInputTokens: Int?
        let cacheCreationInputTokens: Int?
        let contextUsedTokens: Int?
        let contextWindow: Int?
        let contextPercent: Double?
        let cacheHitPercent: Double?
        let ttftMs: Int64?
        let genTPS: Double?
        let e2eTPS: Double?
        let totalDurationMs: Int64?
        let approx: Bool?
        let compactionThreshold: Double?
        let needsCompaction: Bool?
        let compacted: Bool?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case turnID = "turn_id"
            case driverID = "driver_id"
            case model
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
            case contextUsedTokens = "context_used_tokens"
            case contextWindow = "context_window"
            case contextPercent = "context_percent"
            case cacheHitPercent = "cache_hit_percent"
            case ttftMs = "ttft_ms"
            case genTPS = "gen_tps"
            case e2eTPS = "e2e_tps"
            case totalDurationMs = "total_duration_ms"
            case approx
            case compactionThreshold = "compaction_threshold"
            case needsCompaction = "needs_compaction"
            case compacted
        }

        var messageMetrics: MessageMetrics {
            MessageMetrics(
                inputTokens: inputTokens ?? 0,
                outputTokens: outputTokens ?? 0,
                cacheReadTokens: cacheReadInputTokens ?? 0,
                cacheCreationTokens: cacheCreationInputTokens ?? 0,
                contextUsedTokens: contextUsedTokens ?? 0,
                contextWindow: contextWindow ?? 0,
                contextPercent: contextPercent ?? 0,
                cacheHitPercent: cacheHitPercent ?? 0,
                ttftMs: ttftMs ?? 0,
                genTPS: genTPS ?? 0,
                e2eTPS: e2eTPS ?? 0,
                totalDurationMs: totalDurationMs ?? 0,
                approx: approx ?? false
            )
        }
    }

    private struct ContextCompactedPayload: Decodable, Sendable {
        let threadID: String?
        let compactedAtMs: Int64?
        let method: String?
        let focusNote: String?
        let summary: String?
        let previousSessionID: String?
        let tokensBefore: Int?
        let tokensAfter: Int?
        let contextPercent: Double?
        let contextWindow: Int?
        let automatic: Bool?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case compactedAtMs = "compacted_at_ms"
            case method
            case focusNote = "focus_note"
            case summary
            case previousSessionID = "previous_session_id"
            case tokensBefore = "tokens_before"
            case tokensAfter = "tokens_after"
            case contextPercent = "context_percent"
            case contextWindow = "context_window"
            case automatic
        }
    }

    private struct UserMessagePayload: Decodable, Sendable {
        let threadID: String?
        let turnID: String?
        let text: String?
        let role: String?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case turnID = "turn_id"
            case text
            case role
        }
    }

    private struct ApprovalResolvedPayload: Decodable, Sendable {
        let approvalID: String?
        let id: String?
        let state: String?
        let decision: String?
        let actor: String?
        let reason: String?

        enum CodingKeys: String, CodingKey {
            case approvalID = "approval_id"
            case id
            case state
            case decision
            case actor
            case reason
        }
    }

    func applyEvent(_ ev: DaemonEvent, live: Bool) {
        guard !isScreenshotMode else { return }
        if let seq = ev.seq, seq > 0, let tid = ev.threadID, !tid.isEmpty {
            if let last = lastAppliedSeq[tid], seq <= last {
                return
            }
            lastAppliedSeq[tid] = seq
        }
        switch ev.event {
        case "user_message":
            guard let d = ev.decodeData(UserMessagePayload.self), let text = d.text, !text.isEmpty else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            let msgID = "user_\(d.turnID ?? UUID().uuidString)"
            var list = messagesByThread[tid] ?? []
            if let localID = pendingLocalUserMessageIDs[tid] {
                list.removeAll { $0.id == localID }
                pendingLocalUserMessageIDs.removeValue(forKey: tid)
            }
            if !list.contains(where: { $0.id == msgID }) {
                list.append(
                    ConversationMessage(
                        id: msgID,
                        role: .user,
                        text: text,
                        toolSteps: [],
                        codeFilename: nil,
                        codeLanguage: nil,
                        codeBody: nil,
                        timestamp: currentTimeString()
                    )
                )
            }
            messagesByThread[tid] = list

        case "turn.started":
            guard let d = ev.decodeData(TurnStartedPayload.self) else { return }
            guard live else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            if let turnID = d.turnID { activeTurnIDs[tid] = turnID }
            if let idx = threads.firstIndex(where: { $0.id == tid }) {
                threads[idx].status = .running
                if let model = d.model, !model.isEmpty { threads[idx].model = model }
                if let effort = d.reasoningEffort, !effort.isEmpty { threads[idx].reasoningEffort = effort }
                if let mode = d.permissionMode, !mode.isEmpty { threads[idx].permissionMode = mode }
            }

        case "context.usage":
            guard let d = ev.decodeData(ContextUsagePayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            applyContextUsage(d, threadID: tid)
            if let turnID = d.turnID, !turnID.isEmpty {
                attachMetrics(d.messageMetrics, threadID: tid, turnID: turnID, live: live, preferExistingFinal: true)
            }

        case "context.compacted":
            guard let d = ev.decodeData(ContextCompactedPayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            applyContextCompacted(d, threadID: tid)

        case "turn.delta":
            guard let d = ev.decodeData(TurnDeltaPayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            let turnID = d.turnID ?? activeTurnIDs[tid] ?? "turn"
            appendDelta(threadID: tid, turnID: turnID, text: d.text ?? "", thought: d.thought ?? false, traceID: ev.traceID, live: live)

        case "tool.update":
            guard let d = ev.decodeData(ToolUpdatePayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            let turnID = d.turnID ?? activeTurnIDs[tid] ?? "turn"
            applyToolUpdate(
                threadID: tid,
                turnID: turnID,
                toolCallID: d.toolCallID ?? UUID().uuidString,
                title: d.title ?? "",
                kind: d.kind ?? "",
                status: d.status ?? ""
            )
            if live {
                Task { await refreshDiff(threadID: tid) }
            }

        case "approval.created":
            // approval.list is authoritative on connect/reconnect; never resurrect historical
            // approval gates from NDJSON replay.
            guard live else { return }
            guard let rec = ev.decodeData(ApprovalRecord.self) else { return }
            if let idx = approvals.firstIndex(where: { $0.id == rec.id }) {
                approvals[idx] = rec
            } else {
                approvals.insert(rec, at: 0)
            }
            if let tIdx = threads.firstIndex(where: { $0.id == rec.threadID }) {
                threads[tIdx].status = .approvalPending
            }
            let locale = effectiveLocale
            Task { try? await notifier.notifyApprovalArrival(rec, localeIdentifier: locale) }

        case "approval.resolved":
            guard live else { return }
            if let rec = ev.decodeData(ApprovalRecord.self) {
                applyResolvedApproval(rec)
            } else if let p = ev.decodeData(ApprovalResolvedPayload.self) {
                let id = p.approvalID ?? p.id ?? ""
                guard !id.isEmpty else { return }
                applyResolvedApprovalFields(
                    id: id,
                    state: p.state,
                    decision: p.decision,
                    actor: p.actor,
                    reason: p.reason
                )
            }

        case "turn.completed", "turn.failed":
            guard let d = ev.decodeData(TurnCompletedPayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            if live, let activeTurn = activeTurnIDs[tid], let completedTurn = d.turnID, !completedTurn.isEmpty, activeTurn != completedTurn {
                return
            }
            let hasMetrics = (d.inputTokens ?? 0) > 0 || (d.outputTokens ?? 0) > 0 || (d.genTPS ?? 0) > 0 || (d.contextUsedTokens ?? 0) > 0
            if hasMetrics, let turnID = d.turnID, !turnID.isEmpty {
                let metrics = MessageMetrics(
                    inputTokens: d.inputTokens ?? 0,
                    outputTokens: d.outputTokens ?? 0,
                    cacheReadTokens: d.cacheReadInputTokens ?? 0,
                    cacheCreationTokens: d.cacheCreationInputTokens ?? 0,
                    contextUsedTokens: d.contextUsedTokens ?? 0,
                    contextWindow: d.contextWindow ?? 0,
                    contextPercent: d.contextPercent ?? 0,
                    cacheHitPercent: d.cacheHitPercent ?? 0,
                    ttftMs: d.ttftMs ?? 0,
                    genTPS: d.genTPS ?? 0,
                    e2eTPS: d.e2eTPS ?? 0,
                    totalDurationMs: d.totalDurationMs ?? 0,
                    approx: d.approx ?? false
                )
                attachMetrics(metrics, threadID: tid, turnID: turnID, live: live, preferExistingFinal: false)
                if (d.contextWindow ?? 0) > 0 {
                    let threshold = contextByThread[tid]?.threshold ?? (capabilities(for: threads.first(where: { $0.id == tid })?.driver ?? .claude)?.compactionThreshold ?? 0.85)
                    let pct = d.contextPercent ?? 0
                    contextByThread[tid] = ContextUsageState(
                        usedTokens: d.contextUsedTokens ?? 0,
                        window: d.contextWindow ?? 200000,
                        percent: pct,
                        threshold: threshold,
                        compacted: false,
                        needsCompaction: pct >= threshold * 100
                    )
                }
            }
            guard live else { return }
            if let completedTurn = d.turnID, !completedTurn.isEmpty {
                completedTurnIDs.insert(completedTurn)
            }
            activeTurnIDs.removeValue(forKey: tid)
            if let idx = threads.firstIndex(where: { $0.id == tid }) {
                threads[idx].status = d.state == "completed" ? .completed : .idle
            }
            let isLimitFailure = d.state == "failed_limit_exceeded" || d.errorCode == "ERR_DRIVER_QUOTA_EXHAUSTED" || d.errorCode == "ERR_DRIVER_RATE_LIMITED"
            if isLimitFailure {
                let code = d.errorCode ?? "ERR_DRIVER_QUOTA_EXHAUSTED"
                if live {
                    quotaHandoff = QuotaHandoffState(
                        threadID: tid,
                        errorCode: code,
                        message: d.error ?? d.state ?? "",
                        suggestedDrivers: d.suggestedHandoffDrivers ?? []
                    )
                    errorBanner = nil
                }
            } else if let state = d.state, state != "completed", state != "cancelled_by_user" {
                let code = d.errorCode ?? "ERR_TURN"
                let msg = d.error ?? state
                errorBanner = "\(code): \(msg)"
            }
            if live, let current = quotaHandoff, current.threadID == tid, d.state == "completed" {
                quotaHandoff = nil
            }
            Task { await refreshDiff(threadID: tid) }
            Task { await refreshApprovals() }
            let childParentID = threads.first(where: { $0.id == tid })?.parentThreadID ?? ""
            Task {
                if !childParentID.isEmpty {
                    await self.loadSubagents(parentThreadID: childParentID)
                } else {
                    await self.loadSubagents(parentThreadID: tid)
                }
                await self.loadCheckpoints(threadID: tid)
            }

        case "driver.handoff":
            guard let d = ev.decodeData(DriverHandoffPayload.self) else { return }
            let tid = d.threadID ?? ev.threadID ?? ""
            guard !tid.isEmpty else { return }
            applyHandoffPayload(d, threadID: tid, live: live)

        case "subagent.spawned":
            guard let d = ev.decodeData(SubagentSpawnedPayload.self) else { return }
            let pid = d.parentThreadID ?? ev.threadID ?? ""
            guard !pid.isEmpty else { return }
            if let info = d.subagent {
                upsertSubagent(info, parentID: pid)
            }
            if live {
                Task { await reloadThreads() }
            }

        case "checkpoint.updated":
            guard live, let tid = ev.threadID, !tid.isEmpty else { return }
            Task { await loadCheckpoints(threadID: tid) }

        case "thread.updated":
            if let info = ev.decodeData(ThreadInfo.self), let idx = threads.firstIndex(where: { $0.id == info.id }) {
                if let model = info.model { threads[idx].model = model }
                if let effort = info.reasoningEffort { threads[idx].reasoningEffort = effort }
                if let mode = info.permissionMode { threads[idx].permissionMode = mode }
                if let driver = CLIDriver(rawValue: info.driverID) { threads[idx].driver = driver }
                threads[idx].parentThreadID = info.parentThreadID ?? threads[idx].parentThreadID
                if let role = info.role, !role.isEmpty { threads[idx].role = role }
                if let isolation = info.isolationMode { threads[idx].isolationMode = isolation }
            }
            if live {
                Task { await reloadThreads() }
            }

        default:
            break
        }
    }

    func applyHandoffPayload(_ d: DriverHandoffPayload, threadID tid: String, live: Bool) {
        let segmentID = d.segmentID ?? UUID().uuidString
        let fromDriver = d.fromDriverID ?? d.capsule?.fromDriverID ?? ""
        let toDriver = d.toDriverID ?? d.capsule?.toDriverID ?? ""
        let capsule = d.capsule
        let info = HandoffCardInfo(
            segmentID: segmentID,
            fromDriver: fromDriver,
            toDriver: toDriver,
            originalGoal: capsule?.originalGoal ?? "",
            decisions: capsule?.recentDecisions ?? [],
            gitStatus: capsule?.worktree.gitStatus ?? [],
            gitDiffStat: capsule?.worktree.gitDiffStat ?? "",
            comments: capsule?.unresolvedComments ?? [],
            breakpoint: d.breakpoint ?? capsule?.breakpointRequest ?? "",
            capsuleBytes: d.capsuleBytes ?? 0,
            createdAtMs: d.createdAtMs ?? capsule?.generatedAtMs ?? 0
        )
        let msgID = "handoff_\(segmentID)"
        var list = messagesByThread[tid] ?? []
        if !list.contains(where: { $0.id == msgID }) {
            list.append(
                ConversationMessage(
                    id: msgID,
                    role: .handoff,
                    text: "",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString(),
                    handoff: info
                )
            )
            messagesByThread[tid] = list
        }
        if let idx = threads.firstIndex(where: { $0.id == tid }) {
            if let driver = CLIDriver(rawValue: toDriver) { threads[idx].driver = driver }
            threads[idx].model = ""
            threads[idx].reasoningEffort = ""
            threads[idx].permissionMode = ""
            if live { threads[idx].status = .idle }
        }
        if let idx = threads.firstIndex(where: { $0.id == tid }), live {
            _ = idx
            Task { await reloadCapabilitiesForActiveWorkspace() }
        }
    }

    func upsertSubagent(_ info: SubagentInfo, parentID: String) {
        var list = subagentsByParent[parentID] ?? []
        if let idx = list.firstIndex(where: { $0.threadID == info.threadID }) {
            list[idx] = info
        } else {
            list.append(info)
        }
        subagentsByParent[parentID] = list
    }

    private func applyContextUsage(_ d: ContextUsagePayload, threadID tid: String) {
        let approx = d.approx ?? false
        if approx { return }
        let window = d.contextWindow ?? 0
        guard window > 0 || (d.compacted ?? false) else { return }
        let existing = contextByThread[tid]
        let threshold = d.compactionThreshold ?? existing?.threshold ?? 0.85
        let used = d.contextUsedTokens ?? 0
        let pct = d.contextPercent ?? (window > 0 ? (Double(used) / Double(window)) * 100.0 : 0)
        contextByThread[tid] = ContextUsageState(
            usedTokens: used,
            window: window > 0 ? window : (existing?.window ?? 200000),
            percent: pct,
            threshold: threshold,
            compacted: d.compacted ?? false,
            needsCompaction: d.needsCompaction ?? (pct >= threshold * 100.0)
        )
    }

    private func applyContextCompacted(_ d: ContextCompactedPayload, threadID tid: String) {
        let compactedAt = d.compactedAtMs ?? 0
        let key = "compacted_\(compactedAt)"
        let method = d.method ?? "core_summary"
        let before = d.tokensBefore ?? 0
        let after = d.tokensAfter ?? 0
        let pct = d.contextPercent ?? 0
        let window = d.contextWindow ?? (contextByThread[tid]?.window ?? 200000)
        let existing = contextByThread[tid]
        contextByThread[tid] = ContextUsageState(
            usedTokens: after,
            window: window,
            percent: pct,
            threshold: existing?.threshold ?? 0.85,
            compacted: true,
            needsCompaction: false
        )
        if compactedAt > 0, !compactedCardKeys.contains(key) {
            compactedCardKeys.insert(key)
            let info = CompactionCardInfo(
                method: method,
                focusNote: d.focusNote ?? "",
                previousSession: d.previousSessionID ?? "",
                tokensBefore: before,
                tokensAfter: after,
                contextPercent: pct,
                automatic: d.automatic ?? false,
                compactedAtMs: compactedAt,
                summary: d.summary ?? ""
            )
            var list = messagesByThread[tid] ?? []
            if !list.contains(where: { $0.id == key }) {
                list.append(
                    ConversationMessage(
                        id: key,
                        role: .compaction,
                        text: "",
                        toolSteps: [],
                        codeFilename: nil,
                        codeLanguage: nil,
                        codeBody: nil,
                        timestamp: currentTimeString(),
                        compaction: info
                    )
                )
                messagesByThread[tid] = list
            }
        }
    }

    func attachMetrics(_ metrics: MessageMetrics, threadID: String, turnID: String, live: Bool, preferExistingFinal: Bool) {
        let msgID = "stream_\(turnID)"
        var list = messagesByThread[threadID] ?? []
        if let idx = list.firstIndex(where: { $0.id == msgID }) {
            if preferExistingFinal, let existing = list[idx].metrics, !existing.approx, metrics.approx {
                return
            }
            var merged = metrics
            if metrics.approx, let existing = list[idx].metrics {
                merged.inputTokens = existing.inputTokens
                merged.cacheReadTokens = existing.cacheReadTokens
                merged.cacheCreationTokens = existing.cacheCreationTokens
                merged.contextUsedTokens = existing.contextUsedTokens
                merged.contextWindow = existing.contextWindow
                merged.contextPercent = existing.contextPercent
                merged.cacheHitPercent = existing.cacheHitPercent
                merged.totalDurationMs = existing.totalDurationMs
            }
            list[idx].metrics = merged
            messagesByThread[threadID] = list
        } else if !metrics.approx && (metrics.outputTokens > 0 || metrics.genTPS > 0) {
            list.append(
                ConversationMessage(
                    id: msgID,
                    role: .assistant,
                    text: "",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString(),
                    metrics: metrics
                )
            )
            messagesByThread[threadID] = list
        }
        _ = live
    }

    func appendDelta(threadID: String, turnID: String, text: String, thought: Bool, traceID: String?, live: Bool) {
        let msgID = "stream_\(turnID)"
        var list = messagesByThread[threadID] ?? []
        if let idx = list.firstIndex(where: { $0.id == msgID }) {
            if thought {
                let stepID = "thought_\(turnID)"
                if let sIdx = list[idx].toolSteps.firstIndex(where: { $0.id == stepID }) {
                    let old = list[idx].toolSteps[sIdx]
                    list[idx].toolSteps[sIdx] = ToolStepItem(id: stepID, name: old.name, detail: old.detail + text, durationMs: old.durationMs)
                } else {
                    list[idx].toolSteps.append(ToolStepItem(id: stepID, name: "thinking", detail: text, durationMs: 0))
                }
            } else {
                list[idx].text += text
            }
        } else {
            let message = ConversationMessage(
                id: msgID,
                role: .assistant,
                text: thought ? "" : text,
                toolSteps: thought ? [ToolStepItem(id: "thought_\(turnID)", name: "thinking", detail: text, durationMs: 0)] : [],
                codeFilename: nil,
                codeLanguage: nil,
                codeBody: nil,
                timestamp: currentTimeString()
            )
            list.append(message)
        }
        messagesByThread[threadID] = list
        if live, let idx = threads.firstIndex(where: { $0.id == threadID }), threads[idx].status != .approvalPending {
            threads[idx].status = .running
        }
        _ = traceID
    }

    func applyToolUpdate(threadID: String, turnID: String, toolCallID: String, title: String, kind: String, status: String) {
        let msgID = "stream_\(turnID)"
        var list = messagesByThread[threadID] ?? []
        if !list.contains(where: { $0.id == msgID }) {
            list.append(
                ConversationMessage(
                    id: msgID,
                    role: .assistant,
                    text: "",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString()
                )
            )
        }
        guard let idx = list.firstIndex(where: { $0.id == msgID }) else { return }
        let stepID = "tool_\(toolCallID)"
        let detail = status.isEmpty ? kind : status
        let name = title.isEmpty ? (kind.isEmpty ? "tool" : kind) : title
        if let sIdx = list[idx].toolSteps.firstIndex(where: { $0.id == stepID }) {
            let old = list[idx].toolSteps[sIdx]
            list[idx].toolSteps[sIdx] = ToolStepItem(id: stepID, name: name, detail: detail, durationMs: old.durationMs)
        } else {
            list[idx].toolSteps.append(ToolStepItem(id: stepID, name: name, detail: detail, durationMs: 0))
        }
        messagesByThread[threadID] = list
    }
}
