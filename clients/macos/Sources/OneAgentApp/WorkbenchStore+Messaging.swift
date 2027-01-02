import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    func sendPrompt() {
        let text = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let thread = activeThread else { return }
        let tid = thread.id

        if quotaHandoff?.threadID == tid {
            quotaHandoff = nil
        }
        if text == "/compact" || text.hasPrefix("/compact ") {
            let focus = String(text.dropFirst("/compact".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            draftPrompt = ""
            compactActiveThread(focusNote: focus)
            return
        }
        if text.hasPrefix("/model ") {
            let requested = String(text.dropFirst("/model ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let caps = capabilities(for: thread.driver), caps.models.contains(where: { $0.id == requested }) {
                draftPrompt = ""
                setActiveThreadModel(requested)
                return
            }
        }

        if isScreenshotMode {
            flushMessagesBatch(threadID: tid, newMessages: [
                ConversationMessage(
                    id: "msg_\(UUID().uuidString.prefix(6))",
                    role: .user,
                    text: text,
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: currentTimeString()
                ),
            ])
            draftPrompt = ""
            return
        }

        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        // Load Keychain secrets on demand right before starting the turn; fail closed without
        // clearing the draft if any configured secret is missing.
        let secretEnv: [String: String]?
        do {
            let loaded = try secretStore.secretEnv(for: driverSecretEnvNames)
            secretEnv = loaded.isEmpty ? nil : loaded
        } catch {
            reportError(error)
            return
        }
        draftPrompt = ""
        let localID = "local_user_\(UUID().uuidString.prefix(8))"
        let previousStatus = threads.first(where: { $0.id == tid })?.status
        pendingLocalUserMessageIDs[tid] = localID
        messagesByThread[tid, default: []].append(
            ConversationMessage(
                id: localID,
                role: .user,
                text: text,
                toolSteps: [],
                codeFilename: nil,
                codeLanguage: nil,
                codeBody: nil,
                timestamp: currentTimeString()
            )
        )
        if let idx = threads.firstIndex(where: { $0.id == tid }) {
            threads[idx].status = .running
        }
        let driverID = thread.driver.rawValue
        let cfgModel = thread.model
        let cfgEffort = thread.reasoningEffort
        let cfgMode = thread.permissionMode
        Task {
            do {
                await self.pendingConfigTask?.value
                let res = try await client.startTurn(
                    threadID: tid,
                    prompt: text,
                    driverID: driverID,
                    secretEnv: secretEnv,
                    model: cfgModel,
                    reasoningEffort: cfgEffort,
                    permissionMode: cfgMode
                )
                // A very fast turn may complete before this response continuation runs; do not
                // resurrect the Stop button for an already-completed turn.
                if self.activeTurnIDs[tid] == nil && !self.completedTurnIDs.contains(res.turnID) {
                    self.activeTurnIDs[tid] = res.turnID
                }
            } catch {
                if self.pendingLocalUserMessageIDs[tid] == localID {
                    self.pendingLocalUserMessageIDs.removeValue(forKey: tid)
                    self.messagesByThread[tid]?.removeAll { $0.id == localID }
                }
                if let idx = self.threads.firstIndex(where: { $0.id == tid }), self.threads[idx].status == .running {
                    self.threads[idx].status = previousStatus ?? .idle
                }
                if self.activeThread?.id == tid {
                    if self.draftPrompt.isEmpty {
                        self.draftPrompt = text
                    }
                } else if self.failedPromptDrafts[tid] == nil {
                    self.failedPromptDrafts[tid] = text
                }
                self.reportError(error)
            }
        }
    }

    func cancelActiveTurn() {
        guard let tid = activeThread?.id else { return }
        if isScreenshotMode {
            if let idx = threads.firstIndex(where: { $0.id == tid }) {
                threads[idx].status = .idle
            }
            return
        }
        guard let client = daemonClient else { return }
        Task {
            do {
                _ = try await client.cancelTurn(threadID: tid)
            } catch {
                self.reportError(error)
            }
        }
    }

    /// Applies a batch of streaming or user messages to the active thread while timing UI flush overhead in Debug mode.
    func flushMessagesBatch(threadID: String, newMessages: [ConversationMessage], traceID: String? = nil) {
        guard !newMessages.isEmpty else { return }
        let span = Diagnostics.beginSpan(layer: "macos.ui", op: "ui.message_flush", traceID: traceID)
        var list = messagesByThread[threadID] ?? []
        list.append(contentsOf: newMessages)
        messagesByThread[threadID] = list
        if span.active {
            let bytes = newMessages.reduce(0) { $0 + $1.text.utf8.count + ($1.codeBody?.utf8.count ?? 0) }
            span.end(bytesIn: bytes, extra: ["count": newMessages.count])
        }
    }

    func addInlineComment() {
        let body = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let tid = activeThread?.id, let diff = diffsByThread[tid] else { return }
        let lineNo = diff.lines.last?.lineNumber ?? 1
        let author = L("inspector.comment_self")
        if isScreenshotMode {
            var updated = diff
            updated.comments.append(
                InlineReviewComment(
                    id: "cmt_\(UUID().uuidString.prefix(6))",
                    author: author,
                    lineNumber: lineNo,
                    body: body
                )
            )
            diffsByThread[tid] = updated
            draftComment = ""
            return
        }
        guard let client = daemonClient else {
            reportError(IPCError.eof)
            return
        }
        let filePath = diff.filePath
        draftComment = ""
        Task {
            do {
                let record = try await client.addDiffComment(
                    threadID: tid,
                    filePath: filePath,
                    lineNumber: lineNo,
                    author: author,
                    body: body
                )
                var all = self.threadDiffComments[tid] ?? []
                if !all.contains(where: { $0.id == record.id }) {
                    all.append(record)
                    self.threadDiffComments[tid] = all
                }
                if var current = self.diffsByThread[tid], current.filePath == record.filePath {
                    if !current.comments.contains(where: { $0.id == record.id }) {
                        current.comments.append(
                            InlineReviewComment(
                                id: record.id,
                                author: record.author,
                                lineNumber: record.lineNumber,
                                body: record.body
                            )
                        )
                        self.diffsByThread[tid] = current
                    }
                }
            } catch {
                if self.activeThread?.id == tid {
                    if self.draftComment.isEmpty {
                        self.draftComment = body
                    }
                } else {
                    self.failedCommentDrafts[tid] = body
                }
                self.reportError(error)
            }
        }
    }

    func setTheme(_ mode: AppThemeMode) {
        themeMode = mode
        onAppearanceChanged?(mode)
        if let client = daemonClient {
            Task {
                try? await client.setSetting(key: "appearance", value: mode.rawValue)
            }
        }
    }

    func setLocale(_ mode: AppLocaleMode) {
        localeMode = mode
        onLocaleChanged?(mode)
        if let client = daemonClient {
            Task {
                try? await client.setSetting(key: "locale", value: mode.daemonValue)
            }
        }
    }

    func revealPath(_ relativePath: String) {
        let basePath = activeThread?.worktreePath
            ?? (activeProject?.rootPath ?? FileManager.default.currentDirectoryPath)
        let fullURL = URL(fileURLWithPath: basePath).appendingPathComponent(relativePath)
        if let client = daemonClient, !isScreenshotMode {
            Task {
                do {
                    let safePath = try await client.validateOpenPath(rootDir: basePath, targetPath: fullURL.path)
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: safePath)])
                } catch {
                    reportError(error)
                }
            }
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([fullURL])
        }
    }

    func reportError(_ error: Error) {
        errorBanner = formattedError(error)
    }

    func formattedError(_ error: Error) -> String {
        if let ipcErr = error as? IPCError {
            return OneAgentL10n.formatDaemonError(
                errorCode: ipcErr.errorCode,
                fallbackMessage: ipcErr.localizedDescription,
                localeIdentifier: effectiveLocale
            )
        }
        if let secretErr = error as? SecretStoreError {
            switch secretErr {
            case let .secretMissing(name):
                return OneAgentL10n.format("settings.secrets.missing_fmt", localeIdentifier: effectiveLocale, name)
            case let .invalidEnvName(name):
                return OneAgentL10n.format("settings.secrets.invalid_name_fmt", localeIdentifier: effectiveLocale, name)
            case let .emptyValue(name):
                return OneAgentL10n.format("settings.secrets.empty_fmt", localeIdentifier: effectiveLocale, name)
            case let .containsNUL(name):
                return OneAgentL10n.format("settings.secrets.nul_fmt", localeIdentifier: effectiveLocale, name)
            case let .valueTooLarge(name):
                return OneAgentL10n.format("settings.secrets.too_large_fmt", localeIdentifier: effectiveLocale, name)
            default:
                return OneAgentL10n.formatDaemonError(
                    errorCode: secretErr.errorCode,
                    fallbackMessage: secretErr.localizedDescription,
                    localeIdentifier: effectiveLocale
                )
            }
        }
        return OneAgentL10n.formatDaemonError(
            errorCode: nil,
            fallbackMessage: error.localizedDescription,
            localeIdentifier: effectiveLocale
        )
    }

    func currentTimeString() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: Date())
    }
}
