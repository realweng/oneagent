import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    func requestDriverSwitch(_ driver: CLIDriver) {
        guard let thread = activeThread else { return }
        guard driver != thread.driver else { return }
        pendingDriverSwitchThreadID = thread.id
        pendingDriverSwitch = driver
    }

    func cancelDriverSwitch() {
        pendingDriverSwitch = nil
        pendingDriverSwitchThreadID = ""
    }

    func confirmDriverSwitch() {
        guard let driver = pendingDriverSwitch else { return }
        let tid = pendingDriverSwitchThreadID.isEmpty ? activeThreadID : pendingDriverSwitchThreadID
        pendingDriverSwitch = nil
        pendingDriverSwitchThreadID = ""
        let lastPrompt = messagesByThread[tid]?.last(where: { $0.role == .user })?.text ?? ""
        Task {
            _ = await self.performHandoff(threadID: tid, to: driver, breakpoint: lastPrompt)
        }
    }

    func performHandoff(threadID: String, to driver: CLIDriver, breakpoint: String) async -> Bool {
        if isScreenshotMode {
            if let idx = threads.firstIndex(where: { $0.id == threadID }) {
                threads[idx].driver = driver
                threads[idx].enforcedByOneAgent = driver.enforcedByOneAgent
                threads[idx].model = ""
                threads[idx].reasoningEffort = ""
                threads[idx].permissionMode = ""
            }
            return true
        }
        guard let client = daemonClient, handoffInFlightThreadID == nil else { return false }
        handoffInFlightThreadID = threadID
        defer { if handoffInFlightThreadID == threadID { handoffInFlightThreadID = nil } }
        do {
            let res = try await client.handoffThread(threadID: threadID, toDriverID: driver.rawValue, breakpoint: breakpoint)
            if let idx = threads.firstIndex(where: { $0.id == threadID }) {
                threads[idx].driver = driver
                threads[idx].enforcedByOneAgent = driver.enforcedByOneAgent
                threads[idx].model = ""
                threads[idx].reasoningEffort = ""
                threads[idx].permissionMode = ""
            }
            let payload = DriverHandoffPayload(
                threadID: res.threadID,
                segmentID: res.segmentID,
                fromDriverID: res.fromDriverID,
                toDriverID: res.toDriverID,
                capsule: res.capsule,
                capsuleBytes: res.capsuleBytes,
                breakpoint: res.capsule.breakpointRequest,
                createdAtMs: res.createdAtMs
            )
            applyHandoffPayload(payload, threadID: threadID, live: false)
            if quotaHandoff?.threadID == threadID {
                quotaHandoff = nil
            }
            handoffNotice = Lf("handoff.done_notice", L("driver.\(res.fromDriverID)"), L("driver.\(res.toDriverID)"))
            persistConfig(threadID: threadID, model: "", effort: "", mode: "")
            await loadCapabilities(for: driver)
            return true
        } catch {
            reportError(error)
            return false
        }
    }

    func relayAfterQuota(to driverID: String) {
        guard let quota = quotaHandoff, let driver = CLIDriver(rawValue: driverID) else { return }
        let tid = quota.threadID
        let lastPrompt = messagesByThread[tid]?.last(where: { $0.role == .user })?.text ?? ""
        Task {
            if await self.performHandoff(threadID: tid, to: driver, breakpoint: lastPrompt) {
                self.quotaHandoff = nil
            }
        }
    }

    func dismissHandoffNotice() {
        handoffNotice = nil
    }

    func dismissQuotaHandoff() {
        quotaHandoff = nil
    }

    func setActiveThreadDriver(_ driver: CLIDriver) {
        guard let idx = threads.firstIndex(where: { $0.id == activeThreadID }) else { return }
        let threadID = threads[idx].id
        threads[idx].driver = driver
        threads[idx].enforcedByOneAgent = driver.enforcedByOneAgent
        // Driver-specific model/effort/permission IDs are not portable across drivers; clear the
        // persisted overrides so the new driver falls back to its own advertised defaults.
        threads[idx].model = ""
        threads[idx].reasoningEffort = ""
        threads[idx].permissionMode = ""
        persistConfig(threadID: threadID, model: "", effort: "", mode: "")
        if !isScreenshotMode {
            Task { await loadCapabilities(for: driver) }
        }
    }
}
