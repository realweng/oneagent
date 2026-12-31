import Foundation
import XCTest
@testable import OneAgentCore

final class InMemorySecretBackend: SecretBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func read(service: String, account: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage["\(service)|\(account)"]
    }

    func write(service: String, account: String, value: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage["\(service)|\(account)"] = value
    }

    func remove(service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: "\(service)|\(account)")
    }
}


final class FailingSecretBackend: SecretBackend, @unchecked Sendable {
    func read(service: String, account: String) throws -> String? {
        throw SecretStoreError.keychainFailure(-25308) // errSecInteractionNotAllowed
    }

    func write(service: String, account: String, value: String) throws {
        throw SecretStoreError.keychainFailure(-25308)
    }

    func remove(service: String, account: String) throws {
        throw SecretStoreError.keychainFailure(-25308)
    }
}

final class SecretStoreTests: XCTestCase {
    func testEnvSecretCRUDValidationAndOnDemandLoad() throws {
        let backend = InMemorySecretBackend()
        let store = SecretStore(service: "test.service", backend: backend)
        let secretA = "{{SECRET_8n6w0tsc}}"
        let secretB = "{{SECRET_1kd7a9bx}}"

        try store.storeEnvSecret(envName: "ANTHROPIC_API_KEY", value: secretA)
        try store.storeEnvSecret(envName: "GITHUB_TOKEN", value: secretB)
        XCTAssertTrue(store.hasEnvSecret(envName: "ANTHROPIC_API_KEY"))
        XCTAssertEqual(try store.loadEnvSecret(envName: "ANTHROPIC_API_KEY"), secretA)

        let env = try store.secretEnv(for: ["GITHUB_TOKEN", "ANTHROPIC_API_KEY", "GITHUB_TOKEN", " "])
        XCTAssertEqual(env, ["ANTHROPIC_API_KEY": secretA, "GITHUB_TOKEN": secretB])

        // Missing secret fails closed and its description never includes any secret value.
        do {
            _ = try store.loadEnvSecret(envName: "MISSING_KEY")
            XCTFail("expected secretMissing")
        } catch let err as SecretStoreError {
            XCTAssertEqual(err, .secretMissing("MISSING_KEY"))
            XCTAssertEqual(err.errorCode, "ERR_SECRET_MISSING")
            XCTAssertFalse(err.localizedDescription.contains(secretA))
            XCTAssertFalse(err.localizedDescription.contains(secretB))
        }

        // Update overwrites existing Keychain item.
        let rotated = "{{SECRET_x1x3tt5z}}"
        try store.storeEnvSecret(envName: "ANTHROPIC_API_KEY", value: rotated)
        XCTAssertEqual(try store.loadEnvSecret(envName: "ANTHROPIC_API_KEY"), rotated)

        try store.deleteEnvSecret(envName: "GITHUB_TOKEN")
        XCTAssertFalse(store.hasEnvSecret(envName: "GITHUB_TOKEN"))
        XCTAssertThrowsError(try store.secretEnv(for: ["ANTHROPIC_API_KEY", "GITHUB_TOKEN"])) { error in
            guard case SecretStoreError.secretMissing(let name) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(name, "GITHUB_TOKEN")
            XCTAssertFalse(error.localizedDescription.contains(rotated))
        }

        // Env-name validation blocks reserved names, malformed names, empty and oversize values.
        for bad in ["", "1INVALID", "BAD-NAME", "bad name", "ONEAGENT_DEBUG", "ONEAGENT_SECRET_KEY"] {
            XCTAssertThrowsError(try store.storeEnvSecret(envName: bad, value: "x")) { error in
                guard case SecretStoreError.invalidEnvName = error else {
                    return XCTFail("expected invalidEnvName for \(bad), got \(error)")
                }
            }
            XCTAssertFalse(SecretStore.isValidEnvName(bad))
        }
        XCTAssertThrowsError(try store.storeEnvSecret(envName: "API_TOKEN", value: "")) { error in
            guard case SecretStoreError.emptyValue = error else { return XCTFail("expected emptyValue") }
            XCTAssertFalse(error.localizedDescription.contains(secretA))
        }
        XCTAssertThrowsError(try store.storeEnvSecret(envName: "API_TOKEN", value: String(repeating: "x", count: 64 * 1024 + 1))) { error in
            guard case SecretStoreError.valueTooLarge = error else { return XCTFail("expected valueTooLarge") }
        }
        XCTAssertThrowsError(try store.storeEnvSecret(envName: "API_TOKEN", value: "abc\0def")) { error in
            guard case SecretStoreError.containsNUL(let name) = error else {
                return XCTFail("expected containsNUL, got \(error)")
            }
            XCTAssertEqual(name, "API_TOKEN")
            XCTAssertEqual((error as? SecretStoreError)?.errorCode, "ERR_INVALID_PARAMS")
            XCTAssertTrue(error.localizedDescription.contains("NUL"))
        }
    }

    func testKeychainPresenceChecksPropagateBackendErrors() throws {
        let store = SecretStore(service: "test.service", backend: FailingSecretBackend())
        XCTAssertThrowsError(try store.envSecretExists(envName: "API_TOKEN")) { error in
            guard case SecretStoreError.keychainFailure(let status) = error else {
                return XCTFail("expected keychainFailure, got \(error)")
            }
            XCTAssertEqual(status, -25308)
            XCTAssertEqual((error as? SecretStoreError)?.errorCode, "ERR_INTERNAL")
        }
        XCTAssertThrowsError(try store.credentialExists(account: SecretStore.sshLeaseTokenAccount)) { error in
            guard case SecretStoreError.keychainFailure = error else {
                return XCTFail("expected keychainFailure, got \(error)")
            }
        }
        // Non-throwing convenience wrappers collapse errors to false; WorkbenchStore uses the
        // throwing variants so transient Keychain failures never drop configured secret names.
        XCTAssertFalse(store.hasEnvSecret(envName: "API_TOKEN"))
        XCTAssertFalse(store.hasCredential(account: SecretStore.sshLeaseTokenAccount))
    }

    func testNamedCredentialsForSSHLeaseToken() throws {
        let backend = InMemorySecretBackend()
        let store = SecretStore(service: "test.service", backend: backend)
        let lease = "{{SECRET_22v0k2un}}"
        try store.storeCredential(account: SecretStore.sshLeaseTokenAccount, value: lease)
        XCTAssertTrue(store.hasCredential(account: SecretStore.sshLeaseTokenAccount))
        XCTAssertEqual(try store.loadCredential(account: SecretStore.sshLeaseTokenAccount), lease)
        try store.deleteCredential(account: SecretStore.sshLeaseTokenAccount)
        XCTAssertFalse(store.hasCredential(account: SecretStore.sshLeaseTokenAccount))
        XCTAssertThrowsError(try store.loadCredential(account: SecretStore.sshLeaseTokenAccount)) { error in
            guard case SecretStoreError.secretMissing = error else { return XCTFail("expected secretMissing") }
            XCTAssertEqual((error as? SecretStoreError)?.errorCode, "ERR_SECRET_MISSING")
        }
        for bad in ["", "1bad", "bad key", "../escape", "a..b"] {
            XCTAssertFalse(SecretStore.isValidAccountKey(bad))
            XCTAssertThrowsError(try store.storeCredential(account: bad, value: lease))
        }
        XCTAssertTrue(SecretStore.isValidAccountKey("ssh.lease_token"))
    }

    func testDiagnosticsRedactsSecretValuesAndMaskNeverEchoesPlaintext() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oneagent-secret-diag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            Diagnostics.close()
            try? FileManager.default.removeItem(at: dir)
        }
        Diagnostics.configure(enabled: true, dataDir: dir, fileName: "secret-test.jsonl")
        let rawSecret = "supersecretvalue123"
        let leaseToken = "oal_0123456789abcdef0123456789abcdef"
        Diagnostics.recordEvent(
            layer: "macos.secret",
            op: "secret.inject",
            traceID: "trc_secret_test",
            extra: [
                "secret_env": "API_TOKEN=\(rawSecret)",
                "api_key": rawSecret,
                "lease_token": leaseToken,
                "note": "injected env name=API_TOKEN",
            ]
        )
        Diagnostics.close()

        let file = dir.appendingPathComponent("logs/secret-test.jsonl")
        let contents = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(contents.contains(rawSecret), "diagnostics leaked secret value: \(contents)")
        XCTAssertFalse(contents.contains(leaseToken), "diagnostics leaked lease token: \(contents)")
        XCTAssertTrue(contents.contains("[REDACTED len="))
        XCTAssertTrue(contents.contains("API_TOKEN"))

        let masked = Diagnostics.maskSecret(rawSecret)
        XCTAssertEqual(masked, "[REDACTED len=\(rawSecret.utf8.count)]")
        XCTAssertFalse(masked.contains(rawSecret))
    }
}

final class PhaseCUDSTests: XCTestCase {
    private func makeShortTempDir() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/oa-phasec-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testSkillLockAndSSHBridgeRPCsEndToEnd() async throws {
        let dir = try makeShortTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = RuntimePaths(dataDir: dir)
        let launcher = DaemonLauncher(paths: paths, autoRestart: false)
        guard launcher.resolveDaemonBinary() != nil else {
            XCTFail("bin/darwin/oneagent not found; run `make build-darwin` before running Swift UDS tests")
            return
        }
        defer { launcher.stop() }

        _ = try launcher.ensureRunning(timeoutSeconds: 5.0)
        let bootToken = try launcher.readVerifiedBootToken()
        let client = try UDSIPCClient(socketPath: paths.socketPath, bootToken: bootToken)
        defer { client.close() }

        let workspaceDir = dir.appendingPathComponent("ws", isDirectory: true)
        let skillDir = workspaceDir.appendingPathComponent(".oneagent/skills/demo", isDirectory: true)
        try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
        let skillFile = skillDir.appendingPathComponent("SKILL.md")
        try "# demo skill\n".write(to: skillFile, atomically: true, encoding: .utf8)

        let ws = try await client.addWorkspace(name: "phase-c", rootPath: workspaceDir.path)
        XCTAssertEqual(ws.name, "phase-c")

        // 1. Unlocked workspace status.
        let initial = try await client.skillStatus(workspacePath: workspaceDir.path)
        XCTAssertFalse(initial.locked)
        XCTAssertTrue(initial.valid)
        XCTAssertEqual(initial.fileCount, 0)
        XCTAssertTrue(initial.lockPath.hasSuffix("skills.lock.json"))

        // 1b. Verify on an unlocked workspace reports not-locked instead of an internal error.
        let unlockedVerify = try await client.skillVerify(workspacePath: workspaceDir.path)
        XCTAssertFalse(unlockedVerify.locked)
        XCTAssertTrue(unlockedVerify.valid)
        XCTAssertEqual(unlockedVerify.fileCount, 0)

        // 2. Lock skills generates per-file sha256 lockfile and returns verified status.
        let locked = try await client.skillLock(workspacePath: workspaceDir.path)
        XCTAssertTrue(locked.status.locked)
        XCTAssertTrue(locked.status.valid)
        XCTAssertEqual(locked.status.fileCount, 1)
        XCTAssertEqual(locked.status.root, ".oneagent/skills")
        XCTAssertTrue(FileManager.default.fileExists(atPath: locked.status.lockPath))

        // 3. Verify passes on unchanged files.
        let verified = try await client.skillVerify(workspacePath: workspaceDir.path)
        XCTAssertTrue(verified.locked)
        XCTAssertTrue(verified.valid)
        XCTAssertEqual(verified.fileCount, 1)

        // 4. Tampering with a pinned skill yields ERR_SKILL_HASH_MISMATCH and drift listing.
        try "# tampered\n".write(to: skillFile, atomically: true, encoding: .utf8)
        do {
            _ = try await client.skillVerify(workspacePath: workspaceDir.path)
            XCTFail("expected ERR_SKILL_HASH_MISMATCH")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_SKILL_HASH_MISMATCH")
        }
        let drifted = try await client.skillStatus(workspacePath: workspaceDir.path)
        XCTAssertTrue(drifted.locked)
        XCTAssertFalse(drifted.valid)
        XCTAssertTrue(drifted.driftFiles?.contains(".oneagent/skills/demo/SKILL.md") == true)

        // 5. Re-locking restores a valid pinned state.
        let relocked = try await client.skillLock(workspacePath: workspaceDir.path)
        XCTAssertTrue(relocked.status.valid)

        // 6. ssh.call validates request fields before touching ApprovalEngine or spawning ssh.
        do {
            _ = try await client.sshCall(
                host: "invalid host with spaces",
                leaseToken: "{{SECRET_s3ygve1t}}",
                method: "ping"
            )
            XCTFail("expected ERR_INVALID_PARAMS")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_INVALID_PARAMS")
        }
        do {
            _ = try await client.sshCall(
                host: "devbox.example.com",
                leaseToken: "short",
                method: "ping"
            )
            XCTFail("expected ERR_INVALID_PARAMS for malformed lease token")
        } catch let err as IPCError {
            XCTAssertEqual(err.errorCode, "ERR_INVALID_PARAMS")
        }

        try await client.shutdownDaemon()
    }
}
