import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    // MARK: - Phase C: Settings (SSH Remote MCP, Keychain Secrets, Skill Lock)

    /// Reloads non-secret Settings state (Keychain presence flags and skill lock status).
    /// Keychain read failures never drop configured secret names: names are only pruned when
    /// the backend definitively reports absence, keeping missing-secret handling fail-closed.
    func reloadSettingsState() async {
        if isScreenshotMode { return }
        settingsMessage = nil
        settingsErrorMessage = nil
        sshTestMessage = nil
        sshTestSucceeded = false
        refreshLaunchAtLoginState()

        var keychainFailed = false
        do {
            sshLeaseTokenStored = try secretStore.credentialExists(account: SecretStore.sshLeaseTokenAccount)
        } catch {
            keychainFailed = true
            settingsErrorMessage = formattedError(error)
        }

        var retained: [String] = []
        var droppedAny = false
        for name in driverSecretEnvNames {
            do {
                if try secretStore.envSecretExists(envName: name) {
                    retained.append(name)
                } else {
                    droppedAny = true
                }
            } catch {
                keychainFailed = true
                retained.append(name)
                if settingsErrorMessage == nil {
                    settingsErrorMessage = formattedError(error)
                }
            }
        }
        if !keychainFailed && droppedAny {
            driverSecretEnvNames = retained
            persistDriverSecretNames()
        }
        await refreshSkillLockStatus(silent: true)
        await refreshUpdateStatus()
    }

    // MARK: - Phase E: Launch at Login (SMAppService)

    func refreshLaunchAtLoginState() {
        if isScreenshotMode { return }
        launchAtLoginStatus = loginItemManager.currentStatus()
        launchAtLoginEnabled = launchAtLoginStatus == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard !isScreenshotMode else { return }
        settingsMessage = nil
        settingsErrorMessage = nil
        do {
            try loginItemManager.setEnabled(enabled)
            refreshLaunchAtLoginState()
            switch launchAtLoginStatus {
            case .requiresApproval:
                settingsMessage = L("settings.login.requires_approval")
            case .enabled:
                settingsMessage = L("settings.login.enabled")
            default:
                settingsMessage = L(enabled ? "settings.login.enabled" : "settings.login.disabled")
            }
        } catch {
            refreshLaunchAtLoginState()
            settingsErrorMessage = Lf("settings.login.failed_fmt", formattedError(error))
        }
    }

    @discardableResult
    func saveSSHRemoteSettings() -> Bool {
        sshTestMessage = nil
        sshTestSucceeded = false
        let host = sshRemoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let portText = sshRemotePort.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = sshRemoteIdentityFile.trimmingCharacters(in: .whitespacesAndNewlines)
        let binary = sshRemoteBinary.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBinary = binary.isEmpty ? "oneagent" : binary
        let tokenEnv = sshRemoteTokenEnv.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTokenEnv = tokenEnv.isEmpty ? "ONEAGENT_MCP_TOKEN" : tokenEnv

        guard !host.isEmpty,
              host.range(of: "^[A-Za-z0-9_][A-Za-z0-9._@:%\\[\\]-]{0,253}$", options: .regularExpression) != nil
        else {
            settingsErrorMessage = L("settings.ssh.invalid_host")
            settingsMessage = nil
            return false
        }
        guard let port = Int(portText), (1...65535).contains(port) else {
            settingsErrorMessage = L("settings.ssh.invalid_port")
            settingsMessage = nil
            return false
        }
        guard identity.utf8.count <= 4096,
              !identity.contains("\n"),
              !identity.contains("\r"),
              !identity.contains("\0"),
              !identity.hasPrefix("-")
        else {
            settingsErrorMessage = L("settings.ssh.invalid_identity")
            settingsMessage = nil
            return false
        }
        guard resolvedBinary.range(of: "^[A-Za-z0-9_./-]{1,255}$", options: .regularExpression) != nil,
              !resolvedBinary.hasPrefix("-")
        else {
            settingsErrorMessage = L("settings.ssh.invalid_binary")
            settingsMessage = nil
            return false
        }
        guard resolvedTokenEnv.range(of: "^[A-Z_][A-Z0-9_]{0,63}$", options: .regularExpression) != nil else {
            settingsErrorMessage = L("settings.ssh.invalid_token_env")
            settingsMessage = nil
            return false
        }

        sshRemoteHost = host
        sshRemotePort = String(port)
        sshRemoteIdentityFile = identity
        sshRemoteBinary = resolvedBinary
        sshRemoteTokenEnv = resolvedTokenEnv

        if !isScreenshotMode {
            let defaults = UserDefaults.standard
            defaults.set(host, forKey: Self.sshHostDefaultsKey)
            defaults.set(String(port), forKey: Self.sshPortDefaultsKey)
            defaults.set(identity, forKey: Self.sshIdentityDefaultsKey)
            defaults.set(resolvedBinary, forKey: Self.sshBinaryDefaultsKey)
            defaults.set(resolvedTokenEnv, forKey: Self.sshTokenEnvDefaultsKey)
        }
        settingsErrorMessage = nil
        settingsMessage = L("settings.ssh.saved")
        return true
    }

    @discardableResult
    func saveSSHLeaseToken(_ rawToken: String) -> Bool {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.range(of: "^[A-Za-z0-9_.-]{8,256}$", options: .regularExpression) != nil else {
            settingsErrorMessage = L("settings.ssh.invalid_token")
            settingsMessage = nil
            return false
        }
        if isScreenshotMode {
            sshLeaseTokenStored = true
            settingsErrorMessage = nil
            settingsMessage = L("settings.ssh.token_saved")
            return true
        }
        do {
            try secretStore.storeCredential(account: SecretStore.sshLeaseTokenAccount, value: token)
            sshLeaseTokenStored = true
            settingsErrorMessage = nil
            settingsMessage = L("settings.ssh.token_saved")
            return true
        } catch {
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
            return false
        }
    }

    func clearSSHLeaseToken() {
        if isScreenshotMode {
            sshLeaseTokenStored = false
            settingsErrorMessage = nil
            settingsMessage = L("settings.ssh.token_cleared")
            return
        }
        do {
            try secretStore.deleteCredential(account: SecretStore.sshLeaseTokenAccount)
            sshLeaseTokenStored = false
            settingsErrorMessage = nil
            settingsMessage = L("settings.ssh.token_cleared")
        } catch {
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
        }
    }

    /// Tests SSH connectivity and remote `oneagent mcp-stdio` reachability via read-only `ping`.
    /// The lease token is loaded from Keychain on demand and never persisted or logged.
    func testSSHConnection() async {
        guard !sshTesting else { return }
        sshTestMessage = nil
        sshTestSucceeded = false
        if isScreenshotMode {
            guard saveSSHRemoteSettings() else { return }
            sshTestSucceeded = true
            sshTestMessage = L("settings.ssh.test_ok")
            return
        }
        guard saveSSHRemoteSettings() else { return }
        guard let client = daemonClient else {
            sshTestSucceeded = false
            sshTestMessage = L("settings.skills.daemon_offline")
            return
        }
        sshTesting = true
        defer { sshTesting = false }
        do {
            let token = try secretStore.loadCredential(account: SecretStore.sshLeaseTokenAccount)
            let port = Int(sshRemotePort) ?? 22
            let resp = try await client.sshCall(
                host: sshRemoteHost,
                port: port,
                identityFile: sshRemoteIdentityFile,
                remoteBinary: sshRemoteBinary,
                tokenEnv: sshRemoteTokenEnv,
                leaseToken: token,
                threadID: activeThread?.id ?? "",
                method: "ping"
            )
            if let remoteErr = resp.remoteError {
                sshTestSucceeded = false
                sshTestMessage = Lf("settings.ssh.remote_error_fmt", remoteErr.message)
            } else {
                sshTestSucceeded = true
                sshTestMessage = L("settings.ssh.test_ok")
            }
        } catch {
            sshTestSucceeded = false
            sshTestMessage = formattedError(error)
        }
    }

    @discardableResult
    func addDriverSecret(envName: String, value: String) -> Bool {
        let name = envName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SecretStore.isValidEnvName(name) else {
            settingsErrorMessage = formattedError(SecretStoreError.invalidEnvName(name))
            settingsMessage = nil
            return false
        }
        if !driverSecretEnvNames.contains(name),
           driverSecretEnvNames.count >= SecretStore.maxEnvSecretEntries
        {
            settingsErrorMessage = L("settings.secrets.too_many")
            settingsMessage = nil
            return false
        }
        if isScreenshotMode {
            guard !value.isEmpty else {
                settingsErrorMessage = formattedError(SecretStoreError.emptyValue(name))
                settingsMessage = nil
                return false
            }
            if !driverSecretEnvNames.contains(name) {
                driverSecretEnvNames.append(name)
                driverSecretEnvNames.sort()
            }
            settingsErrorMessage = nil
            settingsMessage = Lf("settings.secrets.saved_fmt", name)
            return true
        }
        do {
            try secretStore.storeEnvSecret(envName: name, value: value)
            if !driverSecretEnvNames.contains(name) {
                driverSecretEnvNames.append(name)
                driverSecretEnvNames.sort()
                persistDriverSecretNames()
            }
            settingsErrorMessage = nil
            settingsMessage = Lf("settings.secrets.saved_fmt", name)
            return true
        } catch {
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
            return false
        }
    }

    func removeDriverSecret(envName: String) {
        if isScreenshotMode {
            driverSecretEnvNames.removeAll { $0 == envName }
            settingsErrorMessage = nil
            settingsMessage = Lf("settings.secrets.deleted_fmt", envName)
            return
        }
        do {
            try secretStore.deleteEnvSecret(envName: envName)
            driverSecretEnvNames.removeAll { $0 == envName }
            persistDriverSecretNames()
            settingsErrorMessage = nil
            settingsMessage = Lf("settings.secrets.deleted_fmt", envName)
        } catch {
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
        }
    }

    func persistDriverSecretNames() {
        guard !isScreenshotMode else { return }
        UserDefaults.standard.set(driverSecretEnvNames, forKey: Self.driverSecretNamesDefaultsKey)
    }

    func refreshSkillLockStatus(silent: Bool = false) async {
        if isScreenshotMode { return }
        let root = skillWorkspacePath
        guard let client = daemonClient, !root.isEmpty else {
            skillLockState = nil
            if !silent {
                settingsErrorMessage = L(root.isEmpty ? "settings.skills.no_workspace" : "settings.skills.daemon_offline")
                settingsMessage = nil
            }
            return
        }
        do {
            let state = try await client.skillStatus(workspacePath: root)
            guard root == skillWorkspacePath else { return }
            skillLockState = state
            if !silent {
                settingsErrorMessage = nil
                settingsMessage = L("settings.skills.refreshed")
            }
        } catch {
            guard root == skillWorkspacePath else { return }
            if !silent {
                settingsErrorMessage = formattedError(error)
                settingsMessage = nil
            } else {
                skillLockState = nil
            }
        }
    }

    func lockSkills() async {
        guard !skillLockBusy else { return }
        if isScreenshotMode {
            settingsErrorMessage = nil
            settingsMessage = L("settings.skills.locked_ok")
            return
        }
        let root = skillWorkspacePath
        guard !root.isEmpty else {
            settingsErrorMessage = L("settings.skills.no_workspace")
            settingsMessage = nil
            return
        }
        guard let client = daemonClient else {
            settingsErrorMessage = L("settings.skills.daemon_offline")
            settingsMessage = nil
            return
        }
        skillLockBusy = true
        defer { skillLockBusy = false }
        do {
            let resp = try await client.skillLock(workspacePath: root)
            guard root == skillWorkspacePath else { return }
            skillLockState = resp.status
            settingsErrorMessage = nil
            settingsMessage = L("settings.skills.locked_ok")
        } catch {
            guard root == skillWorkspacePath else { return }
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
        }
    }

    func verifySkills() async {
        guard !skillLockBusy else { return }
        if isScreenshotMode {
            settingsErrorMessage = nil
            settingsMessage = L("settings.skills.verify_ok")
            return
        }
        let root = skillWorkspacePath
        guard !root.isEmpty else {
            settingsErrorMessage = L("settings.skills.no_workspace")
            settingsMessage = nil
            return
        }
        guard let client = daemonClient else {
            settingsErrorMessage = L("settings.skills.daemon_offline")
            settingsMessage = nil
            return
        }
        skillLockBusy = true
        defer { skillLockBusy = false }
        do {
            let state = try await client.skillVerify(workspacePath: root)
            guard root == skillWorkspacePath else { return }
            skillLockState = state
            settingsErrorMessage = nil
            if !state.locked {
                settingsMessage = L("settings.skills.not_locked")
            } else if state.valid {
                settingsMessage = L("settings.skills.verify_ok")
            } else {
                settingsMessage = L("settings.skills.verify_drift")
            }
        } catch {
            guard root == skillWorkspacePath else { return }
            settingsErrorMessage = formattedError(error)
            settingsMessage = nil
            await refreshSkillLockStatus(silent: true)
        }
    }
}
