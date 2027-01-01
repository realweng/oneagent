package update

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"oneagent/internal/diag"
)

var (
	errUserCanceled    = errors.New("user canceled download")
	errDownloadTimeout = errors.New("download timed out")
	errStalled         = errors.New("download stalled")
)

type persistedState struct {
	SchemaVersion  int             `json:"schema_version"`
	Repository     string          `json:"repository"`
	CurrentVersion string          `json:"current_version"`
	ETag           string          `json:"etag,omitempty"`
	Check          *CheckResult    `json:"check,omitempty"`
	AssetURL       string          `json:"asset_url,omitempty"`
	Staged         *StagedArtifact `json:"staged,omitempty"`
	LastInstall    *InstallResult  `json:"last_install,omitempty"`
}

func cloneCheckResult(c CheckResult) CheckResult {
	cloned := cloneStatus(Status{Check: &c})
	if cloned.Check == nil {
		return CheckResult{}
	}
	return *cloned.Check
}

// Service owns the shared update state machine, persistence, and hand-off.
type Service struct {
	opts    Options
	clients *httpClients

	baseCtx    context.Context
	baseCancel context.CancelFunc

	mu           sync.Mutex
	status       Status
	etag         string
	etagCheck    *CheckResult
	etagAssetURL string
	assetURL     string
	nextGen      uint64
	downloadGen  uint64
	cancelDown   context.CancelCauseFunc
	downloadDone chan struct{}
	wg           sync.WaitGroup
	checking     bool
	downloading  bool
	installing   bool
	closed       bool
}

// NewService constructs a Service and loads validated persisted state. It
// performs no network I/O.
func NewService(opts Options) (*Service, error) {
	if opts.Platform == "" {
		opts.Platform = runtime.GOOS
	}
	opts.Platform = strings.ToLower(strings.TrimSpace(opts.Platform))
	arch, _ := normalizeArch(opts.Arch)
	if arch == "" {
		arch = strings.ToLower(strings.TrimSpace(opts.Arch))
	}
	if arch == "" {
		arch, _ = normalizeArch(runtime.GOARCH)
	}
	if arch == "" {
		arch = strings.ToLower(runtime.GOARCH)
	}
	opts.Arch = arch
	if opts.Repository == "" {
		opts.Repository = DefaultRepository
	}
	if !ValidateRepositorySlug(opts.Repository) {
		return nil, newError(ErrCodeCheckFailed, "invalid update repository")
	}
	if opts.Env == nil {
		opts.Env = os.Getenv
	}
	if opts.CacheDir == "" {
		opts.CacheDir = defaultCacheDir(opts.Platform, opts.DataDir, opts.Env)
	}
	if opts.CacheDir == "" {
		return nil, newError(ErrCodeCheckFailed, "update cache directory is required")
	}
	if opts.Now == nil {
		opts.Now = time.Now
	}
	if opts.LookPath == nil {
		opts.LookPath = exec.LookPath
	}
	if opts.StallTimeout <= 0 {
		opts.StallTimeout = DefaultStallTimeout
	}
	if opts.fsyncDirFn == nil {
		opts.fsyncDirFn = fsyncDir
	}
	opts.CurrentVersion = strings.TrimSpace(opts.CurrentVersion)

	baseCtx, baseCancel := context.WithCancel(context.Background())
	s := &Service{
		opts:       opts,
		clients:    newHTTPClients(opts),
		baseCtx:    baseCtx,
		baseCancel: baseCancel,
		status: Status{
			CurrentVersion: opts.CurrentVersion,
			Platform:       opts.Platform,
			Arch:           opts.Arch,
			Repository:     opts.Repository,
			State:          "idle",
		},
	}
	s.loadState()
	return s, nil
}

func (s *Service) syncDir(path string) error {
	if s.opts.fsyncDirFn != nil {
		return s.opts.fsyncDirFn(path)
	}
	return fsyncDir(path)
}

func (s *Service) verifyDownloadHash(ctx context.Context, path string, expectedSize int64, expectedSHA string) error {
	if s.opts.verifyDownloadHashFn != nil {
		return s.opts.verifyDownloadHashFn(ctx, path, expectedSize, expectedSHA)
	}
	return verifyFileHashCtx(ctx, path, expectedSize, expectedSHA)
}

func (s *Service) isClosed() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.closed
}

func (s *Service) notify(snapshot Status) {
	if s.opts.OnState != nil {
		s.opts.OnState(snapshot)
	}
}

// Status returns a deep copy of the current status.
func (s *Service) Status() Status {
	s.mu.Lock()
	defer s.mu.Unlock()
	return cloneStatus(s.status)
}

// Close cancels in-flight work and waits for the download goroutine to exit.
// A concurrent second Close returns immediately; the daemon owns a single
// deferred Close in normal use.
func (s *Service) Close() {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.closed = true
	cancel := s.cancelDown
	s.mu.Unlock()
	if cancel != nil {
		cancel(errUserCanceled)
	}
	s.baseCancel()
	s.wg.Wait()
}

// Check fetches the latest GitHub Release and resolves the platform asset.
func (s *Service) Check(ctx context.Context, params CheckParams) (CheckResult, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return CheckResult{}, newError(ErrCodeBusy, "update service is closed")
	}
	if s.checking || s.downloading || s.installing {
		s.mu.Unlock()
		return CheckResult{}, newError(ErrCodeBusy, "another update operation is in progress")
	}
	s.checking = true
	s.status.State = "checking"
	s.status.Error = nil
	etagForRequest := ""
	if !params.IncludePrerelease && s.etag != "" && s.etagCheck != nil {
		etagForRequest = s.etag
	}
	startSnap := cloneStatus(s.status)
	s.mu.Unlock()
	s.notify(startSnap)

	checkCtx, cancel := context.WithTimeout(s.baseCtx, DefaultCheckTimeout)
	stop := context.AfterFunc(ctx, cancel)
	defer func() {
		stop()
		cancel()
	}()
	end := diag.StartSpan(checkCtx, "update", "check")
	fail := func(err error) (CheckResult, error) {
		if err == nil {
			err = newError(ErrCodeCheckFailed, "update check failed")
		}
		if errors.Is(checkCtx.Err(), context.Canceled) && CodeOf(err) != ErrCodeCancelledExternal {
			err = newError(ErrCodeCancelledExternal, "update check cancelled")
		}
		info := errorInfoOf(err)
		s.mu.Lock()
		s.checking = false
		if !s.closed {
			s.status.Error = info
			s.status.State = "error"
		}
		snap := cloneStatus(s.status)
		notify := !s.closed
		s.mu.Unlock()
		if notify {
			s.notify(snap)
		}
		end(slog.String("err_code", info.Code))
		return CheckResult{}, err
	}

	currentVer, err := ParseCurrentVersion(s.opts.CurrentVersion)
	if err != nil {
		return fail(err)
	}
	rel, newETag, notModified, err := s.fetchRelease(checkCtx, params.IncludePrerelease, etagForRequest)
	if err != nil {
		return fail(err)
	}
	nowText := s.opts.Now().UTC().Format(time.RFC3339)
	var result CheckResult
	assetURL := ""
	if notModified {
		s.mu.Lock()
		var cp CheckResult
		haveCached := false
		if s.etagCheck != nil {
			cp = cloneCheckResult(*s.etagCheck)
			haveCached = true
		}
		assetURL = s.etagAssetURL
		s.mu.Unlock()
		if !haveCached {
			return fail(newError(ErrCodeCheckFailed, "cached check result unavailable"))
		}
		cp.CheckedAt = nowText
		result = cp
	} else {
		ver, versionText, verr := parseReleaseVersion(rel)
		if verr != nil {
			return fail(verr)
		}
		result = CheckResult{
			UpdateAvailable:   CompareVersions(ver, currentVer) > 0,
			CurrentVersion:    s.opts.CurrentVersion,
			LatestVersion:     versionText,
			LatestTag:         rel.TagName,
			Title:             sanitizeText(rel.Name, 512),
			Notes:             sanitizeText(rel.Body, MaxReleaseNotesBytes),
			ReleaseURL:        validateReleaseHTMLURL(rel.HTMLURL, s.opts.Repository, rel.TagName),
			Prerelease:        rel.Prerelease || ver.HasPre,
			CheckedAt:         nowText,
			PublisherVerified: false,
		}
		if t, perr := time.Parse(time.RFC3339, rel.PublishedAt); perr == nil {
			result.PublishedAt = t.UTC().Format(time.RFC3339)
		}
		if result.UpdateAvailable {
			info, downloadURL, aerr := s.selectAssetForRelease(checkCtx, rel, ver, versionText)
			if aerr != nil {
				code := CodeOf(aerr)
				if code == ErrCodeNoAsset || code == ErrCodeNoChecksum {
					result.Asset = nil
					result.AssetError = errorInfoOf(aerr)
					result.ChecksumVerified = false
				} else {
					return fail(aerr)
				}
			} else {
				infoCopy := info
				result.Asset = &infoCopy
				result.ChecksumVerified = true
				assetURL = downloadURL
			}
		}
	}

	s.mu.Lock()
	s.checking = false
	if s.closed {
		s.mu.Unlock()
		end(slog.String("status", "closed"))
		return cloneCheckResult(result), nil
	}
	stored := cloneCheckResult(result)
	s.status.Check = &stored
	if !params.IncludePrerelease {
		if stored.Prerelease {
			s.etag = ""
			s.etagCheck = nil
			s.etagAssetURL = ""
		} else {
			s.etag = newETag
			ec := cloneCheckResult(stored)
			s.etagCheck = &ec
			s.etagAssetURL = assetURL
		}
	}
	s.assetURL = assetURL
	if s.status.Staged != nil {
		st := s.status.Staged
		if st.Tag != result.LatestTag || st.Version != result.LatestVersion || result.Asset == nil ||
			st.Name != result.Asset.Name || st.SHA256 != result.Asset.SHA256 || st.Size != result.Asset.Size || st.Kind != result.Asset.Kind {
			s.removeStagedArtifactLocked(st)
			s.status.Staged = nil
		}
	}
	if s.status.Staged == nil {
		// A successful check is the next action that clears stale terminal
		// download progress when no verified staged artifact remains.
		s.status.Download = nil
	}
	if s.status.LastInstall != nil && s.status.LastInstall.Version != result.LatestVersion {
		s.status.LastInstall = nil
	}
	s.status.Error = nil
	if s.status.Staged != nil {
		s.status.State = "ready"
	} else {
		s.status.State = "idle"
	}
	s.cleanupCacheLocked()
	_ = s.saveStateLocked()
	snap := cloneStatus(s.status)
	s.mu.Unlock()
	s.notify(snap)
	end()
	return cloneCheckResult(result), nil
}

// StartDownload validates preconditions synchronously and starts the async
// download goroutine, returning the status immediately.
func (s *Service) StartDownload() (Status, error) {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeBusy, "update service is closed")
	}
	if s.checking || s.downloading || s.installing {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeBusy, "another update operation is in progress")
	}
	if s.status.Check == nil {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeNotChecked, "run update.check first")
	}
	chk := *s.status.Check
	if !chk.UpdateAvailable {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeNotAvailable, "no newer version is available")
	}
	if chk.Asset == nil {
		code := ErrCodeNoAsset
		if chk.AssetError != nil && (chk.AssetError.Code == ErrCodeNoAsset || chk.AssetError.Code == ErrCodeNoChecksum) {
			code = chk.AssetError.Code
		}
		msg := "no verified release asset is available"
		if chk.AssetError != nil && chk.AssetError.Message != "" {
			msg = chk.AssetError.Message
		}
		s.mu.Unlock()
		return Status{}, newError(code, msg)
	}
	asset := *chk.Asset
	if err := validateAssetName(asset.Name); err != nil {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeNoAsset, "release asset name is invalid")
	}
	kind, ok := assetKindForName(asset.Name)
	if !ok || kind != asset.Kind {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeNoAsset, "release asset kind is invalid")
	}
	if asset.Size <= 0 || asset.Size > MaxAssetBytes || !validateSHA256Hex(asset.SHA256) {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeNoAsset, "release asset metadata is invalid")
	}
	if _, err := validateAssetInitialURL(s.assetURL, s.opts.Repository, chk.LatestTag, asset.Name); err != nil {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeNotChecked, "run update.check again to refresh asset metadata")
	}
	expectedDigest, err := hexDecode(asset.SHA256)
	if err != nil {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeNoAsset, "release asset checksum is invalid")
	}
	if s.status.Staged != nil {
		st := s.status.Staged
		if st.Tag == chk.LatestTag && st.Name == asset.Name && st.SHA256 == asset.SHA256 && st.Size == asset.Size {
			if verifyFileHash(st.Path, asset.Size, asset.SHA256) == nil {
				s.status.State = "ready"
				s.status.Error = nil
				_ = s.saveStateLocked()
				snap := cloneStatus(s.status)
				s.mu.Unlock()
				s.notify(snap)
				return snap, nil
			}
		}
		s.removeStagedArtifactLocked(st)
		s.status.Staged = nil
		s.status.Download = nil
		s.status.State = "idle"
	}
	tagDir, err := ensureTagDir(s.opts.CacheDir, chk.LatestTag)
	if err != nil {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeDownloadFailed, "update cache directory is unsafe or unavailable")
	}
	finalPath := filepath.Join(tagDir, asset.Name)
	if fi, lerr := os.Lstat(finalPath); lerr == nil {
		if !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 {
			s.mu.Unlock()
			return Status{}, newError(ErrCodeDownloadFailed, "update cache target is unsafe")
		}
		if verifyFileHash(finalPath, asset.Size, asset.SHA256) == nil {
			st := &StagedArtifact{Version: chk.LatestVersion, Tag: chk.LatestTag, Name: asset.Name, Path: finalPath, Size: asset.Size, SHA256: asset.SHA256, Kind: asset.Kind, Verified: true}
			s.status.Staged = st
			s.status.Download = &DownloadStatus{Version: chk.LatestVersion, AssetName: asset.Name, BytesDownloaded: asset.Size, TotalBytes: asset.Size, Percent: 100, State: "ready"}
			s.status.State = "ready"
			s.status.Error = nil
			_ = s.saveStateLocked()
			snap := cloneStatus(s.status)
			s.mu.Unlock()
			s.notify(snap)
			return snap, nil
		}
		if rerr := os.Remove(finalPath); rerr != nil {
			s.mu.Unlock()
			return Status{}, newError(ErrCodeDownloadFailed, "failed to remove stale cached artifact")
		}
	} else if !os.IsNotExist(lerr) {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeDownloadFailed, "unable to inspect update cache target")
	}
	if free, ferr := freeDiskBytes(tagDir); ferr == nil && free > 0 && free < uint64(asset.Size)+(64<<20) {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeDownloadFailed, "insufficient disk space for the update")
	}

	baseCancelCtx, cancelCause := context.WithCancelCause(s.baseCtx)
	dlCtx, cancelTimeout := context.WithTimeoutCause(baseCancelCtx, DefaultDownloadTimeout, errDownloadTimeout)
	s.nextGen++
	gen := s.nextGen
	done := make(chan struct{})
	s.downloadGen = gen
	s.downloading = true
	s.cancelDown = cancelCause
	s.downloadDone = done
	s.status.State = "downloading"
	s.status.Error = nil
	s.status.Download = &DownloadStatus{Version: chk.LatestVersion, AssetName: asset.Name, TotalBytes: asset.Size, Percent: 0, State: "downloading"}
	job := downloadJob{
		gen:            gen,
		ctx:            dlCtx,
		cancelCause:    cancelCause,
		cancelTimeout:  cancelTimeout,
		version:        chk.LatestVersion,
		tag:            chk.LatestTag,
		asset:          asset,
		assetURL:       s.assetURL,
		expectedDigest: expectedDigest,
		tagDir:         tagDir,
		finalPath:      finalPath,
		done:           done,
	}
	s.wg.Add(1)
	snap := cloneStatus(s.status)
	s.mu.Unlock()
	s.notify(snap)
	go s.runDownload(job)
	return snap, nil
}

// Cancel stops an in-flight download and waits for its goroutine to finish.
func (s *Service) Cancel() (Status, error) {
	s.mu.Lock()
	if s.installing {
		s.mu.Unlock()
		return Status{}, newError(ErrCodeBusy, "cannot cancel while installing")
	}
	if !s.downloading {
		snap := cloneStatus(s.status)
		s.mu.Unlock()
		return snap, nil
	}
	cancel := s.cancelDown
	done := s.downloadDone
	if cancel != nil {
		// Cancel while holding s.mu so finishDownload either observes the
		// canceled context before committing success or has already committed
		// a completed download before this Cancel began.
		cancel(errUserCanceled)
	}
	s.mu.Unlock()
	if done != nil {
		<-done
	}
	return s.Status(), nil
}

// Install verifies the staged artifact again and performs the OS hand-off.
func (s *Service) Install() (InstallResult, error) {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return InstallResult{}, newError(ErrCodeBusy, "update service is closed")
	}
	if s.checking || s.downloading || s.installing {
		s.mu.Unlock()
		return InstallResult{}, newError(ErrCodeBusy, "another update operation is in progress")
	}
	if s.status.Staged == nil {
		s.mu.Unlock()
		return InstallResult{}, newError(ErrCodeNotStaged, "no verified update is staged")
	}
	if s.status.Check == nil || s.status.Check.Asset == nil {
		s.mu.Unlock()
		return InstallResult{}, newError(ErrCodeNoAsset, "no verified asset metadata is available")
	}
	staged := *s.status.Staged
	asset := *s.status.Check.Asset
	if staged.Name != asset.Name || staged.SHA256 != asset.SHA256 || staged.Size != asset.Size || staged.Kind != asset.Kind || !staged.Verified {
		s.mu.Unlock()
		return InstallResult{}, newError(ErrCodeNotStaged, "staged artifact metadata is inconsistent")
	}
	s.installing = true
	s.status.State = "installing"
	s.status.Error = nil
	startSnap := cloneStatus(s.status)
	s.mu.Unlock()
	s.notify(startSnap)

	end := diag.StartSpan(context.Background(), "update", "install")
	finishErr := func(err error) (InstallResult, error) {
		info := errorInfoOf(err)
		s.mu.Lock()
		s.installing = false
		if !s.closed {
			s.status.Error = info
			s.status.State = "error"
			_ = s.saveStateLocked()
		}
		snap := cloneStatus(s.status)
		notify := !s.closed
		s.mu.Unlock()
		if notify {
			s.notify(snap)
		}
		end(slog.String("err_code", info.Code))
		return InstallResult{}, err
	}
	if err := verifyFileHash(staged.Path, asset.Size, asset.SHA256); err != nil {
		code := CodeOf(err)
		if code == ErrCodeChecksumMismatch || code == ErrCodeNotStaged {
			s.mu.Lock()
			if !s.closed {
				if code == ErrCodeChecksumMismatch {
					_ = os.Remove(staged.Path)
				}
				s.status.Staged = nil
			}
			s.mu.Unlock()
		}
		return finishErr(err)
	}
	result, err := s.handoffArtifact(staged, asset)
	if err != nil {
		return finishErr(err)
	}
	s.mu.Lock()
	s.installing = false
	if !s.closed {
		resCopy := result
		s.status.LastInstall = &resCopy
		s.status.Staged = nil
		s.status.Download = nil
		s.status.State = "idle"
		s.status.Error = nil
		s.cleanupCacheLocked()
		_ = s.saveStateLocked()
	}
	snap := cloneStatus(s.status)
	notify := !s.closed
	s.mu.Unlock()
	if notify {
		s.notify(snap)
	}
	end(slog.String("status", result.Status))
	return result, nil
}

// --- persistence ---

func (s *Service) statePath() string {
	return filepath.Join(s.opts.CacheDir, "state.json")
}

func (s *Service) loadState() {
	cache := filepath.Clean(s.opts.CacheDir)
	if _, err := os.Lstat(cache); err != nil {
		if !os.IsNotExist(err) {
			s.logStateRejected()
		}
		return
	}
	if err := checkDirSecurity(cache); err != nil {
		// Unsafe pre-existing cache directories are rejected as a firm rule and
		// must not be modified.
		s.logStateRejected()
		return
	}
	resetInvalid := func() {
		s.logStateRejected()
		s.status.Check = nil
		s.status.Download = nil
		s.status.Staged = nil
		s.status.LastInstall = nil
		s.status.Error = nil
		s.status.State = "idle"
		s.etag = ""
		s.etagCheck = nil
		s.etagAssetURL = ""
		s.assetURL = ""
		s.cleanupCacheLocked()
		// Best-effort clean reset; refuse to clobber symlinks/non-regular paths.
		_ = s.saveStateLocked()
	}
	statePath := s.statePath()
	fi, err := os.Lstat(statePath)
	if err != nil {
		if os.IsNotExist(err) {
			s.cleanupCacheLocked()
			return
		}
		resetInvalid()
		return
	}
	if !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 || fi.Size() > MaxStateBytes {
		resetInvalid()
		return
	}
	f, err := secureOpenRead(statePath)
	if err != nil {
		resetInvalid()
		return
	}
	data, err := io.ReadAll(io.LimitReader(f, MaxStateBytes+1))
	_ = f.Close()
	if err != nil || len(data) > MaxStateBytes {
		resetInvalid()
		return
	}
	var ps persistedState
	if err := json.Unmarshal(data, &ps); err != nil {
		resetInvalid()
		return
	}
	if ps.SchemaVersion != SchemaVersion || ps.Repository != s.opts.Repository || ps.CurrentVersion != s.opts.CurrentVersion {
		resetInvalid()
		return
	}
	if ps.Check != nil {
		if !s.validatePersistedCheck(ps.Check) {
			resetInvalid()
			return
		}
		if ps.Check.UpdateAvailable && ps.Check.Asset != nil {
			if _, err := validateAssetInitialURL(ps.AssetURL, s.opts.Repository, ps.Check.LatestTag, ps.Check.Asset.Name); err != nil {
				resetInvalid()
				return
			}
		} else if ps.AssetURL != "" {
			resetInvalid()
			return
		}
	} else if ps.AssetURL != "" || ps.Staged != nil {
		resetInvalid()
		return
	}
	if ps.Check != nil {
		cp := *ps.Check
		if ps.Check.Asset != nil {
			a := *ps.Check.Asset
			cp.Asset = &a
		}
		if ps.Check.AssetError != nil {
			e := *ps.Check.AssetError
			cp.AssetError = &e
		}
		s.status.Check = &cp
		// Schema v1 does not persist which check/channel the ETag belongs to,
		// so a saved ETag cannot safely seed the stable 304 cache after reload.
		// Discard it; the next successful stable check rebuilds the cache.
		s.etag = ""
		s.etagCheck = nil
		s.etagAssetURL = ""
		s.assetURL = ps.AssetURL
	}
	dirty := ps.ETag != ""
	if ps.Staged != nil {
		if s.validatePersistedStaged(ps.Staged) {
			st := *ps.Staged
			s.status.Staged = &st
		} else {
			dirty = true
		}
	}
	if ps.LastInstall != nil {
		if s.validatePersistedInstall(ps.LastInstall, s.status.Check) {
			r := *ps.LastInstall
			s.status.LastInstall = &r
		} else {
			dirty = true
		}
	}
	if s.status.Staged != nil {
		s.status.State = "ready"
	}
	s.cleanupCacheLocked()
	if dirty {
		_ = s.saveStateLocked()
	}
}

const errCodeStateInvalid = "ERR_UPDATE_STATE_INVALID"

// logStateRejected records only a stable error code (never paths or file
// contents) when persisted state is ignored.
func (s *Service) logStateRejected() {
	diag.RecordEvent(context.Background(), "update", "state_rejected",
		slog.String("err_code", errCodeStateInvalid))
}

// cleanupCacheLocked is best-effort cache hygiene. It removes stale .part files
// and old tag directories while preserving the current check tag, the staged
// tag, and the tag directory referenced by last_install so a displayed manual
// install hint stays valid. Caller holds s.mu (or is single-threaded startup).
func (s *Service) removeStagedArtifactLocked(st *StagedArtifact) {
	if st == nil || st.Path == "" {
		return
	}
	if !filepathWithin(s.opts.CacheDir, st.Path) {
		return
	}
	fi, err := os.Lstat(st.Path)
	if err != nil || !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 {
		return
	}
	_ = os.Remove(st.Path)
}

func (s *Service) cleanupCacheLocked() {
	cache := filepath.Clean(s.opts.CacheDir)
	if cache == "" || checkDirSecurity(cache) != nil {
		return
	}
	keep := map[string]bool{}
	if s.status.Check != nil && validateTagForUse(s.status.Check.LatestTag) == nil {
		keep[s.status.Check.LatestTag] = true
	}
	if s.status.Staged != nil && validateTagForUse(s.status.Staged.Tag) == nil {
		keep[s.status.Staged.Tag] = true
	}
	if s.status.LastInstall != nil {
		if rel, err := filepath.Rel(cache, s.status.LastInstall.ArtifactPath); err == nil && filepath.IsLocal(rel) {
			parts := strings.Split(rel, string(filepath.Separator))
			if len(parts) >= 2 && validateTagForUse(parts[0]) == nil {
				keep[parts[0]] = true
			}
		}
	}
	entries, err := os.ReadDir(cache)
	if err != nil {
		return
	}
	for _, e := range entries {
		name := e.Name()
		path := filepath.Join(cache, name)
		if e.Type()&os.ModeSymlink != 0 {
			continue
		}
		if !e.IsDir() {
			if strings.HasSuffix(name, ".part") || (strings.HasPrefix(name, ".state.json.") && strings.HasSuffix(name, ".tmp")) {
				_ = os.Remove(path)
			}
			continue
		}
		if validateTagForUse(name) != nil {
			continue
		}
		if !keep[name] {
			if filepathWithin(cache, path) {
				_ = os.RemoveAll(path)
			}
			continue
		}
		items, err := os.ReadDir(path)
		if err != nil {
			continue
		}
		for _, it := range items {
			if !it.IsDir() && it.Type()&os.ModeSymlink == 0 && strings.HasSuffix(it.Name(), ".part") {
				_ = os.Remove(filepath.Join(path, it.Name()))
			}
		}
	}
}

func (s *Service) validatePersistedCheck(c *CheckResult) bool {
	if c == nil || c.CurrentVersion != s.opts.CurrentVersion || c.PublisherVerified {
		return false
	}
	if validateTagForUse(c.LatestTag) != nil {
		return false
	}
	if c.LatestVersion == "" || c.LatestVersion != strings.TrimPrefix(c.LatestTag, "v") {
		return false
	}
	latestVer, verr := ParseTag(c.LatestTag)
	curVer, cerr := ParseCurrentVersion(s.opts.CurrentVersion)
	if verr != nil || cerr != nil || c.UpdateAvailable != (CompareVersions(latestVer, curVer) > 0) {
		return false
	}
	if latestVer.HasPre && !c.Prerelease {
		return false
	}
	if c.Asset == nil && c.ChecksumVerified {
		return false
	}
	if c.Asset != nil && !c.ChecksumVerified {
		return false
	}
	if !c.UpdateAvailable && (c.Asset != nil || c.AssetError != nil || c.ChecksumVerified) {
		return false
	}
	if c.AssetError != nil {
		if c.AssetError.Code != ErrCodeNoAsset && c.AssetError.Code != ErrCodeNoChecksum {
			return false
		}
		if len(c.AssetError.Message) > 1024 || sanitizeText(c.AssetError.Message, 1024) != c.AssetError.Message {
			return false
		}
	}
	if c.CheckedAt != "" {
		if _, err := time.Parse(time.RFC3339, c.CheckedAt); err != nil {
			return false
		}
	}
	if c.PublishedAt != "" {
		if len(c.PublishedAt) > 64 {
			return false
		}
		t, err := time.Parse(time.RFC3339, c.PublishedAt)
		if err != nil || t.UTC().Format(time.RFC3339) != c.PublishedAt {
			return false
		}
	}
	if len(c.Title) > 512 || len(c.Notes) > MaxReleaseNotesBytes {
		return false
	}
	if sanitizeText(c.Title, 512) != c.Title || sanitizeText(c.Notes, MaxReleaseNotesBytes) != c.Notes {
		return false
	}
	if c.ReleaseURL != "" {
		if validateReleaseHTMLURL(c.ReleaseURL, s.opts.Repository, c.LatestTag) == "" {
			return false
		}
	}
	if c.Asset != nil && c.AssetError != nil {
		return false
	}
	if c.Asset != nil {
		if validateAssetName(c.Asset.Name) != nil || c.Asset.Size <= 0 || c.Asset.Size > MaxAssetBytes || !validateSHA256Hex(c.Asset.SHA256) {
			return false
		}
		kind, ok := assetKindForName(c.Asset.Name)
		if !ok || kind != c.Asset.Kind {
			return false
		}
		expectedName, expectedKind, err := expectedAssetName(c.LatestTag, c.LatestVersion, s.opts.Platform, s.opts.Arch, c.Asset.Kind)
		if err != nil || expectedKind != c.Asset.Kind || expectedName != c.Asset.Name {
			return false
		}
	}
	if c.UpdateAvailable && c.Asset == nil && c.AssetError == nil {
		return false
	}
	if c.UpdateAvailable && c.Asset == nil {
		if c.AssetError == nil || c.AssetError.Code == "" {
			return false
		}
	}
	return true
}

func (s *Service) validatePersistedStaged(st *StagedArtifact) bool {
	if st == nil || !st.Verified || s.status.Check == nil || !s.status.Check.UpdateAvailable || s.status.Check.Asset == nil {
		return false
	}
	chk := s.status.Check
	if st.Tag != chk.LatestTag || st.Version != chk.LatestVersion || st.Name != chk.Asset.Name || st.SHA256 != chk.Asset.SHA256 || st.Size != chk.Asset.Size || st.Kind != chk.Asset.Kind {
		return false
	}
	if validateTagForUse(st.Tag) != nil || validateAssetName(st.Name) != nil {
		return false
	}
	kind, ok := assetKindForName(st.Name)
	if !ok || kind != st.Kind {
		return false
	}
	expected := filepath.Join(filepath.Clean(s.opts.CacheDir), st.Tag, st.Name)
	if filepath.Clean(st.Path) != expected || !filepathWithin(s.opts.CacheDir, st.Path) {
		return false
	}
	tagDir := filepath.Join(filepath.Clean(s.opts.CacheDir), st.Tag)
	if checkDirSecurity(tagDir) != nil {
		return false
	}
	fi, err := os.Lstat(st.Path)
	if err != nil || !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 || fi.Size() != st.Size {
		return false
	}
	return true
}

func (s *Service) validatePersistedInstall(r *InstallResult, chk *CheckResult) bool {
	if r == nil || chk == nil || chk.Asset == nil {
		return false
	}
	if r.Version == "" || r.Version != chk.LatestVersion || r.ArtifactPath == "" {
		return false
	}
	if len(r.Version) > 128 || len(r.Message) > 1024 || len(r.CommandHint) > 1024 {
		return false
	}
	if validateTagForUse(chk.LatestTag) != nil || validateAssetName(chk.Asset.Name) != nil {
		return false
	}
	cache, err := filepath.Abs(filepath.Clean(s.opts.CacheDir))
	if err != nil {
		return false
	}
	expected := filepath.Join(cache, chk.LatestTag, chk.Asset.Name)
	artifact, err := filepath.Abs(filepath.Clean(r.ArtifactPath))
	if err != nil || artifact != expected || !filepathWithin(cache, artifact) {
		return false
	}
	if checkDirSecurity(filepath.Join(cache, chk.LatestTag)) != nil {
		return false
	}
	if fi, err := os.Lstat(expected); err != nil || !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 {
		return false
	}
	if r.RestartRequired || !r.ManualInstallRequired {
		return false
	}
	switch s.opts.Platform {
	case "linux":
		hint := linuxCommandHint(chk.Asset.Kind, expected)
		if hint == "" || r.CommandHint != hint {
			return false
		}
		switch r.Status {
		case "staged":
			return r.Message == installMsgLinuxStaged
		case "installer_launched":
			return r.Message == installMsgLinuxLaunched
		default:
			return false
		}
	case "darwin":
		return chk.Asset.Kind == "dmg" && r.Status == "installer_launched" &&
			r.CommandHint == "" && r.Message == installMsgDarwinLaunched
	case "windows":
		return chk.Asset.Kind == "msix" && r.Status == "installer_launched" &&
			r.CommandHint == "" && r.Message == installMsgWindowsLaunched
	default:
		return false
	}
}

func (s *Service) saveStateLocked() error {
	cache := filepath.Clean(s.opts.CacheDir)
	if err := ensureCacheRoot(cache); err != nil {
		return err
	}
	ps := persistedState{
		SchemaVersion:  SchemaVersion,
		Repository:     s.opts.Repository,
		CurrentVersion: s.opts.CurrentVersion,
		ETag:           s.etag,
		Check:          s.status.Check,
		AssetURL:       s.assetURL,
		Staged:         s.status.Staged,
		LastInstall:    s.status.LastInstall,
	}
	data, err := json.Marshal(ps)
	if err != nil {
		return err
	}
	if len(data) > MaxStateBytes {
		return errors.New("state file too large")
	}
	statePath := s.statePath()
	if fi, lerr := os.Lstat(statePath); lerr == nil {
		if !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 {
			return errors.New("state path is unsafe")
		}
	} else if !os.IsNotExist(lerr) {
		return lerr
	}
	tmp := filepath.Join(cache, fmt.Sprintf(".state.json.%d.%d.tmp", os.Getpid(), time.Now().UnixNano()))
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(tmp)
		}
	}()
	if _, err := f.Write(data); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Chmod(tmp, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, statePath); err != nil {
		return err
	}
	cleanup = false
	_ = s.syncDir(cache)
	return nil
}
