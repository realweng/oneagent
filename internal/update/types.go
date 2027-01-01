package update

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"time"
)

const (
	SchemaVersion          = 1
	DefaultRepository      = "realweng/oneagent"
	MaxAPIResponseBytes    = 2 << 20
	MaxChecksumBytes       = 256 << 10
	MaxAssetBytes          = 300 << 20
	MaxReleaseNotesBytes   = 16 << 10
	MaxStateBytes          = 2 << 20
	MaxRedirects           = 10
	DefaultCheckTimeout    = 30 * time.Second
	DefaultAPITimeout      = 20 * time.Second
	DefaultDownloadTimeout = 10 * time.Minute
	DefaultStallTimeout    = 60 * time.Second
	DefaultProgressEvery   = 100 * time.Millisecond
)

const (
	ErrCodeCheckFailed       = "ERR_UPDATE_CHECK_FAILED"
	ErrCodeNoAsset           = "ERR_UPDATE_NO_ASSET"
	ErrCodeNoChecksum        = "ERR_UPDATE_NO_CHECKSUM"
	ErrCodeNotChecked        = "ERR_UPDATE_NOT_CHECKED"
	ErrCodeNotAvailable      = "ERR_UPDATE_NOT_AVAILABLE"
	ErrCodeDownloadFailed    = "ERR_UPDATE_DOWNLOAD_FAILED"
	ErrCodeChecksumMismatch  = "ERR_UPDATE_CHECKSUM_MISMATCH"
	ErrCodeBusy              = "ERR_UPDATE_BUSY"
	ErrCodeNotStaged         = "ERR_UPDATE_NOT_STAGED"
	ErrCodeUnsupported       = "ERR_UPDATE_UNSUPPORTED"
	ErrCodeInstallFailed     = "ERR_UPDATE_INSTALL_FAILED"
	ErrCodeCancelledExternal = "ERR_CANCELLED"
)

// Error is a stable update-subsystem error with a locale-independent code.
type Error struct {
	Code    string
	Message string
}

func (e *Error) Error() string { return e.Message }

func newError(code, message string) *Error { return &Error{Code: code, Message: message} }

func errorf(code, format string, args ...any) *Error {
	return &Error{Code: code, Message: fmt.Sprintf(format, args...)}
}

// CodeOf returns the stable error code of err, or "" when unknown.
func CodeOf(err error) string {
	var ue *Error
	if errors.As(err, &ue) && ue != nil {
		return ue.Code
	}
	if errors.Is(err, context.Canceled) {
		return ErrCodeCancelledExternal
	}
	return ""
}

func errorInfoOf(err error) *ErrorInfo {
	if err == nil {
		return nil
	}
	if code := CodeOf(err); code != "" {
		return &ErrorInfo{Code: code, Message: err.Error()}
	}
	return &ErrorInfo{Code: ErrCodeDownloadFailed, Message: "update operation failed"}
}

// ErrorInfo is the JSON shape used inside Status and CheckResult.
type ErrorInfo struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

// AssetInfo describes the selected platform artifact. The download URL is kept
// internal and persisted separately; clients never receive or supply URLs.
type AssetInfo struct {
	Name   string `json:"name"`
	Size   int64  `json:"size"`
	SHA256 string `json:"sha256"`
	Kind   string `json:"kind"`
}

// CheckResult is the result of update.check.
type CheckResult struct {
	UpdateAvailable   bool       `json:"update_available"`
	CurrentVersion    string     `json:"current_version"`
	LatestVersion     string     `json:"latest_version"`
	LatestTag         string     `json:"latest_tag"`
	Title             string     `json:"title,omitempty"`
	Notes             string     `json:"notes,omitempty"`
	PublishedAt       string     `json:"published_at,omitempty"`
	ReleaseURL        string     `json:"release_url,omitempty"`
	Prerelease        bool       `json:"prerelease"`
	Asset             *AssetInfo `json:"asset,omitempty"`
	AssetError        *ErrorInfo `json:"asset_error,omitempty"`
	ChecksumVerified  bool       `json:"checksum_verified"`
	PublisherVerified bool       `json:"publisher_verified"`
	CheckedAt         string     `json:"checked_at"`
}

// DownloadStatus reports asynchronous download progress.
type DownloadStatus struct {
	Version         string `json:"version,omitempty"`
	AssetName       string `json:"asset_name,omitempty"`
	BytesDownloaded int64  `json:"bytes_downloaded"`
	TotalBytes      int64  `json:"total_bytes"`
	Percent         int    `json:"percent"`
	State           string `json:"state,omitempty"`
}

// StagedArtifact is a downloaded, checksum-verified local artifact.
type StagedArtifact struct {
	Version  string `json:"version"`
	Tag      string `json:"tag"`
	Name     string `json:"name"`
	Path     string `json:"path"`
	Size     int64  `json:"size"`
	SHA256   string `json:"sha256"`
	Kind     string `json:"kind"`
	Verified bool   `json:"verified"`
}

// InstallResult is returned by update.install.
type InstallResult struct {
	Status                string `json:"status"`
	ManualInstallRequired bool   `json:"manual_install_required"`
	RestartRequired       bool   `json:"restart_required"`
	ArtifactPath          string `json:"artifact_path"`
	Version               string `json:"version"`
	CommandHint           string `json:"command_hint,omitempty"`
	Message               string `json:"message,omitempty"`
}

// Status is the authoritative state returned by update.status and push events.
type Status struct {
	CurrentVersion string          `json:"current_version"`
	Platform       string          `json:"platform"`
	Arch           string          `json:"arch"`
	Repository     string          `json:"repository"`
	State          string          `json:"state"`
	Check          *CheckResult    `json:"check,omitempty"`
	Download       *DownloadStatus `json:"download,omitempty"`
	Staged         *StagedArtifact `json:"staged,omitempty"`
	LastInstall    *InstallResult  `json:"last_install,omitempty"`
	Error          *ErrorInfo      `json:"error,omitempty"`
}

func cloneStatus(s Status) Status {
	out := s
	if s.Check != nil {
		c := *s.Check
		if s.Check.Asset != nil {
			a := *s.Check.Asset
			c.Asset = &a
		}
		if s.Check.AssetError != nil {
			e := *s.Check.AssetError
			c.AssetError = &e
		}
		out.Check = &c
	}
	if s.Download != nil {
		d := *s.Download
		out.Download = &d
	}
	if s.Staged != nil {
		a := *s.Staged
		out.Staged = &a
	}
	if s.LastInstall != nil {
		r := *s.LastInstall
		out.LastInstall = &r
	}
	if s.Error != nil {
		e := *s.Error
		out.Error = &e
	}
	return out
}

// CheckParams is the JSON parameter shape accepted by update.check.
type CheckParams struct {
	IncludePrerelease bool `json:"include_prerelease,omitempty"`
}

// Options configures a Service. Exported fields with test-injectable hooks keep
// the service deterministic without touching real networks or installers.
type Options struct {
	CurrentVersion string
	Repository     string
	Platform       string
	Arch           string
	DataDir        string
	CacheDir       string
	OSReleasePath  string
	Transport      http.RoundTripper
	Now            func() time.Time
	Env            func(string) string
	LookPath       func(string) (string, error)
	OpenFunc       func(opener, path string) error
	// OnState is called outside Service locks and may call Status(). It must
	// not synchronously call blocking Service methods (Check, StartDownload,
	// Cancel, Install, Close); schedule those on another goroutine.
	OnState      func(Status)
	StallTimeout time.Duration
	fsyncDirFn   func(string) error
	// verifyDownloadHashFn overrides the finalize hash verification in tests to
	// inject cancellation while the artifact is being re-verified.
	verifyDownloadHashFn func(context.Context, string, int64, string) error
}
