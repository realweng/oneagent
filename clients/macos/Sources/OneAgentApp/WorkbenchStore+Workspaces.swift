import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    // MARK: - Workspaces & Threads (Real Daemon State)

    func reloadWorkspaces() async {
        guard let client = daemonClient, !isScreenshotMode else { return }
        do {
            let list = try await client.listWorkspaces()
            self.projects = list.map {
                WorkspaceProject(id: $0.id, name: $0.name, rootPath: $0.rootPath, isGitRepo: $0.isGitRepo)
            }
            if !projects.contains(where: { $0.id == activeProjectID }) {
                activeProjectID = projects.first?.id ?? ""
            }
        } catch {
            reportError(error)
        }
    }

    func reloadThreads() async {
        guard let client = daemonClient, !isScreenshotMode else { return }
        do {
            let list = try await client.listThreads()
            let mapped = list.map { AgentThread(info: $0) }
            self.threads = mapped
            if !threads.contains(where: { $0.id == activeThreadID }) {
                activeThreadID = activeProjectThreads.first?.id ?? threads.first?.id ?? ""
            }
            if let active = threads.first(where: { $0.id == activeThreadID }),
               !projects.contains(where: { $0.id == active.projectID })
            {
                activeProjectID = active.projectID
            }
            if activeProjectID.isEmpty {
                activeProjectID = projects.first?.id ?? ""
            }
        } catch {
            reportError(error)
        }
    }

    func chooseWorkspaceDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("sidebar.add_workspace")
        if panel.runModal() == .OK, let url = panel.url {
            addWorkspace(rootPath: url.path)
        }
    }

    func addWorkspace(rootPath: String, name: String = "") {
        guard let client = daemonClient, !isScreenshotMode else { return }
        let trimmedPath = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return }
        let resolvedName = name.isEmpty ? URL(fileURLWithPath: trimmedPath).lastPathComponent : name
        Task {
            do {
                let ws = try await client.addWorkspace(name: resolvedName, rootPath: trimmedPath)
                let proj = WorkspaceProject(
                    id: ws.id,
                    name: ws.name,
                    rootPath: ws.rootPath,
                    isGitRepo: ws.isGitRepo
                )
                if let idx = projects.firstIndex(where: { $0.id == proj.id }) {
                    projects[idx] = proj
                } else {
                    projects.append(proj)
                }
                activeProjectID = proj.id
                await reloadThreads()
                if let first = activeProjectThreads.first {
                    selectThread(first.id)
                }
            } catch {
                reportError(error)
            }
        }
    }

    func selectProject(_ projectID: String) {
        if projectID != activeProjectID {
            skillLockState = nil
        }
        activeProjectID = projectID
        if let first = activeProjectThreads.first {
            selectThread(first.id)
        } else {
            activeThreadID = ""
            refreshSkillSettingsIfNeeded()
        }
    }

    func selectThread(_ threadID: String) {
        activeThreadID = threadID
        if let thread = threads.first(where: { $0.id == threadID }) {
            if thread.projectID != activeProjectID {
                skillLockState = nil
            }
            activeProjectID = thread.projectID
        }
        if let pending = failedCommentDrafts.removeValue(forKey: threadID), draftComment.isEmpty {
            draftComment = pending
        }
        if let pendingPrompt = failedPromptDrafts.removeValue(forKey: threadID), draftPrompt.isEmpty {
            draftPrompt = pendingPrompt
        }
        refreshSkillSettingsIfNeeded()
        guard !isScreenshotMode else { return }
        Task {
            await reloadCapabilitiesForActiveWorkspace()
            if (messagesByThread[threadID]?.isEmpty ?? true) {
                await loadThreadHistory(threadID: threadID)
            }
            await refreshDiff(threadID: threadID)
            await loadCheckpoints(threadID: threadID)
            await loadSubagents(parentThreadID: threadID)
            if let parent = threads.first(where: { $0.id == threadID })?.parentThreadID, !parent.isEmpty {
                await loadSubagents(parentThreadID: parent)
            }
        }
    }

    func refreshSkillSettingsIfNeeded() {
        guard showSettingsSheet, !isScreenshotMode else { return }
        Task { await refreshSkillLockStatus(silent: true) }
    }

    func loadThreadHistory(threadID: String) async {
        guard let client = daemonClient, !isScreenshotMode else { return }
        let alreadyBuffering = historyReplayInProgress
        if !alreadyBuffering {
            historyReplayInProgress = true
        }
        defer {
            if !alreadyBuffering {
                historyReplayInProgress = false
                let pending = bufferedLiveEvents
                bufferedLiveEvents.removeAll()
                for ev in pending {
                    applyEvent(ev, live: true)
                }
            }
        }
        do {
            var afterSeq: UInt64 = 0
            var pageCount = 0
            while pageCount < 200 {
                let page = try await client.replayEventsPage(threadID: threadID, afterSeq: afterSeq, limit: 2000)
                for ev in page.events {
                    applyEvent(ev, live: false)
                }
                pageCount += 1
                let maxSeq = page.events.compactMap { $0.seq }.max() ?? afterSeq
                if !page.hasMore || page.events.isEmpty || maxSeq <= afterSeq {
                    break
                }
                afterSeq = maxSeq
            }
        } catch {
            // History replay is best-effort; live session continues to work without it.
            if Diagnostics.isEnabled {
                Diagnostics.recordEvent(
                    layer: "macos.ui",
                    op: "thread.history_error",
                    traceID: nil,
                    errCode: (error as? IPCError)?.errorCode,
                    extra: ["message": error.localizedDescription]
                )
            }
        }
    }

    // MARK: - Git Diff (Real Daemon Data)

    func refreshDiff(threadID: String) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        do {
            let result = try await client.gitDiff(threadID: threadID)
            applyGitDiff(result, threadID: threadID)
            if diffsByThread[threadID] != nil {
                await loadDiffComments(threadID: threadID)
            }
        } catch {
            reportError(error)
        }
    }

    // MARK: - Worktree Management (Real Daemon RPCs)

    func reloadWorktrees(resetMessages: Bool = false) async {
        guard !isScreenshotMode else { return }
        if resetMessages {
            worktreeErrorBanner = nil
            worktreeNotice = nil
            worktreesUnavailableMessage = nil
        }
        let requestedProjectID = activeProjectID
        let project = projects.first(where: { $0.id == requestedProjectID })
        let repoPath = project?.rootPath ?? ""
        guard let client = daemonClient else { return }
        if requestedProjectID.isEmpty || repoPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard activeProjectID == requestedProjectID else { return }
            worktrees = []
            worktreesRepoPath = ""
            worktreesCurrentBranch = ""
            worktreeErrorBanner = nil
            worktreesUnavailableMessage = nil
            return
        }
        if let project, !project.isGitRepo {
            guard activeProjectID == requestedProjectID else { return }
            worktrees = []
            worktreesRepoPath = repoPath
            worktreesCurrentBranch = ""
            worktreeErrorBanner = nil
            worktreesUnavailableMessage = L("worktrees.not_git_repo")
            return
        }
        if worktreesRepoPath != repoPath {
            worktrees = []
            worktreesCurrentBranch = ""
        }
        do {
            let result = try await client.listWorktrees(workspaceID: requestedProjectID, repoPath: repoPath)
            guard activeProjectID == requestedProjectID, daemonClient === client, !Task.isCancelled else { return }
            worktrees = result.worktrees
            worktreesRepoPath = result.repoPath
            worktreesCurrentBranch = result.currentBranch ?? ""
            worktreesUnavailableMessage = nil
            worktreeErrorBanner = nil
        } catch {
            guard activeProjectID == requestedProjectID, !Task.isCancelled else { return }
            worktrees = []
            worktreesRepoPath = repoPath
            worktreesCurrentBranch = ""
            worktreeNotice = nil
            if (error as? IPCError)?.errorCode == "ERR_WORKTREE_GIT" {
                worktreeErrorBanner = nil
                worktreesUnavailableMessage = L("worktrees.not_git_repo")
            } else {
                worktreesUnavailableMessage = nil
                worktreeErrorBanner = formattedError(error)
            }
        }
    }

    func mergeWorktree(threadID: String) async {
        guard !isScreenshotMode else {
            if let idx = worktrees.firstIndex(where: { $0.threadID == threadID }) {
                worktreeNotice = Lf("worktrees.merged_notice", worktrees[idx].branch, worktreesCurrentBranch)
            }
            return
        }
        guard let client = daemonClient, worktreeActionInFlight == nil else { return }
        let requestedProjectID = activeProjectID
        let key = "merge:\(threadID)"
        worktreeActionInFlight = key
        defer { if worktreeActionInFlight == key { worktreeActionInFlight = nil } }
        do {
            let result = try await client.mergeWorktree(threadID: threadID)
            guard activeProjectID == requestedProjectID, daemonClient === client else { return }
            worktreeErrorBanner = nil
            worktreesUnavailableMessage = nil
            worktreeNotice = Lf("worktrees.merged_notice", result.branch, result.targetBranch)
            await reloadWorktrees()
            await reloadThreads()
            if activeThread?.id == threadID {
                await refreshDiff(threadID: threadID)
            }
        } catch {
            guard activeProjectID == requestedProjectID else { return }
            worktreeNotice = nil
            let errText = formattedError(error)
            if (error as? IPCError)?.errorCode == "ERR_WORKTREE_CONFLICT" {
                // Refresh the list first so the banner survives the reload.
                await reloadWorktrees()
                worktreeErrorBanner = errText
            } else {
                worktreeErrorBanner = errText
            }
        }
    }

    /// Removes a thread worktree. Returns true when the daemon rejected the removal because the
    /// worktree is dirty, so the caller can present an explicit force-removal confirmation.
    @discardableResult
    func removeWorktree(threadID: String, force: Bool = false) async -> Bool {
        guard !isScreenshotMode else {
            worktrees.removeAll { $0.threadID == threadID }
            worktreeNotice = L("worktrees.removed_notice")
            return false
        }
        guard let client = daemonClient, worktreeActionInFlight == nil else { return false }
        let requestedProjectID = activeProjectID
        let key = "remove:\(threadID)"
        worktreeActionInFlight = key
        defer { if worktreeActionInFlight == key { worktreeActionInFlight = nil } }
        do {
            _ = try await client.removeWorktree(threadID: threadID, force: force)
            guard activeProjectID == requestedProjectID, daemonClient === client else { return false }
            worktreeErrorBanner = nil
            worktreesUnavailableMessage = nil
            worktreeNotice = L("worktrees.removed_notice")
            if activeThread?.id == threadID {
                diffsByThread.removeValue(forKey: threadID)
                threadDiffComments.removeValue(forKey: threadID)
            }
            await reloadWorktrees()
            await reloadThreads()
            return false
        } catch {
            guard activeProjectID == requestedProjectID else { return false }
            worktreeNotice = nil
            let code = (error as? IPCError)?.errorCode
            if code == "ERR_CONFLICT" || code == "ERR_WORKTREE_CONFLICT" {
                await reloadWorktrees()
                worktreeErrorBanner = L("worktrees.remove_dirty_error")
                return !force
            }
            worktreeErrorBanner = formattedError(error)
            return false
        }
    }

    // MARK: - Diff Review Comments (Persisted in control.db)

    func loadDiffComments(threadID: String) async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        do {
            let records = try await client.listDiffComments(threadID: threadID)
            threadDiffComments[threadID] = records
            guard var diff = diffsByThread[threadID] else { return }
            diff.comments = records
                .filter { $0.filePath == diff.filePath }
                .map {
                    InlineReviewComment(
                        id: $0.id,
                        author: $0.author,
                        lineNumber: $0.lineNumber,
                        body: $0.body
                    )
                }
            diffsByThread[threadID] = diff
        } catch {
            reportError(error)
        }
    }

    func hasCommentsForActiveThread(fallback: Bool) -> Bool {
        if isScreenshotMode { return fallback }
        guard let tid = activeThread?.id else { return fallback }
        if let records = threadDiffComments[tid] { return !records.isEmpty }
        return fallback
    }

    func otherFileComments(for threadID: String, excluding filePath: String) -> [DiffCommentRecord] {
        guard !isScreenshotMode else { return [] }
        return (threadDiffComments[threadID] ?? []).filter { $0.filePath != filePath }
    }

    func deleteInlineComment(commentID: String) {
        guard let tid = activeThread?.id else { return }
        let removeLocally = {
            if var diff = self.diffsByThread[tid] {
                diff.comments.removeAll { $0.id == commentID }
                self.diffsByThread[tid] = diff
            }
            self.threadDiffComments[tid]?.removeAll { $0.id == commentID }
        }
        if isScreenshotMode {
            removeLocally()
            return
        }
        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        Task {
            do {
                _ = try await client.deleteDiffComment(commentID: commentID)
                removeLocally()
            } catch {
                self.reportError(error)
            }
        }
    }

    func applyAssembledPrompt(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existing = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if existing.isEmpty {
            draftPrompt = trimmed
        } else if !draftPrompt.contains(trimmed) {
            draftPrompt = existing + "\n\n" + trimmed
        }
    }

    func assembleFixPrompt() {
        guard let tid = activeThread?.id else { return }
        let locale = effectiveLocale
        if isScreenshotMode {
            guard let diff = diffsByThread[tid], !diff.comments.isEmpty else {
                errorBanner = L("inspector.assemble_empty")
                return
            }
            let header = L("inspector.assemble_fix_prompt")
            let lines = diff.comments.map { "`\(diff.filePath):\($0.lineNumber)` — \($0.body)" }
            applyAssembledPrompt(([header] + lines.map { "- \($0)" }).joined(separator: "\n"))
            errorBanner = nil
            return
        }
        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        guard !isAssemblingFixPrompt else { return }
        isAssemblingFixPrompt = true
        assemblingFixPromptThreadID = tid
        Task {
            defer {
                if self.assemblingFixPromptThreadID == tid {
                    self.isAssemblingFixPrompt = false
                    self.assemblingFixPromptThreadID = nil
                }
            }
            do {
                let result = try await client.assembleFixPrompt(threadID: tid, locale: locale)
                guard self.activeThread?.id == tid else { return }
                if result.commentCount == 0 {
                    self.errorBanner = self.L("inspector.assemble_empty")
                    return
                }
                self.applyAssembledPrompt(result.prompt)
                self.errorBanner = nil
                await self.loadDiffComments(threadID: tid)
            } catch {
                guard self.activeThread?.id == tid else { return }
                self.reportError(error)
            }
        }
    }

    func applyGitDiff(_ result: GitDiffResult, threadID: String) {
        let existingSnapshot = diffsByThread[threadID]
        let cachedRecords = threadDiffComments[threadID]
        let traceID = Diagnostics.isEnabled ? Diagnostics.newTraceID() : nil
        let span = Diagnostics.beginSpan(layer: "macos.ui", op: "ui.diff_apply", traceID: traceID)
        guard let file = result.files.first else {
            diffsByThread.removeValue(forKey: threadID)
            span.end(bytesIn: 0, extra: ["files": 0])
            return
        }
        var lines: [DiffLineItem] = []
        for hunk in file.hunks {
            for line in hunk.lines {
                let kind: DiffLineItem.Kind
                switch line.kind {
                case "add": kind = .addition
                case "del": kind = .deletion
                default: kind = .context
                }
                let number = kind == .deletion ? (line.oldLine ?? 0) : (line.newLine ?? line.oldLine ?? 0)
                lines.append(DiffLineItem(lineNumber: number, kind: kind, content: line.content))
            }
        }
        let comments: [InlineReviewComment]
        if let cachedRecords {
            comments = cachedRecords.filter { $0.filePath == file.path }.map {
                InlineReviewComment(id: $0.id, author: $0.author, lineNumber: $0.lineNumber, body: $0.body)
            }
        } else if existingSnapshot?.filePath == file.path {
            comments = existingSnapshot?.comments ?? []
        } else {
            comments = []
        }
        // The inspector currently renders one file at a time; display that file's own totals so
        // they stay consistent with the rendered hunks (multi-file selector lands with Worktrees).
        let snapshot = ThreadDiffSnapshot(
            filePath: file.path,
            added: file.added,
            removed: file.removed,
            lines: lines,
            comments: comments,
            hunkHeader: file.hunks.first?.header ?? ""
        )
        diffsByThread[threadID] = snapshot
        if span.active {
            span.end(bytesIn: result.patch.utf8.count, extra: ["files": result.files.count, "lines": lines.count])
        }
    }
}
