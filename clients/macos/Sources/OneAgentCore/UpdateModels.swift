import Foundation

/// Public Codable models mirroring the frozen Go JSON contract in
/// `internal/update/types.go` (design §8). Optional fields use Go `omitempty`
/// and are absent (never `null`) when empty, so every optional property is
/// Swift `Optional`.

public struct UpdateErrorInfo: Codable, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case code
        case message
    }
}

public struct UpdateAssetInfo: Codable, Equatable, Sendable {
    public let name: String
    public let size: Int64
    public let sha256: String
    public let kind: String

    public init(name: String, size: Int64, sha256: String, kind: String) {
        self.name = name
        self.size = size
        self.sha256 = sha256
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey {
        case name
        case size
        case sha256
        case kind
    }
}

public struct UpdateCheckResult: Codable, Equatable, Sendable {
    public let updateAvailable: Bool
    public let currentVersion: String
    public let latestVersion: String
    public let latestTag: String
    public let title: String?
    public let notes: String?
    public let publishedAt: String?
    public let releaseURL: String?
    public let prerelease: Bool
    public let asset: UpdateAssetInfo?
    public let assetError: UpdateErrorInfo?
    public let checksumVerified: Bool
    public let publisherVerified: Bool
    public let checkedAt: String

    public init(
        updateAvailable: Bool,
        currentVersion: String,
        latestVersion: String,
        latestTag: String,
        title: String? = nil,
        notes: String? = nil,
        publishedAt: String? = nil,
        releaseURL: String? = nil,
        prerelease: Bool,
        asset: UpdateAssetInfo? = nil,
        assetError: UpdateErrorInfo? = nil,
        checksumVerified: Bool,
        publisherVerified: Bool,
        checkedAt: String
    ) {
        self.updateAvailable = updateAvailable
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.latestTag = latestTag
        self.title = title
        self.notes = notes
        self.publishedAt = publishedAt
        self.releaseURL = releaseURL
        self.prerelease = prerelease
        self.asset = asset
        self.assetError = assetError
        self.checksumVerified = checksumVerified
        self.publisherVerified = publisherVerified
        self.checkedAt = checkedAt
    }

    enum CodingKeys: String, CodingKey {
        case updateAvailable = "update_available"
        case currentVersion = "current_version"
        case latestVersion = "latest_version"
        case latestTag = "latest_tag"
        case title
        case notes
        case publishedAt = "published_at"
        case releaseURL = "release_url"
        case prerelease
        case asset
        case assetError = "asset_error"
        case checksumVerified = "checksum_verified"
        case publisherVerified = "publisher_verified"
        case checkedAt = "checked_at"
    }
}

public struct UpdateDownloadStatus: Codable, Equatable, Sendable {
    public let version: String?
    public let assetName: String?
    public let bytesDownloaded: Int64
    public let totalBytes: Int64
    public let percent: Int
    public let state: String?

    public init(
        version: String? = nil,
        assetName: String? = nil,
        bytesDownloaded: Int64,
        totalBytes: Int64,
        percent: Int,
        state: String? = nil
    ) {
        self.version = version
        self.assetName = assetName
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
        self.percent = percent
        self.state = state
    }

    enum CodingKeys: String, CodingKey {
        case version
        case assetName = "asset_name"
        case bytesDownloaded = "bytes_downloaded"
        case totalBytes = "total_bytes"
        case percent
        case state
    }
}

public struct UpdateStagedArtifact: Codable, Equatable, Sendable {
    public let version: String
    public let tag: String
    public let name: String
    public let path: String
    public let size: Int64
    public let sha256: String
    public let kind: String
    public let verified: Bool

    public init(
        version: String,
        tag: String,
        name: String,
        path: String,
        size: Int64,
        sha256: String,
        kind: String,
        verified: Bool
    ) {
        self.version = version
        self.tag = tag
        self.name = name
        self.path = path
        self.size = size
        self.sha256 = sha256
        self.kind = kind
        self.verified = verified
    }

    enum CodingKeys: String, CodingKey {
        case version
        case tag
        case name
        case path
        case size
        case sha256
        case kind
        case verified
    }
}

public struct UpdateInstallResult: Codable, Equatable, Sendable {
    public let status: String
    public let manualInstallRequired: Bool
    public let restartRequired: Bool
    public let artifactPath: String
    public let version: String
    public let commandHint: String?
    public let message: String?

    public init(
        status: String,
        manualInstallRequired: Bool,
        restartRequired: Bool,
        artifactPath: String,
        version: String,
        commandHint: String? = nil,
        message: String? = nil
    ) {
        self.status = status
        self.manualInstallRequired = manualInstallRequired
        self.restartRequired = restartRequired
        self.artifactPath = artifactPath
        self.version = version
        self.commandHint = commandHint
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case status
        case manualInstallRequired = "manual_install_required"
        case restartRequired = "restart_required"
        case artifactPath = "artifact_path"
        case version
        case commandHint = "command_hint"
        case message
    }
}

public struct UpdateStatus: Codable, Equatable, Sendable {
    public let currentVersion: String
    public let platform: String
    public let arch: String
    public let repository: String
    public let state: String
    public let check: UpdateCheckResult?
    public let download: UpdateDownloadStatus?
    public let staged: UpdateStagedArtifact?
    public let lastInstall: UpdateInstallResult?
    public let error: UpdateErrorInfo?

    public init(
        currentVersion: String,
        platform: String,
        arch: String,
        repository: String,
        state: String,
        check: UpdateCheckResult? = nil,
        download: UpdateDownloadStatus? = nil,
        staged: UpdateStagedArtifact? = nil,
        lastInstall: UpdateInstallResult? = nil,
        error: UpdateErrorInfo? = nil
    ) {
        self.currentVersion = currentVersion
        self.platform = platform
        self.arch = arch
        self.repository = repository
        self.state = state
        self.check = check
        self.download = download
        self.staged = staged
        self.lastInstall = lastInstall
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case currentVersion = "current_version"
        case platform
        case arch
        case repository
        case state
        case check
        case download
        case staged
        case lastInstall = "last_install"
        case error
    }
}
