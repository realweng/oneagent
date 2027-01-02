package update

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestFlowDarwinCheckDownloadInstall(t *testing.T) {
	data := []byte("dmg-bytes-0123456789")
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
	h.etag = `"etag-1"`
	cacheDir := t.TempDir()
	var mu sync.Mutex
	var opened [][2]string
	svc := h.newService(t, func(o *Options) {
		o.CacheDir = cacheDir
		o.CurrentVersion = "0.1.0"
		o.OpenFunc = func(opener, path string) error {
			mu.Lock()
			opened = append(opened, [2]string{opener, path})
			mu.Unlock()
			return nil
		}
	})

	res, err := svc.Check(context.Background(), CheckParams{})
	if err != nil {
		t.Fatalf("Check: %v", err)
	}
	if !res.UpdateAvailable || res.CurrentVersion != "0.1.0" || res.LatestVersion != "0.2.0" || res.LatestTag != "v0.2.0" || res.Prerelease {
		t.Fatalf("unexpected check result: %+v", res)
	}
	if res.Asset == nil || res.Asset.Name != productName+"-0.2.0-macos-arm64.dmg" || res.Asset.Kind != "dmg" || res.Asset.Size != int64(len(data)) || res.Asset.SHA256 != sha256String(data) {
		t.Fatalf("unexpected asset: %+v", res.Asset)
	}
	if !res.ChecksumVerified || res.PublisherVerified || res.AssetError != nil {
		t.Fatalf("unexpected verification flags: %+v", res)
	}
	if res.ReleaseURL != releaseHTMLURL("v0.2.0") || res.PublishedAt != "2027-01-01T00:00:00Z" {
		t.Fatalf("unexpected release metadata: %+v", res)
	}
	st := svc.Status()
	if st.State != "idle" || st.Check == nil || st.Error != nil {
		t.Fatalf("unexpected status after check: %+v", st)
	}
	if h.apiCall != 1 || h.sumCall != 1 || h.lastIfNone != "" {
		t.Fatalf("unexpected first check calls: api=%d sum=%d ifNone=%q", h.apiCall, h.sumCall, h.lastIfNone)
	}
	if fi, err := os.Stat(filepath.Join(cacheDir, "state.json")); err != nil || (runtime.GOOS != "windows" && fi.Mode().Perm() != 0o600) {
		t.Fatalf("state file mode: %v err=%v", fi, err)
	}
	if fi, err := os.Stat(cacheDir); err != nil || (runtime.GOOS != "windows" && fi.Mode().Perm()&0o077 != 0) {
		t.Fatalf("cache dir permissions: %v err=%v", fi, err)
	}

	// Second stable check sends the stored ETag and gets a 304; checksum asset
	// is not fetched again and the cached check result is retained.
	res2, err := svc.Check(context.Background(), CheckParams{})
	if err != nil {
		t.Fatalf("second Check: %v", err)
	}
	if !res2.UpdateAvailable || res2.LatestVersion != "0.2.0" || res2.Asset == nil {
		t.Fatalf("unexpected 304 check result: %+v", res2)
	}
	if h.apiCall != 2 || h.lastIfNone != `"etag-1"` || h.sumCall != 1 || h.assetCall != 0 {
		t.Fatalf("unexpected second check calls: api=%d sum=%d asset=%d ifNone=%q", h.apiCall, h.sumCall, h.assetCall, h.lastIfNone)
	}

	dl, err := svc.StartDownload()
	if err != nil {
		t.Fatalf("StartDownload: %v", err)
	}
	if dl.State != "downloading" || dl.Download == nil || dl.Download.State != "downloading" || dl.Download.TotalBytes != int64(len(data)) {
		t.Fatalf("unexpected initial download status: %+v", dl)
	}
	st = waitDownloadTerminal(t, svc)
	if st.State != "ready" || st.Error != nil || st.Staged == nil || !st.Staged.Verified {
		t.Fatalf("unexpected terminal status: %+v", st)
	}
	if st.Download == nil || st.Download.State != "ready" || st.Download.Percent != 100 || st.Download.BytesDownloaded != int64(len(data)) || st.Download.TotalBytes != int64(len(data)) {
		t.Fatalf("unexpected download status: %+v", st.Download)
	}
	wantPath := filepath.Join(cacheDir, "v0.2.0", productName+"-0.2.0-macos-arm64.dmg")
	if st.Staged.Path != wantPath || st.Staged.Version != "0.2.0" || st.Staged.Tag != "v0.2.0" || st.Staged.Kind != "dmg" || st.Staged.SHA256 != sha256String(data) || st.Staged.Size != int64(len(data)) {
		t.Fatalf("unexpected staged artifact: %+v", st.Staged)
	}
	got, err := os.ReadFile(wantPath)
	if err != nil || string(got) != string(data) {
		t.Fatalf("staged content mismatch: %q err=%v", got, err)
	}
	if fi, err := os.Stat(wantPath); err != nil || (runtime.GOOS != "windows" && fi.Mode().Perm() != 0o644) {
		t.Fatalf("artifact mode: %v err=%v", fi, err)
	}
	if fi, err := os.Stat(filepath.Dir(wantPath)); err != nil || (runtime.GOOS != "windows" && fi.Mode().Perm()&0o077 != 0) {
		t.Fatalf("tag dir permissions: %v err=%v", fi, err)
	}
	if h.assetCall != 1 {
		t.Fatalf("asset calls = %d, want 1", h.assetCall)
	}

	// Downloading again with a valid staged artifact is idempotent and performs
	// no additional network I/O.
	again, err := svc.StartDownload()
	if err != nil {
		t.Fatalf("idempotent StartDownload: %v", err)
	}
	if again.State != "ready" || again.Staged == nil || h.assetCall != 1 {
		t.Fatalf("unexpected idempotent download result: %+v assetCalls=%d", again, h.assetCall)
	}

	ir, err := svc.Install()
	if err != nil {
		t.Fatalf("Install: %v", err)
	}
	if ir.Status != "installer_launched" || ir.RestartRequired || !ir.ManualInstallRequired || ir.Version != "0.2.0" || ir.ArtifactPath != wantPath {
		t.Fatalf("unexpected install result: %+v", ir)
	}
	if ir.CommandHint != "" || ir.Message == "" {
		t.Fatalf("unexpected install hint/message: %+v", ir)
	}
	mu.Lock()
	if len(opened) != 1 || opened[0][0] != "/usr/bin/open" || opened[0][1] != wantPath {
		t.Fatalf("unexpected opener calls: %+v", opened)
	}
	mu.Unlock()
	st = svc.Status()
	if st.State != "idle" || st.Staged != nil || st.Download != nil || st.Error != nil || st.LastInstall == nil || *st.LastInstall != ir {
		t.Fatalf("unexpected post-install status: %+v", st)
	}
	if _, err := os.Stat(wantPath); err != nil {
		t.Fatalf("artifact should remain after hand-off: %v", err)
	}

	// Restart: persisted state reloads without network and keeps last_install.
	beforeAPI, beforeAsset := h.apiCall, h.assetCall
	reloaded, err := NewService(Options{
		CurrentVersion: "0.1.0",
		Platform:       "darwin",
		Arch:           "arm64",
		CacheDir:       cacheDir,
		Transport: &fakeTransport{handler: func(*http.Request) (*http.Response, error) {
			t.Errorf("unexpected network on reload")
			return resp(500, nil, nil), nil
		}},
		Now: func() time.Time { return time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC) },
	})
	if err != nil {
		t.Fatalf("reload NewService: %v", err)
	}
	defer reloaded.Close()
	rst := reloaded.Status()
	if rst.State != "idle" || rst.Check == nil || rst.Check.LatestVersion != "0.2.0" || rst.Staged != nil || rst.LastInstall == nil || rst.LastInstall.Status != "installer_launched" {
		t.Fatalf("unexpected reloaded status: %+v", rst)
	}
	if h.apiCall != beforeAPI || h.assetCall != beforeAsset {
		t.Fatalf("reload performed network I/O")
	}
}

func TestReloadReadyStagedAndInstall(t *testing.T) {
	data := []byte("dmg-reload-data")
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
	cacheDir := t.TempDir()
	var openedPath string
	svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatalf("Check: %v", err)
	}
	if _, err := svc.StartDownload(); err != nil {
		t.Fatalf("StartDownload: %v", err)
	}
	if st := waitDownloadTerminal(t, svc); st.State != "ready" {
		t.Fatalf("download not ready: %+v", st)
	}
	svc.Close()

	reloaded, err := NewService(Options{
		CurrentVersion: "0.1.0",
		Platform:       "darwin",
		Arch:           "arm64",
		CacheDir:       cacheDir,
		Transport: &fakeTransport{handler: func(*http.Request) (*http.Response, error) {
			t.Errorf("unexpected network on reload")
			return resp(500, nil, nil), nil
		}},
		OpenFunc: func(opener, path string) error { openedPath = opener + "|" + path; return nil },
		Now:      func() time.Time { return time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC) },
	})
	if err != nil {
		t.Fatalf("reload: %v", err)
	}
	defer reloaded.Close()
	st := reloaded.Status()
	if st.State != "ready" || st.Staged == nil || !st.Staged.Verified || st.Download != nil || st.Check == nil || st.Check.Asset == nil {
		t.Fatalf("unexpected reloaded ready status: %+v", st)
	}
	if _, err := reloaded.StartDownload(); err != nil {
		t.Fatalf("idempotent StartDownload after reload: %v", err)
	}
	ir, err := reloaded.Install()
	if err != nil {
		t.Fatalf("Install after reload: %v", err)
	}
	if ir.Status != "installer_launched" || openedPath != "/usr/bin/open|"+st.Staged.Path {
		t.Fatalf("unexpected install after reload: %+v opened=%q", ir, openedPath)
	}
}

func TestLinuxHandoffPathsAndHints(t *testing.T) {
	t.Run("deb xdg-open success", func(t *testing.T) {
		data := []byte("deb-data")
		h := newHarness(t, "linux", "amd64", "deb", "v0.2.0", "0.2.0", data)
		var opener, opened string
		svc := h.newService(t, func(o *Options) {
			o.OpenFunc = func(op, path string) error { opener, opened = op, path; return nil }
		})
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if st := svc.Status(); st.Check == nil || st.Check.Asset == nil || st.Check.Asset.Kind != "deb" || !strings.HasSuffix(st.Check.Asset.Name, "_amd64.deb") {
			t.Fatalf("unexpected deb asset: %+v", st.Check)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		waitDownloadTerminal(t, svc)
		ir, err := svc.Install()
		if err != nil {
			t.Fatalf("Install: %v", err)
		}
		wantHint := "sudo apt install " + posixShellQuote(ir.ArtifactPath)
		if ir.Status != "installer_launched" || ir.CommandHint != wantHint || opener != "/usr/bin/xdg-open" || !strings.HasSuffix(opened, ".deb") {
			t.Fatalf("unexpected install: %+v opener=%q opened=%q", ir, opener, opened)
		}
	})

	t.Run("deb failure quotes unsafe path", func(t *testing.T) {
		data := []byte("deb-data-special")
		h := newHarness(t, "linux", "amd64", "deb", "v0.2.0", "0.2.0", data)
		cacheDir := filepath.Join(t.TempDir(), `up d'x$(touch PWNED)`)
		if err := os.Mkdir(cacheDir, 0o700); err != nil {
			t.Fatalf("mkdir cache: %v", err)
		}
		svc := h.newService(t, func(o *Options) {
			o.CacheDir = cacheDir
			o.OpenFunc = func(op, path string) error { return errors.New("no opener") }
		})
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		st := waitDownloadTerminal(t, svc)
		if st.State != "ready" || st.Staged == nil {
			t.Fatalf("staged not ready: %+v", st)
		}
		ir, err := svc.Install()
		if err != nil {
			t.Fatalf("Install: %v", err)
		}
		if ir.Status != "staged" || !ir.ManualInstallRequired || ir.RestartRequired {
			t.Fatalf("unexpected fallback result: %+v", ir)
		}
		want := "sudo apt install " + posixShellQuote(ir.ArtifactPath)
		if ir.CommandHint != want || !strings.HasPrefix(ir.CommandHint, "sudo apt install '") || !strings.Contains(ir.CommandHint, `'\''`) {
			t.Fatalf("unexpected hint %q (want %q)", ir.CommandHint, want)
		}
		if st := svc.Status(); st.State != "idle" || st.Staged != nil || st.LastInstall == nil || st.LastInstall.Status != "staged" || st.LastInstall.CommandHint != want {
			t.Fatalf("unexpected status after staged install: %+v", st)
		}
		if _, err := os.Stat("PWNED"); err == nil {
			t.Fatalf("command hint was executed")
		}
	})

	t.Run("rpm failure dnf hint", func(t *testing.T) {
		data := []byte("rpm-data")
		h := newHarness(t, "linux", "arm64", "rpm", "v0.2.0", "0.2.0", data)
		svc := h.newService(t, func(o *Options) {
			o.OpenFunc = func(op, path string) error { return errors.New("no opener") }
		})
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		st := svc.Status()
		if st.Check == nil || st.Check.Asset == nil || st.Check.Asset.Kind != "rpm" || !strings.HasSuffix(st.Check.Asset.Name, "-1.aarch64.rpm") {
			t.Fatalf("unexpected rpm asset: %+v", st.Check)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		waitDownloadTerminal(t, svc)
		ir, err := svc.Install()
		if err != nil {
			t.Fatalf("Install: %v", err)
		}
		if ir.Status != "staged" || !strings.HasPrefix(ir.CommandHint, "sudo dnf install '") {
			t.Fatalf("unexpected rpm fallback: %+v", ir)
		}
	})
}

func TestWindowsHandoffFailureAndSuccess(t *testing.T) {
	data := []byte("msix-data")
	h := newHarness(t, "windows", "amd64", "", "v0.2.0", "0.2.0", data)
	var mu sync.Mutex
	failOpen := true
	var opener, opened string
	svc := h.newService(t, func(o *Options) {
		o.OpenFunc = func(op, path string) error {
			mu.Lock()
			defer mu.Unlock()
			opener, opened = op, path
			if failOpen {
				return errors.New("shell execute failed")
			}
			return nil
		}
	})
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatalf("Check: %v", err)
	}
	if st := svc.Status(); st.Check == nil || st.Check.Asset == nil || st.Check.Asset.Kind != "msix" || !strings.HasSuffix(st.Check.Asset.Name, "-windows-x64.msix") {
		t.Fatalf("unexpected msix asset: %+v", st.Check)
	}
	if _, err := svc.StartDownload(); err != nil {
		t.Fatalf("StartDownload: %v", err)
	}
	waitDownloadTerminal(t, svc)

	if _, err := svc.Install(); err == nil || CodeOf(err) != ErrCodeInstallFailed {
		t.Fatalf("expected install failure, got %v", err)
	}
	st := svc.Status()
	if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeInstallFailed || st.Staged == nil || st.LastInstall != nil {
		t.Fatalf("unexpected failed install status: %+v", st)
	}
	mu.Lock()
	if opener != "" || opened == "" {
		t.Fatalf("unexpected windows opener: %q %q", opener, opened)
	}
	failOpen = false
	mu.Unlock()

	ir, err := svc.Install()
	if err != nil {
		t.Fatalf("Install retry: %v", err)
	}
	if ir.Status != "installer_launched" || !strings.Contains(ir.Message, "App Installer") || ir.ArtifactPath != opened {
		t.Fatalf("unexpected windows install result: %+v", ir)
	}
	st = svc.Status()
	if st.State != "idle" || st.Error != nil || st.Staged != nil || st.LastInstall == nil || st.LastInstall.Status != "installer_launched" {
		t.Fatalf("unexpected windows post-install status: %+v", st)
	}
}

func TestCheckVariants(t *testing.T) {
	t.Run("preconditions before check", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		svc := h.newService(t)
		if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeNotChecked {
			t.Fatalf("StartDownload before check: %v", err)
		}
		if _, err := svc.Install(); CodeOf(err) != ErrCodeNotStaged {
			t.Fatalf("Install before download: %v", err)
		}
		st, err := svc.Cancel()
		if err != nil || st.State != "idle" {
			t.Fatalf("Cancel idle: st=%+v err=%v", st, err)
		}
	})

	t.Run("up to date", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.1.0", "0.1.0", []byte("x"))
		svc := h.newService(t, func(o *Options) { o.CurrentVersion = "0.1.0" })
		res, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("Check: %v", err)
		}
		if res.UpdateAvailable || res.Asset != nil || res.AssetError != nil || res.ChecksumVerified || res.PublisherVerified {
			t.Fatalf("unexpected up-to-date result: %+v", res)
		}
		if h.sumCall != 0 || h.assetCall != 0 {
			t.Fatalf("up-to-date check fetched assets: sum=%d asset=%d", h.sumCall, h.assetCall)
		}
		if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeNotAvailable {
			t.Fatalf("StartDownload up-to-date: %v", err)
		}
	})

	t.Run("no matching asset", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		h.release.Assets = h.release.Assets[1:] // keep only SHA256SUMS.txt
		svc := h.newService(t)
		res, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("Check: %v", err)
		}
		if !res.UpdateAvailable || res.Asset != nil || res.AssetError == nil || res.AssetError.Code != ErrCodeNoAsset || res.ChecksumVerified {
			t.Fatalf("unexpected no-asset result: %+v", res)
		}
		if h.sumCall != 0 {
			t.Fatalf("checksum fetched without selected asset")
		}
		if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeNoAsset {
			t.Fatalf("StartDownload no asset: %v", err)
		}
	})

	t.Run("missing checksum asset", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		h.release.Assets = h.release.Assets[:1]
		svc := h.newService(t)
		res, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("Check: %v", err)
		}
		if res.Asset != nil || res.AssetError == nil || res.AssetError.Code != ErrCodeNoChecksum || res.ChecksumVerified {
			t.Fatalf("unexpected no-checksum result: %+v", res)
		}
		if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeNoChecksum {
			t.Fatalf("StartDownload no checksum: %v", err)
		}
	})

	t.Run("checksum missing entry", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		h.checksum = checksumBody(map[string][]byte{"other.dmg": digestBytes([]byte("x"))})
		h.release.Assets[1].Size = int64(len(h.checksum))
		svc := h.newService(t)
		res, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("Check: %v", err)
		}
		if res.Asset != nil || res.AssetError == nil || res.AssetError.Code != ErrCodeNoChecksum || !res.UpdateAvailable {
			t.Fatalf("unexpected missing-entry result: %+v", res)
		}
	})

	t.Run("checksum HTTP error fails check", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		h.setSumResp(func(*http.Request) (*http.Response, error) { return resp(500, nil, nil), nil })
		svc := h.newService(t)
		_, err := svc.Check(context.Background(), CheckParams{})
		if CodeOf(err) != ErrCodeCheckFailed {
			t.Fatalf("Check error = %v, want %s", err, ErrCodeCheckFailed)
		}
		st := svc.Status()
		if st.State != "error" || st.Check != nil || st.Error == nil || st.Error.Code != ErrCodeCheckFailed {
			t.Fatalf("unexpected failed check status: %+v", st)
		}
	})

	apiErrors := []struct {
		name string
		fn   func(*http.Request) (*http.Response, error)
	}{
		{"403", func(*http.Request) (*http.Response, error) { return resp(403, nil, nil), nil }},
		{"429", func(*http.Request) (*http.Response, error) { return resp(429, nil, nil), nil }},
		{"404", func(*http.Request) (*http.Response, error) { return resp(404, nil, nil), nil }},
		{"500", func(*http.Request) (*http.Response, error) { return resp(500, nil, nil), nil }},
		{"malformed json", func(*http.Request) (*http.Response, error) { return resp(200, []byte("{bad"), nil), nil }},
		{"draft", func(*http.Request) (*http.Response, error) {
			r := makeRelease("v0.2.0", "0.2.0", "")
			r.Draft = true
			return jsonResp(200, r, nil), nil
		}},
		{"invalid tag", func(*http.Request) (*http.Response, error) {
			r := makeRelease("v0.2.0", "0.2.0", "")
			r.TagName = "nightly"
			return jsonResp(200, r, nil), nil
		}},
		{"gzip encoding", func(*http.Request) (*http.Response, error) {
			r := jsonResp(200, makeRelease("v0.2.0", "0.2.0", ""), nil)
			r.Header.Set("Content-Encoding", "gzip")
			return r, nil
		}},
		{"oversized api", func(*http.Request) (*http.Response, error) {
			r := resp(200, make([]byte, MaxAPIResponseBytes+1), nil)
			return r, nil
		}},
	}
	for _, tc := range apiErrors {
		t.Run("api error "+tc.name, func(t *testing.T) {
			h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
			h.setAPIResp(tc.fn)
			svc := h.newService(t)
			_, err := svc.Check(context.Background(), CheckParams{})
			if CodeOf(err) != ErrCodeCheckFailed {
				t.Fatalf("Check error = %v, want %s", err, ErrCodeCheckFailed)
			}
			if h.sumCall != 0 || h.assetCall != 0 {
				t.Fatalf("asset fetched on failed API response")
			}
			st := svc.Status()
			if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeCheckFailed || len(st.Error.Message) > 512 {
				t.Fatalf("unexpected status: %+v", st)
			}
		})
	}

	t.Run("failed check retains cached result and clears on success", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		svc := h.newService(t)
		first, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("first Check: %v", err)
		}
		h.setAPIResp(func(*http.Request) (*http.Response, error) { return resp(500, nil, nil), nil })
		if _, err := svc.Check(context.Background(), CheckParams{}); CodeOf(err) != ErrCodeCheckFailed {
			t.Fatalf("second Check error = %v", err)
		}
		st := svc.Status()
		if st.State != "error" || st.Error == nil || st.Check == nil || st.Check.LatestVersion != first.LatestVersion || st.Check.Asset == nil {
			t.Fatalf("cached check not retained correctly: %+v", st)
		}
		// Cached check can still be downloaded after a failed refresh.
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload after failed refresh: %v", err)
		}
		if st := waitDownloadTerminal(t, svc); st.State != "ready" {
			t.Fatalf("download after failed refresh not ready: %+v", st)
		}

		h.setAPIResp(nil)
		again, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("third Check: %v", err)
		}
		st = svc.Status()
		if st.Error != nil || st.State != "ready" || st.Staged == nil || again.LatestVersion != "0.2.0" {
			t.Fatalf("successful check did not clear error/preserve staged: %+v", st)
		}
	})

	t.Run("prerelease listing selection and etag isolation", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		h.etag = `"stable-1"`
		rc := makeRelease("v0.3.0-rc.1", "0.3.0-rc.1", "rc notes")
		rc.Prerelease = true
		draft := makeRelease("v9.0.0", "9.0.0", "draft")
		draft.Draft = true
		invalid := makeRelease("nightly", "0.0.0", "invalid")
		h.setAPIResp(func(req *http.Request) (*http.Response, error) {
			if req.URL.String() == apiURL("/releases?per_page=30") {
				return jsonResp(200, []githubRelease{draft, invalid, h.release, rc}, map[string]string{"ETag": `"list-etag"`}), nil
			}
			if req.URL.String() == apiURL("/releases/latest") {
				if req.Header.Get("If-None-Match") == h.etag {
					return resp(304, nil, nil), nil
				}
				return jsonResp(200, h.release, map[string]string{"ETag": h.etag}), nil
			}
			return resp(404, nil, nil), nil
		})
		svc := h.newService(t)

		stable, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("stable Check: %v", err)
		}
		if stable.LatestVersion != "0.2.0" || stable.Prerelease {
			t.Fatalf("unexpected stable result: %+v", stable)
		}
		pre, err := svc.Check(context.Background(), CheckParams{IncludePrerelease: true})
		if err != nil {
			t.Fatalf("prerelease Check: %v", err)
		}
		if pre.LatestVersion != "0.3.0-rc.1" || pre.LatestTag != "v0.3.0-rc.1" || !pre.Prerelease || !pre.UpdateAvailable {
			t.Fatalf("unexpected prerelease result: %+v", pre)
		}
		if h.lastIfNone != "" {
			t.Fatalf("prerelease request sent If-None-Match %q", h.lastIfNone)
		}
		if pre.Asset != nil || pre.AssetError == nil || pre.AssetError.Code != ErrCodeNoAsset {
			t.Fatalf("expected NO_ASSET for prerelease without matching asset: %+v", pre)
		}
		// The prerelease check must not overwrite the stable ETag or its cached
		// stable-channel result; the next stable check replays the stable ETag
		// and a 304 restores the stable cached check + asset URL, not the
		// prerelease result currently shown in Status.check.
		if svc.etag != `"stable-1"` || svc.etagCheck == nil || svc.etagCheck.LatestVersion != "0.2.0" {
			t.Fatalf("stable ETag cache overwritten by prerelease check: etag=%q check=%+v", svc.etag, svc.etagCheck)
		}
		stable2, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("second stable Check: %v", err)
		}
		if h.lastIfNone != `"stable-1"` || stable2.LatestVersion != "0.2.0" || stable2.Asset == nil || stable2.Prerelease {
			t.Fatalf("stable check after prerelease wrong: result=%+v ifNone=%q", stable2, h.lastIfNone)
		}
		if st := svc.Status(); st.Check == nil || st.Check.LatestVersion != "0.2.0" {
			t.Fatalf("stable status not restored after prerelease: %+v", st)
		}
		// A subsequent stable check is conditional and hits the 304 cache path.
		stable3, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("third stable Check: %v", err)
		}
		if h.lastIfNone != `"stable-1"` || stable3.LatestVersion != "0.2.0" || stable3.Asset == nil {
			t.Fatalf("stable ETag cache not restored: result=%+v ifNone=%q", stable3, h.lastIfNone)
		}
		// StartDownload must use the restored stable asset URL, not the
		// prerelease check's asset URL.
		if want := assetDownloadURL(h.tag, h.assetName); svc.assetURL != want {
			t.Fatalf("asset URL after stable 304 = %q, want %q", svc.assetURL, want)
		}
	})

	t.Run("sanitizes text and validates release url", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		h.release.Name = "\x1b[31mTitle\x1b[0m\u202e\x00text"
		h.release.Body = "notes\x1b[2J\u2066evil"
		h.release.HTMLURL = "https://evil.example/release"
		h.release.PublishedAt = "not-a-date"
		svc := h.newService(t)
		res, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("Check: %v", err)
		}
		for _, s := range []string{res.Title, res.Notes} {
			if strings.ContainsAny(s, "\x1b\x00\u202e\u2066") {
				t.Fatalf("sanitized text still contains control/bidi chars: %q", s)
			}
		}
		if res.ReleaseURL != "" || res.PublishedAt != "" {
			t.Fatalf("invalid url/date not omitted: %+v", res)
		}
		b, _ := json.Marshal(res)
		if strings.Contains(string(b), "evil.example") || strings.Contains(string(b), "release_url") || strings.Contains(string(b), "published_at") {
			t.Fatalf("invalid fields serialized: %s", b)
		}
	})
}

func TestCheckDownloadStateEventsAndReentrantStatus(t *testing.T) {
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("event-data"))
	var mu sync.Mutex
	var states []string
	var svc *Service
	svc = h.newService(t, func(o *Options) {
		o.OnState = func(st Status) {
			// Re-entering Status from the callback must not deadlock.
			_ = svc.Status()
			mu.Lock()
			states = append(states, st.State)
			mu.Unlock()
		}
	})
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatalf("Check: %v", err)
	}
	if _, err := svc.StartDownload(); err != nil {
		t.Fatalf("StartDownload: %v", err)
	}
	waitDownloadTerminal(t, svc)
	waitFor(t, 2*time.Second, func() bool {
		mu.Lock()
		defer mu.Unlock()
		return len(states) >= 3 && states[len(states)-1] == "ready"
	})
	mu.Lock()
	defer mu.Unlock()
	if len(states) < 3 || states[0] != "checking" || states[len(states)-1] != "ready" {
		t.Fatalf("unexpected state sequence: %v", states)
	}
}

func TestDownloadCancelAndClose(t *testing.T) {
	t.Run("cancel stops download and removes temp", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("0123456789abcdef"))
		svc := h.newService(t)
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		cacheDir := svc.opts.CacheDir
		h.setAssetResp(func(req *http.Request) (*http.Response, error) {
			r := resp(200, nil, nil)
			r.ContentLength = int64(len(h.assetData))
			r.Body = &blockingBody{ctx: req.Context(), prefix: []byte("0123")}
			return r, nil
		})
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		waitFor(t, 2*time.Second, func() bool {
			st := svc.Status()
			return st.Download != nil && st.Download.BytesDownloaded > 0
		})
		if _, err := svc.Check(context.Background(), CheckParams{}); CodeOf(err) != ErrCodeBusy {
			t.Fatalf("Check during download: %v", err)
		}
		if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeBusy {
			t.Fatalf("second StartDownload during download: %v", err)
		}
		if _, err := svc.Install(); CodeOf(err) != ErrCodeBusy {
			t.Fatalf("Install during download: %v", err)
		}
		st, err := svc.Cancel()
		if err != nil {
			t.Fatalf("Cancel: %v", err)
		}
		if st.State != "idle" || st.Error != nil || st.Download == nil || st.Download.State != "canceled" || st.Staged != nil {
			t.Fatalf("unexpected canceled status: %+v", st)
		}
		entries, _ := os.ReadDir(filepath.Join(cacheDir, "v0.2.0"))
		for _, e := range entries {
			if strings.HasSuffix(e.Name(), ".part") {
				t.Fatalf("temp part file left behind: %s", e.Name())
			}
		}
		st2, err := svc.Cancel()
		if err != nil || st2.Download == nil || st2.Download.State != "canceled" {
			t.Fatalf("second Cancel: %+v err=%v", st2, err)
		}
	})

	t.Run("stall watchdog fails download", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("0123456789abcdef"))
		svc := h.newService(t, func(o *Options) { o.StallTimeout = 40 * time.Millisecond })
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		h.setAssetResp(func(req *http.Request) (*http.Response, error) {
			r := resp(200, nil, nil)
			r.ContentLength = int64(len(h.assetData))
			r.Body = &blockingBody{ctx: req.Context(), prefix: []byte("0123")}
			return r, nil
		})
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		st := waitDownloadTerminal(t, svc)
		if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeDownloadFailed || st.Download == nil || st.Download.State != "failed" {
			t.Fatalf("unexpected stall status: %+v", st)
		}
		if !strings.Contains(st.Error.Message, "stalled") {
			t.Fatalf("stall message = %q", st.Error.Message)
		}
	})

	t.Run("close during download joins goroutine", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("0123456789abcdef"))
		cacheDir := t.TempDir()
		svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		h.setAssetResp(func(req *http.Request) (*http.Response, error) {
			r := resp(200, nil, nil)
			r.ContentLength = int64(len(h.assetData))
			r.Body = &blockingBody{ctx: req.Context(), prefix: []byte("0123")}
			return r, nil
		})
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		waitFor(t, 2*time.Second, func() bool {
			st := svc.Status()
			return st.Download != nil && st.Download.BytesDownloaded > 0
		})
		done := make(chan struct{})
		go func() {
			svc.Close()
			close(done)
		}()
		select {
		case <-done:
		case <-time.After(3 * time.Second):
			t.Fatalf("Close did not return promptly")
		}
		if _, err := svc.Check(context.Background(), CheckParams{}); CodeOf(err) != ErrCodeBusy {
			t.Fatalf("Check after Close: %v", err)
		}
		if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeBusy {
			t.Fatalf("StartDownload after Close: %v", err)
		}
		if _, err := svc.Install(); CodeOf(err) != ErrCodeBusy {
			t.Fatalf("Install after Close: %v", err)
		}
		entries, _ := os.ReadDir(filepath.Join(cacheDir, "v0.2.0"))
		for _, e := range entries {
			if strings.HasSuffix(e.Name(), ".part") {
				t.Fatalf("temp part file left behind after Close: %s", e.Name())
			}
		}
	})
}

func TestInstallBlockingDuringInstalling(t *testing.T) {
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("install-block-data"))
	started := make(chan struct{})
	release := make(chan struct{})
	svc := h.newService(t, func(o *Options) {
		o.OpenFunc = func(opener, path string) error {
			close(started)
			<-release
			return nil
		}
	})
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatalf("Check: %v", err)
	}
	if _, err := svc.StartDownload(); err != nil {
		t.Fatalf("StartDownload: %v", err)
	}
	waitDownloadTerminal(t, svc)
	type res struct {
		ir  InstallResult
		err error
	}
	installDone := make(chan res, 1)
	go func() {
		ir, err := svc.Install()
		installDone <- res{ir, err}
	}()
	<-started
	waitFor(t, 2*time.Second, func() bool { return svc.Status().State == "installing" })
	if _, err := svc.Check(context.Background(), CheckParams{}); CodeOf(err) != ErrCodeBusy {
		t.Fatalf("Check during install: %v", err)
	}
	if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeBusy {
		t.Fatalf("StartDownload during install: %v", err)
	}
	if _, err := svc.Cancel(); CodeOf(err) != ErrCodeBusy {
		t.Fatalf("Cancel during install: %v", err)
	}
	if _, err := svc.Install(); CodeOf(err) != ErrCodeBusy {
		t.Fatalf("second Install during install: %v", err)
	}
	close(release)
	r := <-installDone
	if r.err != nil || r.ir.Status != "installer_launched" {
		t.Fatalf("Install: %+v err=%v", r.ir, r.err)
	}
	if st := svc.Status(); st.State != "idle" || st.LastInstall == nil {
		t.Fatalf("unexpected final status: %+v", st)
	}
}

func TestLinuxKindDetection(t *testing.T) {
	write := func(t *testing.T, content string) string {
		t.Helper()
		p := filepath.Join(t.TempDir(), "os-release")
		if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		return p
	}
	noLook := func(string) (string, error) { return "", errors.New("not found") }
	cases := []struct {
		name    string
		path    string
		look    func(string) (string, error)
		want    string
		content string
	}{
		{"ubuntu", write(t, "ID=ubuntu\nID_LIKE=debian\n"), noLook, "deb", ""},
		{"quoted fedora", write(t, "ID=\"fedora\"\n"), noLook, "rpm", ""},
		{"id_like rhel", write(t, "ID=rocky\nID_LIKE=\"rhel centos\"\n"), noLook, "rpm", ""},
		{"fallback dpkg", filepath.Join(t.TempDir(), "missing"), func(name string) (string, error) {
			if name == "dpkg" {
				return "/usr/bin/dpkg", nil
			}
			return "", errors.New("not found")
		}, "deb", ""},
		{"fallback rpm", filepath.Join(t.TempDir(), "missing"), func(name string) (string, error) {
			if name == "rpm" {
				return "/usr/bin/rpm", nil
			}
			return "", errors.New("not found")
		}, "rpm", ""},
		{"default deb", filepath.Join(t.TempDir(), "missing"), noLook, "deb", ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := detectLinuxKind(func(string) string { return "" }, tc.look, tc.path); got != tc.want {
				t.Fatalf("detectLinuxKind = %q, want %q", got, tc.want)
			}
		})
	}
	_ = fmt.Sprintf
	_ = io.EOF
}
