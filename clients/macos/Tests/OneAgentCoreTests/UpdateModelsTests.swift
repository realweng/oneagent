import Foundation
import XCTest
@testable import OneAgentCore

final class UpdateModelsTests: XCTestCase {
    private let decoder = JSONDecoder()

    func testDecodeIdleStatusWithoutOptionalFields() throws {
        let json = #"""
        {
          "current_version": "0.1.0",
          "platform": "darwin",
          "arch": "arm64",
          "repository": "realweng/oneagent",
          "state": "idle"
        }
        """#
        let status = try decoder.decode(UpdateStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.currentVersion, "0.1.0")
        XCTAssertEqual(status.platform, "darwin")
        XCTAssertEqual(status.arch, "arm64")
        XCTAssertEqual(status.repository, "realweng/oneagent")
        XCTAssertEqual(status.state, "idle")
        XCTAssertNil(status.check)
        XCTAssertNil(status.download)
        XCTAssertNil(status.staged)
        XCTAssertNil(status.lastInstall)
        XCTAssertNil(status.error)
    }

    func testDecodeCheckResultWithAsset() throws {
        let json = #"""
        {
          "update_available": true,
          "current_version": "0.1.0",
          "latest_version": "0.2.0",
          "latest_tag": "v0.2.0",
          "title": "OneAgent 0.2.0",
          "notes": "sanitized release notes",
          "published_at": "2027-01-01T00:00:00Z",
          "release_url": "https://github.com/realweng/oneagent/releases/tag/v0.2.0",
          "prerelease": false,
          "asset": {
            "name": "OneAgent-0.2.0-macos-arm64.dmg",
            "size": 123456,
            "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            "kind": "dmg"
          },
          "checksum_verified": true,
          "publisher_verified": false,
          "checked_at": "2027-01-01T00:00:00Z"
        }
        """#
        let result = try decoder.decode(UpdateCheckResult.self, from: Data(json.utf8))
        XCTAssertTrue(result.updateAvailable)
        XCTAssertEqual(result.currentVersion, "0.1.0")
        XCTAssertEqual(result.latestVersion, "0.2.0")
        XCTAssertEqual(result.latestTag, "v0.2.0")
        XCTAssertEqual(result.title, "OneAgent 0.2.0")
        XCTAssertEqual(result.notes, "sanitized release notes")
        XCTAssertEqual(result.publishedAt, "2027-01-01T00:00:00Z")
        XCTAssertEqual(result.releaseURL, "https://github.com/realweng/oneagent/releases/tag/v0.2.0")
        XCTAssertFalse(result.prerelease)
        XCTAssertEqual(result.asset, UpdateAssetInfo(
            name: "OneAgent-0.2.0-macos-arm64.dmg",
            size: 123456,
            sha256: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            kind: "dmg"
        ))
        XCTAssertNil(result.assetError)
        XCTAssertTrue(result.checksumVerified)
        XCTAssertFalse(result.publisherVerified)
        XCTAssertEqual(result.checkedAt, "2027-01-01T00:00:00Z")
    }

    func testDecodeCheckResultWithAssetErrorAndNoAsset() throws {
        let json = #"""
        {
          "update_available": true,
          "current_version": "0.1.0",
          "latest_version": "0.2.0",
          "latest_tag": "v0.2.0",
          "prerelease": false,
          "asset_error": {
            "code": "ERR_UPDATE_NO_ASSET",
            "message": "no release asset matched darwin/arm64"
          },
          "checksum_verified": false,
          "publisher_verified": false,
          "checked_at": "2027-01-01T00:00:00Z"
        }
        """#
        let result = try decoder.decode(UpdateCheckResult.self, from: Data(json.utf8))
        XCTAssertTrue(result.updateAvailable)
        XCTAssertNil(result.title)
        XCTAssertNil(result.notes)
        XCTAssertNil(result.publishedAt)
        XCTAssertNil(result.releaseURL)
        XCTAssertNil(result.asset)
        XCTAssertEqual(result.assetError, UpdateErrorInfo(
            code: "ERR_UPDATE_NO_ASSET",
            message: "no release asset matched darwin/arm64"
        ))
        XCTAssertFalse(result.checksumVerified)
        XCTAssertFalse(result.publisherVerified)
    }

    func testDecodeReadyStatusWithDownloadStagedAndLastInstall() throws {
        let json = #"""
        {
          "current_version": "0.1.0",
          "platform": "darwin",
          "arch": "arm64",
          "repository": "realweng/oneagent",
          "state": "ready",
          "check": {
            "update_available": true,
            "current_version": "0.1.0",
            "latest_version": "0.2.0",
            "latest_tag": "v0.2.0",
            "prerelease": false,
            "asset": {
              "name": "OneAgent-0.2.0-macos-arm64.dmg",
              "size": 123456,
              "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
              "kind": "dmg"
            },
            "checksum_verified": true,
            "publisher_verified": false,
            "checked_at": "2027-01-01T00:00:00Z"
          },
          "download": {
            "version": "0.2.0",
            "asset_name": "OneAgent-0.2.0-macos-arm64.dmg",
            "bytes_downloaded": 123456,
            "total_bytes": 123456,
            "percent": 100,
            "state": "ready"
          },
          "staged": {
            "version": "0.2.0",
            "tag": "v0.2.0",
            "name": "OneAgent-0.2.0-macos-arm64.dmg",
            "path": "/absolute/cache/path",
            "size": 123456,
            "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            "kind": "dmg",
            "verified": true
          },
          "last_install": {
            "status": "staged",
            "manual_install_required": true,
            "restart_required": false,
            "artifact_path": "/absolute/cache/path",
            "version": "0.2.0",
            "message": "installer staged"
          }
        }
        """#
        let status = try decoder.decode(UpdateStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.state, "ready")
        XCTAssertEqual(status.check?.latestVersion, "0.2.0")
        XCTAssertEqual(status.download, UpdateDownloadStatus(
            version: "0.2.0",
            assetName: "OneAgent-0.2.0-macos-arm64.dmg",
            bytesDownloaded: 123456,
            totalBytes: 123456,
            percent: 100,
            state: "ready"
        ))
        XCTAssertEqual(status.staged, UpdateStagedArtifact(
            version: "0.2.0",
            tag: "v0.2.0",
            name: "OneAgent-0.2.0-macos-arm64.dmg",
            path: "/absolute/cache/path",
            size: 123456,
            sha256: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            kind: "dmg",
            verified: true
        ))
        XCTAssertEqual(status.lastInstall, UpdateInstallResult(
            status: "staged",
            manualInstallRequired: true,
            restartRequired: false,
            artifactPath: "/absolute/cache/path",
            version: "0.2.0",
            commandHint: nil,
            message: "installer staged"
        ))
        XCTAssertNil(status.error)
    }

    func testDecodeInstallResultWithAndWithoutCommandHint() throws {
        let withHintJSON = #"""
        {
          "status": "installer_launched",
          "manual_install_required": true,
          "restart_required": false,
          "artifact_path": "/absolute/cache/path",
          "version": "0.2.0",
          "command_hint": "sudo apt install '/absolute/cache/path'",
          "message": "..."
        }
        """#
        let withHint = try decoder.decode(UpdateInstallResult.self, from: Data(withHintJSON.utf8))
        XCTAssertEqual(withHint.status, "installer_launched")
        XCTAssertTrue(withHint.manualInstallRequired)
        XCTAssertFalse(withHint.restartRequired)
        XCTAssertEqual(withHint.artifactPath, "/absolute/cache/path")
        XCTAssertEqual(withHint.version, "0.2.0")
        XCTAssertEqual(withHint.commandHint, "sudo apt install '/absolute/cache/path'")
        XCTAssertEqual(withHint.message, "...")

        let withoutHintJSON = #"""
        {
          "status": "staged",
          "manual_install_required": true,
          "restart_required": false,
          "artifact_path": "/absolute/cache/path",
          "version": "0.2.0"
        }
        """#
        let withoutHint = try decoder.decode(UpdateInstallResult.self, from: Data(withoutHintJSON.utf8))
        XCTAssertEqual(withoutHint.status, "staged")
        XCTAssertTrue(withoutHint.manualInstallRequired)
        XCTAssertFalse(withoutHint.restartRequired)
        XCTAssertNil(withoutHint.commandHint)
        XCTAssertNil(withoutHint.message)
    }

    func testEncodeOmitsNilOptionalFields() throws {
        let status = UpdateStatus(
            currentVersion: "0.1.0",
            platform: "darwin",
            arch: "arm64",
            repository: "realweng/oneagent",
            state: "idle"
        )
        let data = try JSONEncoder().encode(status)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(obj["check"])
        XCTAssertNil(obj["download"])
        XCTAssertNil(obj["staged"])
        XCTAssertNil(obj["last_install"])
        XCTAssertNil(obj["error"])
        XCTAssertNil(obj["lastInstall"])
        let roundTrip = try decoder.decode(UpdateStatus.self, from: data)
        XCTAssertEqual(roundTrip, status)
    }

    func testDecodeSharedContractFixtures() throws {
        // Decode the same golden JSON fixtures that the Go update module freezes.
        var repoRoot = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 {
            repoRoot.deleteLastPathComponent()
        }
        let fixtures = repoRoot.appendingPathComponent("internal/update/testdata", isDirectory: true)

        let idle = try decoder.decode(
            UpdateStatus.self,
            from: Data(contentsOf: fixtures.appendingPathComponent("contract_idle_status.json"))
        )
        XCTAssertEqual(idle.state, "idle")
        XCTAssertNil(idle.check)
        XCTAssertNil(idle.download)
        XCTAssertNil(idle.staged)
        XCTAssertNil(idle.lastInstall)

        let ready = try decoder.decode(
            UpdateStatus.self,
            from: Data(contentsOf: fixtures.appendingPathComponent("contract_ready_status.json"))
        )
        XCTAssertEqual(ready.state, "ready")
        XCTAssertEqual(ready.check?.latestVersion, "0.2.0")
        XCTAssertEqual(ready.check?.publisherVerified, false)
        XCTAssertEqual(ready.download?.percent, 100)
        XCTAssertEqual(ready.staged?.verified, true)
        XCTAssertEqual(ready.lastInstall?.status, "installer_launched")

        let checkWithAsset = try decoder.decode(
            UpdateCheckResult.self,
            from: Data(contentsOf: fixtures.appendingPathComponent("contract_check_with_asset.json"))
        )
        XCTAssertTrue(checkWithAsset.updateAvailable)
        XCTAssertEqual(checkWithAsset.asset?.kind, "dmg")
        XCTAssertFalse(checkWithAsset.publisherVerified)

        let checkAssetError = try decoder.decode(
            UpdateCheckResult.self,
            from: Data(contentsOf: fixtures.appendingPathComponent("contract_check_asset_error.json"))
        )
        XCTAssertNil(checkAssetError.asset)
        XCTAssertEqual(checkAssetError.assetError?.code, "ERR_UPDATE_NO_ASSET")

        let installWithHint = try decoder.decode(
            UpdateInstallResult.self,
            from: Data(contentsOf: fixtures.appendingPathComponent("contract_install_with_hint.json"))
        )
        XCTAssertEqual(installWithHint.commandHint, "sudo apt install '/tmp/cache/v0.2.0/oneagent_0.2.0-1_amd64.deb'")

        let installWithoutHint = try decoder.decode(
            UpdateInstallResult.self,
            from: Data(contentsOf: fixtures.appendingPathComponent("contract_install_without_hint.json"))
        )
        XCTAssertNil(installWithoutHint.commandHint)
        XCTAssertEqual(installWithoutHint.status, "installer_launched")
    }
}
