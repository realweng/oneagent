import AppKit
import OneAgentCore
import SwiftUI

// MARK: - Settings Sheet

struct SettingsSheet: View {
    @Bindable var store: WorkbenchStore
    @State private var sshLeaseTokenDraft = ""
    @State private var newSecretName = ""
    @State private var newSecretValue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(store.L("settings.title"))
                .font(.headline)

            Form {
                Picker(store.L("settings.appearance"), selection: Binding(
                    get: { store.themeMode },
                    set: { store.setTheme($0) }
                )) {
                    Text(store.L("theme.system")).tag(AppThemeMode.system)
                    Text(store.L("theme.light")).tag(AppThemeMode.light)
                    Text(store.L("theme.dark")).tag(AppThemeMode.dark)
                }

                Picker(store.L("settings.language"), selection: Binding(
                    get: { store.localeMode },
                    set: { store.setLocale($0) }
                )) {
                    Text(store.L("locale.system")).tag(AppLocaleMode.system)
                    Text("简体中文 (zh-CN)").tag(AppLocaleMode.zhHans)
                    Text("English (en-US)").tag(AppLocaleMode.en)
                }

                Section(store.L("settings.security")) {
                    Toggle(store.L("approval.touchid_guard"), isOn: $store.touchIDForHighRisk)
                    Text(store.L("settings.touchid_desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(store.L("settings.login.section")) {
                    Toggle(store.L("settings.login.toggle"), isOn: Binding(
                        get: { store.launchAtLoginEnabled },
                        set: { store.setLaunchAtLogin($0) }
                    ))
                    Text(store.L(store.launchAtLoginStatus == .requiresApproval
                        ? "settings.login.requires_approval_hint"
                        : "settings.login.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                sshRemoteSection
                driverSecretsSection
                skillLockSection
                updateSection
            }
            .formStyle(.grouped)

            if let message = store.settingsMessage, !message.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                    Text(message)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.green)
            }
            if let errorMessage = store.settingsErrorMessage, !errorMessage.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(errorMessage)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(store.L("settings.done")) {
                    store.showSettingsSheet = false
                }
                .buttonStyle(OneAgentInteractiveButtonStyle(variant: .primary, cornerRadius: OneAgentMetrics.innerRadius))
            }
        }
        .padding(18)
        .frame(width: 640, height: 720)
        .task {
            await store.reloadSettingsState()
        }
        .onDisappear {
            store.handleSettingsSheetClosed()
        }
    }

    @ViewBuilder
    private var sshRemoteSection: some View {
        Section(store.L("settings.ssh.section")) {
            TextField(
                store.L("settings.ssh.host"),
                text: $store.sshRemoteHost,
                prompt: Text("devbox.example.com")
            )
            TextField(store.L("settings.ssh.port"), text: $store.sshRemotePort, prompt: Text("22"))
            TextField(
                store.L("settings.ssh.identity"),
                text: $store.sshRemoteIdentityFile,
                prompt: Text("~/.ssh/id_ed25519")
            )
            TextField(store.L("settings.ssh.binary"), text: $store.sshRemoteBinary, prompt: Text("oneagent"))
            TextField(
                store.L("settings.ssh.token_env"),
                text: $store.sshRemoteTokenEnv,
                prompt: Text("ONEAGENT_MCP_TOKEN")
            )

            HStack(spacing: 8) {
                SecureField(
                    store.L("settings.ssh.lease_token"),
                    text: $sshLeaseTokenDraft,
                    prompt: Text(store.L("settings.ssh.lease_token_placeholder"))
                )
                Button(store.L("settings.ssh.token_save")) {
                    if store.saveSSHLeaseToken(sshLeaseTokenDraft) {
                        sshLeaseTokenDraft = ""
                    }
                }
                .disabled(sshLeaseTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack(spacing: 8) {
                Text(
                    store.sshLeaseTokenStored
                        ? store.L("settings.ssh.token_stored")
                        : store.L("settings.ssh.token_missing")
                )
                .font(.caption)
                .foregroundStyle(store.sshLeaseTokenStored ? Color.secondary : Color.orange)
                Spacer()
                Button(store.L("settings.ssh.token_clear")) {
                    store.clearSSHLeaseToken()
                }
                .disabled(!store.sshLeaseTokenStored)
            }

            HStack(spacing: 8) {
                Button(store.L("settings.ssh.save")) {
                    _ = store.saveSSHRemoteSettings()
                }
                Button {
                    Task { await store.testSSHConnection() }
                } label: {
                    HStack(spacing: 6) {
                        if store.sshTesting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(store.sshTesting ? store.L("settings.ssh.testing") : store.L("settings.ssh.test"))
                    }
                }
                .disabled(
                    store.sshTesting
                        || store.sshRemoteHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            if let testMessage = store.sshTestMessage, !testMessage.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: store.sshTestSucceeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    Text(testMessage)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(store.sshTestSucceeded ? .green : .red)
            }

            Text(store.L("settings.ssh.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var driverSecretsSection: some View {
        Section(store.L("settings.secrets.section")) {
            if store.driverSecretEnvNames.isEmpty {
                Text(store.L("settings.secrets.empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.driverSecretEnvNames, id: \.self) { name in
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .foregroundStyle(.secondary)
                        Text(name)
                            .font(.callout.monospaced())
                        Spacer()
                        Button(store.L("settings.secrets.delete")) {
                            store.removeDriverSecret(envName: name)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(
                    store.L("settings.secrets.env_name"),
                    text: $newSecretName,
                    prompt: Text("ANTHROPIC_API_KEY")
                )
                SecureField(
                    store.L("settings.secrets.value"),
                    text: $newSecretValue,
                    prompt: Text(store.L("settings.secrets.value_placeholder"))
                )
            }

            Button(store.L("settings.secrets.save")) {
                if store.addDriverSecret(envName: newSecretName, value: newSecretValue) {
                    newSecretName = ""
                    newSecretValue = ""
                }
            }
            .disabled(
                newSecretName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || newSecretValue.isEmpty
            )

            Text(store.L("settings.secrets.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var skillLockSection: some View {
        Section(store.L("settings.skills.section")) {
            HStack(alignment: .firstTextBaseline) {
                Text(store.L("settings.skills.workspace"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(
                    store.skillWorkspacePath.isEmpty
                        ? store.L("settings.skills.no_workspace")
                        : store.skillWorkspacePath
                )
                .font(.caption.monospaced())
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            }

            if let state = store.skillLockState {
                HStack {
                    Text(store.L("settings.skills.status"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !state.locked {
                        Text(store.L("settings.skills.status_unlocked"))
                            .foregroundStyle(.orange)
                    } else if state.valid {
                        Text(store.Lf("settings.skills.status_valid_fmt", state.fileCount))
                            .foregroundStyle(.green)
                    } else {
                        Text(store.L("settings.skills.status_drift"))
                            .foregroundStyle(.red)
                    }
                }
                if let root = state.root, !root.isEmpty {
                    Text(store.Lf("settings.skills.root_fmt", root))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let drift = state.driftFiles, !drift.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.L("settings.skills.drift_files"))
                            .font(.caption)
                            .foregroundStyle(.red)
                        ForEach(drift, id: \.self) { file in
                            Text(file)
                                .font(.caption.monospaced())
                                .foregroundStyle(.red)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                if let stateMessage = state.message, !stateMessage.isEmpty {
                    Text(stateMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(store.L("settings.skills.no_status"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button(store.L("settings.skills.refresh")) {
                    Task { await store.refreshSkillLockStatus() }
                }
                Button(store.L("settings.skills.lock")) {
                    Task { await store.lockSkills() }
                }
                Button(store.L("settings.skills.verify")) {
                    Task { await store.verifySkills() }
                }
                if store.skillLockBusy {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .disabled(store.skillLockBusy || store.skillWorkspacePath.isEmpty)

            Text(store.L("settings.skills.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var updateSection: some View {
        Section(store.L("settings.update.section")) {
            updateHeaderRows
            updateCheckDetails
            updateDownloadDetails
            updateErrorDetails
            updateActionButtons
            updateLastInstallDetails
        }
    }

    @ViewBuilder
    private var updateHeaderRows: some View {
        if let status = store.updateStatus {
            HStack(alignment: .firstTextBaseline) {
                Text(store.L("settings.update.current_version"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(status.currentVersion)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(store.L("settings.update.state"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(store.localizedUpdateState(status.state))
                    .foregroundStyle(updateStateColor(status.state))
            }
        } else if store.connectionState != .connected {
            Text(store.L("settings.update.daemon_offline"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text(store.L("settings.update.no_status"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var updateCheckDetails: some View {
        if let check = store.effectiveUpdateCheck {
            if check.updateAvailable {
                Text(store.Lf("settings.update.latest_version_fmt", check.latestVersion))
            } else {
                Text(store.L("settings.update.up_to_date"))
                    .foregroundStyle(.secondary)
            }
            if let title = check.title, !title.isEmpty {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let notes = check.notes, !notes.isEmpty {
                // Release notes are rendered as plain truncated text only, never HTML.
                Text(notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
            }
            if !check.publisherVerified {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(store.L(check.checksumVerified
                                 ? "settings.update.publisher_not_verified"
                                 : "settings.update.publisher_not_configured"))
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.orange)
            }
            if let assetError = check.assetError {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "xmark.octagon.fill")
                    Text(store.localizedUpdateErrorInfo(assetError))
                        .lineLimit(3)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var updateDownloadDetails: some View {
        if let download = store.updateStatus?.download {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(max(0, min(100, download.percent))), total: 100)
                HStack {
                    Text(store.Lf("settings.update.progress_fmt", download.percent))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let downloadState = download.state, !downloadState.isEmpty {
                        Text(store.localizedUpdateDownloadState(downloadState))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var updateErrorDetails: some View {
        // Local action errors take priority over the daemon's last status error,
        // matching the Windows client so a fresh RPC failure is never hidden.
        if let rpcError = store.localizedUpdateError, !rpcError.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "xmark.octagon.fill")
                Text(rpcError)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.red)
        } else if let statusError = store.updateStatus?.error {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "xmark.octagon.fill")
                Text(store.localizedUpdateErrorInfo(statusError))
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var updateActionButtons: some View {
        HStack(spacing: 8) {
            Button(store.L("settings.update.check")) {
                Task { await store.checkForUpdates() }
            }
            .disabled(!canCheckForUpdates)

            Button(store.L("settings.update.download")) {
                Task { await store.downloadUpdate() }
            }
            .disabled(!canDownloadUpdate)

            if store.isUpdateDownloading {
                Button(store.L("settings.update.cancel")) {
                    Task { await store.cancelUpdate() }
                }
                .disabled(store.updateBusy)
            }

            Button(updateInstallButtonTitle) {
                Task { await store.installUpdate() }
            }
            .disabled(!canInstallUpdate)

            if store.isUpdateBusy {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var updateLastInstallDetails: some View {
        if let install = store.effectiveUpdateInstall {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(store.L("settings.update.last_install"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(store.localizedUpdateInstallStatus(install.status))
                }
                .font(.caption)
                if let message = install.message, !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.tail)
                }
                if install.manualInstallRequired {
                    Text(store.L("settings.update.manual_install_required"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if install.restartRequired {
                    Text(store.L("settings.update.restart_required"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let hint = install.commandHint, !hint.isEmpty {
                    Text(store.Lf("settings.update.command_hint_fmt", hint))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var canCheckForUpdates: Bool {
        guard store.connectionState == .connected, !store.isUpdateBusy else { return false }
        guard let state = store.updateStatus?.state else { return true }
        return state == "idle" || state == "ready" || state == "error"
    }

    private var canDownloadUpdate: Bool {
        guard store.connectionState == .connected, !store.isUpdateBusy else { return false }
        guard let check = store.effectiveUpdateCheck else { return false }
        return check.updateAvailable && check.asset != nil
    }

    private var canInstallUpdate: Bool {
        guard store.connectionState == .connected, !store.isUpdateBusy else { return false }
        return store.updateStatus?.staged?.verified == true
    }

    private var updateInstallButtonTitle: String {
        if canInstallUpdate,
           let status = store.effectiveUpdateInstall?.status,
           status == "installer_launched" {
            return store.L("settings.update.open_installer")
        }
        return store.L("settings.update.install")
    }

    private func updateStateColor(_ state: String) -> Color {
        switch state {
        case "ready":
            return .green
        case "error":
            return .red
        case "downloading", "checking", "installing":
            return .orange
        default:
            return .secondary
        }
    }
}
