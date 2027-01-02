import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    // MARK: - Wave 2: Capabilities, Config, Context & Slash Completion

    func capabilities(for driver: CLIDriver) -> DriverCapabilities? {
        capabilitiesByDriver[driver.rawValue]
    }

    var activeCapabilities: DriverCapabilities? {
        guard let thread = activeThread else { return nil }
        return capabilities(for: thread.driver)
    }

    func effectiveModel(for thread: AgentThread) -> String {
        if !thread.model.isEmpty { return thread.model }
        return capabilities(for: thread.driver)?.defaultModel ?? ""
    }

    func selectedModelCapability(for thread: AgentThread) -> DriverModelCapability? {
        let modelID = effectiveModel(for: thread)
        return capabilities(for: thread.driver)?.models.first(where: { $0.id == modelID })
    }

    func supportsEffort(for thread: AgentThread) -> Bool {
        guard let caps = capabilities(for: thread.driver), !caps.effortLevels.isEmpty else { return false }
        if let model = selectedModelCapability(for: thread) {
            return model.supportsEffort
        }
        return false
    }

    func effectiveEffort(for thread: AgentThread) -> String {
        if !thread.reasoningEffort.isEmpty { return thread.reasoningEffort }
        if let model = selectedModelCapability(for: thread), model.supportsEffort {
            return model.defaultEffort.isEmpty ? (capabilities(for: thread.driver)?.defaultEffort ?? "") : model.defaultEffort
        }
        return ""
    }

    func effectivePermissionMode(for thread: AgentThread) -> String {
        if !thread.permissionMode.isEmpty { return thread.permissionMode }
        return capabilities(for: thread.driver)?.defaultPermissionMode ?? ""
    }

    func permissionModeLabel(_ mode: PermissionModeCapability, locale: String) -> String {
        let key = "permission_mode.\(mode.id)"
        let localized = L(key)
        if localized != key { return localized }
        return mode.label.isEmpty ? mode.id : mode.label
    }

    func contextState(for threadID: String) -> ContextUsageState? {
        contextByThread[threadID]
    }

    func isCompacting(threadID: String) -> Bool {
        compactingThreadIDs.contains(threadID)
    }

    func slashSuggestions(for thread: AgentThread) -> [SlashCommandCapability] {
        let draft = draftPrompt
        guard draft.hasPrefix("/") else { return [] }
        let remainder = draft.dropFirst()
        if remainder.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" }) {
            return []
        }
        let query = remainder.lowercased()
        let commands = capabilities(for: thread.driver)?.slashCommands ?? []
        func score(_ name: String) -> Int? {
            let bare = name.hasPrefix("/") ? String(name.dropFirst()).lowercased() : name.lowercased()
            if query.isEmpty { return 0 }
            if bare.hasPrefix(query) { return 1 }
            if bare.contains(query) { return 2 }
            var qi = query.startIndex
            for ch in bare {
                if qi < query.endIndex, ch == query[qi] {
                    qi = query.index(after: qi)
                }
            }
            return qi == query.endIndex ? 3 : nil
        }
        let ranked = commands.compactMap { cmd -> (Int, Int, SlashCommandCapability)? in
            guard let sc = score(cmd.name) else { return nil }
            return (sc, commands.firstIndex(where: { $0.name == cmd.name }) ?? 0, cmd)
        }.sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.1 < rhs.1
        }.map(\.2)
        return Array(ranked.prefix(12))
    }

    func applySlashCommand(_ command: SlashCommandCapability) {
        draftPrompt = command.name + " "
    }

    func activeThreadWorkspacePath() -> String {
        if let thread = activeThread {
            if let wt = thread.worktreePath, !wt.isEmpty { return wt }
            if !thread.workspacePath.isEmpty { return thread.workspacePath }
        }
        if let project = activeProject, !project.rootPath.isEmpty { return project.rootPath }
        return ""
    }

    func loadCapabilities(for driver: CLIDriver, workspacePath: String? = nil) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        let ws = workspacePath ?? activeThreadWorkspacePath()
        do {
            let caps = try await client.driverCapabilities(driverID: driver.rawValue, workspacePath: ws)
            capabilitiesByDriver[driver.rawValue] = caps
        } catch {
            if Diagnostics.isEnabled {
                Diagnostics.recordEvent(
                    layer: "macos.ui",
                    op: "driver.capabilities_error",
                    traceID: nil,
                    errCode: (error as? IPCError)?.errorCode,
                    extra: ["driver_id": driver.rawValue]
                )
            }
        }
    }

    func reloadCapabilitiesForActiveWorkspace() async {
        guard !isScreenshotMode else { return }
        let ws = activeThreadWorkspacePath()
        for driver in CLIDriver.allCases {
            await loadCapabilities(for: driver, workspacePath: ws)
        }
    }

    func persistConfig(threadID: String, model: String, effort: String, mode: String) {
        guard !isScreenshotMode, let client = daemonClient else { return }
        configSavingThreadIDs.insert(threadID)
        let previous = pendingConfigTask
        let task = Task { @MainActor [weak self] in
            await previous?.value
            do {
                let updated = try await client.updateThreadConfig(
                    threadID: threadID,
                    model: model,
                    reasoningEffort: effort,
                    permissionMode: mode
                )
                guard let self else { return }
                if let idx = self.threads.firstIndex(where: { $0.id == threadID }) {
                    self.threads[idx].model = (updated.model?.isEmpty == false) ? updated.model! : ""
                    self.threads[idx].reasoningEffort = (updated.reasoningEffort?.isEmpty == false) ? updated.reasoningEffort! : ""
                    self.threads[idx].permissionMode = (updated.permissionMode?.isEmpty == false) ? updated.permissionMode! : ""
                }
            } catch {
                if let self {
                    self.reportError(error)
                    await self.reloadThreads()
                }
            }
            self?.configSavingThreadIDs.remove(threadID)
        }
        pendingConfigTask = task
    }

    func setActiveThreadModel(_ modelID: String) {
        guard let idx = threads.firstIndex(where: { $0.id == activeThreadID }) else { return }
        let thread = threads[idx]
        let caps = capabilities(for: thread.driver)
        let selected = caps?.models.first(where: { $0.id == modelID })
        let newModel = (modelID == caps?.defaultModel) ? (modelID) : modelID
        var newEffort = thread.reasoningEffort
        if let selected {
            if !selected.supportsEffort {
                newEffort = ""
            } else if newEffort.isEmpty {
                newEffort = ""
            } else if let levels = caps?.effortLevels, !levels.contains(newEffort) {
                newEffort = ""
            }
        }
        threads[idx].model = newModel
        threads[idx].reasoningEffort = newEffort
        persistConfig(threadID: thread.id, model: newModel, effort: newEffort, mode: thread.permissionMode)
    }

    func setActiveThreadEffort(_ effort: String) {
        guard let idx = threads.firstIndex(where: { $0.id == activeThreadID }) else { return }
        threads[idx].reasoningEffort = effort
        let t = threads[idx]
        persistConfig(threadID: t.id, model: t.model, effort: effort, mode: t.permissionMode)
    }

    func setActiveThreadPermissionMode(_ mode: String) {
        guard let idx = threads.firstIndex(where: { $0.id == activeThreadID }) else { return }
        threads[idx].permissionMode = mode
        let t = threads[idx]
        persistConfig(threadID: t.id, model: t.model, effort: t.reasoningEffort, mode: mode)
    }

    func compactActiveThread(focusNote: String = "") {
        guard let thread = activeThread else { return }
        let tid = thread.id
        let note = focusNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let caps = capabilities(for: thread.driver)
        let window = modelContextWindow(for: thread) ?? caps?.contextWindow ?? 200000
        let threshold = caps?.compactionThreshold ?? 0.85
        if isScreenshotMode {
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let after = max(1200, (contextByThread[tid]?.usedTokens ?? 0) / 12)
            let summary = "# Compacted Conversation Summary\n\n## Original Goal\n" + thread.title + "\n\n## Focus for Continuation\n" + (note.isEmpty ? "Continue current task" : note)
            let result = CompactThreadResult(
                threadID: tid,
                method: thread.driver == .claude ? "native" : "core_summary",
                summary: summary,
                focusNote: note,
                previousSession: nil,
                tokensBefore: contextByThread[tid]?.usedTokens ?? 0,
                tokensAfter: after,
                contextPercent: round((Double(after) / Double(max(window, 1))) * 1000) / 10,
                compactedAtMs: nowMs
            )
            applyCompactionResult(result, threadID: tid, window: window, threshold: threshold)
            return
        }
        guard let client = daemonClient else { reportError(IPCError.eof); return }
        compactingThreadIDs.insert(tid)
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pendingConfigTask?.value
            do {
                let result = try await client.compactThread(threadID: tid, focusNote: note)
                self.applyCompactionResult(result, threadID: tid, window: window, threshold: threshold)
            } catch {
                self.reportError(error)
            }
            self.compactingThreadIDs.remove(tid)
        }
    }

    func modelContextWindow(for thread: AgentThread) -> Int? {
        if let model = selectedModelCapability(for: thread), model.contextWindow > 0 {
            return model.contextWindow
        }
        return capabilities(for: thread.driver)?.contextWindow
    }

    func applyCompactionResult(_ result: CompactThreadResult, threadID: String, window: Int, threshold: Double) {
        let w = window > 0 ? window : (contextByThread[threadID]?.window ?? 200000)
        contextByThread[threadID] = ContextUsageState(
            usedTokens: result.tokensAfter,
            window: w,
            percent: result.contextPercent,
            threshold: threshold,
            compacted: true,
            needsCompaction: false
        )
        let key = "compacted_\(result.compactedAtMs)"
        if !compactedCardKeys.contains(key), result.compactedAtMs > 0 {
            compactedCardKeys.insert(key)
            let info = CompactionCardInfo(
                method: result.method,
                focusNote: result.focusNote ?? "",
                previousSession: result.previousSession ?? "",
                tokensBefore: result.tokensBefore,
                tokensAfter: result.tokensAfter,
                contextPercent: result.contextPercent,
                automatic: false,
                compactedAtMs: result.compactedAtMs,
                summary: result.summary
            )
            var list = messagesByThread[threadID] ?? []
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
                messagesByThread[threadID] = list
            }
        }
    }
}
