import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    // MARK: - Update (Settings)

    var effectiveUpdateCheck: UpdateCheckResult? {
        updateStatus?.check ?? updateCheckResult
    }

    var effectiveUpdateInstall: UpdateInstallResult? {
        updateInstallResult ?? updateStatus?.lastInstall
    }

    var isUpdateDownloading: Bool {
        if updateStatus?.state == "downloading" { return true }
        guard let downloadState = updateStatus?.download?.state else { return false }
        return downloadState == "downloading" || downloadState == "verifying"
    }

    var isUpdateInstalling: Bool {
        updateStatus?.state == "installing"
    }

    /// True while an update RPC or background download/install is in flight.
    var isUpdateBusy: Bool {
        updateBusy || isUpdateDownloading || isUpdateInstalling || updateStatus?.state == "checking"
    }

    /// Localized update error for display, resolved from the stored raw code/message
    /// at render time so switching language retranslates it.
    var localizedUpdateError: String? {
        if let key = updateNoticeKey {
            return L(key)
        }
        if let code = updateErrorCode {
            return OneAgentL10n.formatDaemonError(
                errorCode: code,
                fallbackMessage: updateErrorFallback ?? "",
                localeIdentifier: effectiveLocale
            )
        }
        if let fallback = updateErrorFallback, !fallback.isEmpty {
            return OneAgentL10n.formatDaemonError(
                errorCode: nil,
                fallbackMessage: fallback,
                localeIdentifier: effectiveLocale
            )
        }
        return nil
    }

    func localizedUpdateErrorInfo(_ info: UpdateErrorInfo) -> String {
        OneAgentL10n.formatDaemonError(
            errorCode: info.code,
            fallbackMessage: info.message,
            localeIdentifier: effectiveLocale
        )
    }

    func localizedUpdateState(_ state: String) -> String {
        let key = "settings.update.state.\(state)"
        let localized = L(key)
        return localized == key ? state : localized
    }

    func localizedUpdateDownloadState(_ state: String) -> String {
        let key = "settings.update.download_state.\(state)"
        let localized = L(key)
        return localized == key ? state : localized
    }

    func localizedUpdateInstallStatus(_ status: String) -> String {
        let key = "settings.update.install_status.\(status)"
        let localized = L(key)
        return localized == key ? status : localized
    }

    func refreshUpdateStatus() async {
        guard !isScreenshotMode, let client = daemonClient else { return }
        // Passive refresh/poll failures must not latch a local action error.
        await fetchUpdateStatus(client: client, recordError: false)
    }

    func checkForUpdates() async {
        guard !isScreenshotMode else { return }
        guard let client = daemonClient else {
            setUpdateOfflineNotice()
            return
        }
        guard !updateBusy else { return }
        updateBusy = true
        clearUpdateError()
        syncUpdatePolling()
        defer {
            updateBusy = false
            syncUpdatePolling()
        }
        do {
            let result = try await client.call(
                method: "update.check",
                params: [String: String](),
                as: UpdateCheckResult.self
            )
            guard daemonClient === client else { return }
            updateCheckResult = result
            await fetchUpdateStatus(client: client)
        } catch {
            guard daemonClient === client else { return }
            recordUpdateError(error)
            await fetchUpdateStatus(client: client, recordError: false, clearLocalError: false)
        }
    }

    func downloadUpdate() async {
        guard !isScreenshotMode else { return }
        guard let client = daemonClient else {
            setUpdateOfflineNotice()
            return
        }
        guard !updateBusy else { return }
        updateBusy = true
        clearUpdateError()
        syncUpdatePolling()
        defer {
            updateBusy = false
            syncUpdatePolling()
        }
        do {
            let status = try await client.call(
                method: "update.download",
                params: [String: String](),
                as: UpdateStatus.self
            )
            guard daemonClient === client else { return }
            applyUpdateStatus(status)
        } catch {
            guard daemonClient === client else { return }
            recordUpdateError(error)
            await fetchUpdateStatus(client: client, recordError: false, clearLocalError: false)
        }
    }

    func cancelUpdate() async {
        guard !isScreenshotMode else { return }
        guard let client = daemonClient else {
            setUpdateOfflineNotice()
            return
        }
        guard !updateBusy else { return }
        updateBusy = true
        clearUpdateError()
        syncUpdatePolling()
        defer {
            updateBusy = false
            syncUpdatePolling()
        }
        do {
            let status = try await client.call(
                method: "update.cancel",
                params: [String: String](),
                as: UpdateStatus.self
            )
            guard daemonClient === client else { return }
            applyUpdateStatus(status)
        } catch {
            guard daemonClient === client else { return }
            recordUpdateError(error)
            await fetchUpdateStatus(client: client, recordError: false, clearLocalError: false)
        }
    }

    func installUpdate() async {
        guard !isScreenshotMode else { return }
        guard let client = daemonClient else {
            setUpdateOfflineNotice()
            return
        }
        guard !updateBusy else { return }
        updateBusy = true
        clearUpdateError()
        syncUpdatePolling()
        defer {
            updateBusy = false
            syncUpdatePolling()
        }
        do {
            let result = try await client.call(
                method: "update.install",
                params: [String: String](),
                as: UpdateInstallResult.self
            )
            guard daemonClient === client else { return }
            updateInstallResult = result
            await fetchUpdateStatus(client: client)
        } catch {
            guard daemonClient === client else { return }
            recordUpdateError(error)
            await fetchUpdateStatus(client: client, recordError: false, clearLocalError: false)
        }
    }

    /// Called when the Settings sheet closes: stop polling until it is reopened.
    func handleSettingsSheetClosed() {
        stopUpdatePolling()
    }

    func fetchUpdateStatus(
        client: UDSIPCClient,
        recordError: Bool = true,
        clearLocalError: Bool = true
    ) async {
        let errorGeneration = updateActionErrorGeneration
        do {
            let status = try await client.call(method: "update.status", as: UpdateStatus.self)
            guard daemonClient === client else { return }
            // Do not let a status response that was in flight before a fresh
            // action error clear that error.
            applyUpdateStatus(
                status,
                clearLocalError: clearLocalError && errorGeneration == updateActionErrorGeneration
            )
        } catch {
            guard daemonClient === client, !Task.isCancelled else { return }
            if recordError {
                recordUpdateError(error)
            }
        }
    }

    func applyUpdateStatus(_ status: UpdateStatus, clearLocalError: Bool = true) {
        updateStatus = status
        // Status is authoritative: clear any cached check/install that the
        // daemon no longer reports (e.g. checksum mismatch invalidated check).
        updateCheckResult = status.check
        updateInstallResult = status.lastInstall
        if updateNoticeKey == "settings.update.daemon_offline" {
            updateNoticeKey = nil
        }
        if clearLocalError {
            updateErrorCode = nil
            updateErrorFallback = nil
        }
        syncUpdatePolling()
    }

    func syncUpdatePolling() {
        let shouldPoll = showSettingsSheet
            && !isScreenshotMode
            && daemonClient != nil
            && (updateBusy || isUpdateDownloading || isUpdateInstalling || updateStatus?.state == "downloading")
        if shouldPoll {
            guard updatePollTask == nil else { return }
            updatePollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    guard !Task.isCancelled, let self else { break }
                    guard let client = self.daemonClient else { break }
                    await self.fetchUpdateStatus(client: client, recordError: false)
                }
            }
        } else {
            updatePollTask?.cancel()
            updatePollTask = nil
        }
    }

    func stopUpdatePolling() {
        updatePollTask?.cancel()
        updatePollTask = nil
    }

    func setUpdateOfflineNotice() {
        updateErrorCode = nil
        updateErrorFallback = nil
        updateNoticeKey = "settings.update.daemon_offline"
    }

    func recordUpdateError(_ error: Error) {
        updateActionErrorGeneration += 1
        updateNoticeKey = nil
        if case let IPCError.rpcError(_, errorCode, message) = error {
            updateErrorCode = errorCode
            updateErrorFallback = message
        } else if let ipcErr = error as? IPCError {
            updateErrorCode = ipcErr.errorCode
            updateErrorFallback = ipcErr.localizedDescription
        } else {
            updateErrorCode = nil
            updateErrorFallback = error.localizedDescription
        }
    }

    func clearUpdateError() {
        updateErrorCode = nil
        updateErrorFallback = nil
        updateNoticeKey = nil
    }
}
