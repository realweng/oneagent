package update

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestCancelDuringDownloadVerifyHashLeavesNoArtifact(t *testing.T) {
	data := []byte("verify-cancel-bytes")
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
	cacheDir := t.TempDir()
	entered := make(chan struct{})
	var once sync.Once
	svc := h.newService(t, func(o *Options) {
		o.CacheDir = cacheDir
		o.verifyDownloadHashFn = func(ctx context.Context, path string, size int64, sha string) error {
			once.Do(func() { close(entered) })
			<-ctx.Done()
			return context.Cause(ctx)
		}
	})
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.StartDownload(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("verify hook not reached")
	}
	st, err := svc.Cancel()
	if err != nil {
		t.Fatalf("Cancel: %v", err)
	}
	if st.State != "idle" || st.Staged != nil || st.Error != nil || st.Download == nil || st.Download.State != "canceled" {
		t.Fatalf("cancel during verify not surfaced: %+v", st)
	}
	tagDir := filepath.Join(cacheDir, "v0.2.0")
	if entries, rerr := os.ReadDir(tagDir); rerr == nil {
		for _, e := range entries {
			if e.Name() == h.assetName || strings.HasSuffix(e.Name(), ".part") {
				t.Fatalf("artifact left behind after cancel during verify: %s", e.Name())
			}
		}
	} else if !os.IsNotExist(rerr) {
		t.Fatal(rerr)
	}
	if _, serr := os.Stat(filepath.Join(tagDir, h.assetName)); !os.IsNotExist(serr) {
		t.Fatalf("final artifact exists after cancel: %v", serr)
	}
}

func TestCloseDuringDownloadVerifyHashLeavesNoArtifact(t *testing.T) {
	data := []byte("verify-close-bytes")
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
	cacheDir := t.TempDir()
	entered := make(chan struct{})
	var once sync.Once
	svc := h.newService(t, func(o *Options) {
		o.CacheDir = cacheDir
		o.verifyDownloadHashFn = func(ctx context.Context, path string, size int64, sha string) error {
			once.Do(func() { close(entered) })
			<-ctx.Done()
			return context.Cause(ctx)
		}
	})
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.StartDownload(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("verify hook not reached")
	}
	closed := make(chan struct{})
	go func() {
		svc.Close()
		close(closed)
	}()
	select {
	case <-closed:
	case <-time.After(2 * time.Second):
		t.Fatal("Close blocked while verify was running")
	}
	tagDir := filepath.Join(cacheDir, "v0.2.0")
	entries, err := os.ReadDir(tagDir)
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	for _, e := range entries {
		if e.Name() == h.assetName || strings.HasSuffix(e.Name(), ".part") {
			t.Fatalf("artifact left behind after Close during verify: %s", e.Name())
		}
	}
}

func TestCancelAfterRenameRemovesFinalArtifact(t *testing.T) {
	data := []byte("rename-cancel-bytes")
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
	cacheDir := t.TempDir()
	var svc *Service
	svc = h.newService(t, func(o *Options) {
		o.CacheDir = cacheDir
		o.fsyncDirFn = func(path string) error {
			if filepath.Base(path) == "v0.2.0" {
				svc.mu.Lock()
				cancel := svc.cancelDown
				svc.mu.Unlock()
				if cancel != nil {
					cancel(errUserCanceled)
				}
			}
			return fsyncDir(path)
		}
	})
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.StartDownload(); err != nil {
		t.Fatal(err)
	}
	st := waitDownloadTerminal(t, svc)
	if st.State != "idle" || st.Staged != nil || st.Error != nil || st.Download == nil || st.Download.State != "canceled" {
		t.Fatalf("cancel after rename not surfaced: %+v", st)
	}
	tagDir := filepath.Join(cacheDir, "v0.2.0")
	entries, err := os.ReadDir(tagDir)
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	for _, e := range entries {
		if e.Name() == h.assetName || strings.HasSuffix(e.Name(), ".part") {
			t.Fatalf("artifact left behind after cancel during finalize: %s", e.Name())
		}
	}
	if _, serr := os.Stat(filepath.Join(tagDir, h.assetName)); !os.IsNotExist(serr) {
		t.Fatalf("final artifact exists after rename cancel: %v", serr)
	}
}

func TestRepositoryFromEnvValidation(t *testing.T) {
	cases := []struct {
		raw    string
		want   string
		wantOK bool
	}{
		{"", DefaultRepository, true},
		{"   ", DefaultRepository, true},
		{"owner/repo", "owner/repo", true},
		{" bad", DefaultRepository, false},
		{"owner/repo/extra", DefaultRepository, false},
	}
	for _, tc := range cases {
		got, ok := RepositoryFromEnv(tc.raw)
		if got != tc.want || ok != tc.wantOK {
			t.Fatalf("RepositoryFromEnv(%q) = (%q, %v), want (%q, %v)", tc.raw, got, ok, tc.want, tc.wantOK)
		}
	}
}

func TestCheckClearsStagedWhenSameTagAssetDiffers(t *testing.T) {
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("first-asset-bytes"))
	cacheDir := t.TempDir()
	svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.StartDownload(); err != nil {
		t.Fatal(err)
	}
	st := waitDownloadTerminal(t, svc)
	if st.State != "ready" || st.Staged == nil {
		t.Fatalf("initial download not ready: %+v", st)
	}
	firstSHA := st.Staged.SHA256
	oldPath := st.Staged.Path

	newData := []byte("second-asset-bytes-different-digest")
	h.assetData = newData
	h.checksum = checksumBody(map[string][]byte{h.assetName: digestBytes(newData)})
	for i := range h.release.Assets {
		if h.release.Assets[i].Name == h.assetName {
			h.release.Assets[i].Size = int64(len(newData))
		}
	}
	res, err := svc.Check(context.Background(), CheckParams{})
	if err != nil {
		t.Fatal(err)
	}
	if res.Asset == nil || res.Asset.SHA256 == firstSHA {
		t.Fatalf("expected changed release asset, got %+v", res.Asset)
	}
	st = svc.Status()
	if st.State != "idle" || st.Staged != nil || st.Download != nil {
		t.Fatalf("stale staged artifact not cleared after same-tag asset change: %+v", st)
	}
	if st.Check == nil || st.Check.Asset == nil || st.Check.Asset.SHA256 != res.Asset.SHA256 {
		t.Fatalf("check not updated: %+v", st.Check)
	}
	if _, err := os.Stat(oldPath); !os.IsNotExist(err) {
		t.Fatalf("superseded staged artifact still exists at %s: %v", oldPath, err)
	}
	// Install refuses stale state instead of handing off the old digest.
	if _, err := svc.Install(); CodeOf(err) != ErrCodeNotStaged {
		t.Fatalf("Install after stale staged clear = %v", err)
	}
}

func TestVerifyFileHashCtxHonorsCanceledContext(t *testing.T) {
	path := filepath.Join(t.TempDir(), "artifact.bin")
	data := []byte("verify-file-hash-ctx-bytes")
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	digest := sha256String(data)
	if err := verifyFileHashCtx(context.Background(), path, int64(len(data)), digest); err != nil {
		t.Fatalf("baseline verifyFileHashCtx: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := verifyFileHashCtx(ctx, path, int64(len(data)), digest); !errors.Is(err, context.Canceled) {
		t.Fatalf("verifyFileHashCtx canceled = %v, want context.Canceled", err)
	}
}

func TestPersistedCheckRejectsAssetFieldsWhenNoUpdate(t *testing.T) {
	svc := &Service{opts: Options{
		CurrentVersion: "0.1.0",
		Platform:       "darwin",
		Arch:           "arm64",
		Repository:     DefaultRepository,
	}}
	base := CheckResult{
		CurrentVersion:  "0.1.0",
		LatestTag:       "v0.1.0",
		LatestVersion:   "0.1.0",
		UpdateAvailable: false,
	}
	if !svc.validatePersistedCheck(&base) {
		t.Fatal("baseline up-to-date check rejected")
	}
	withError := base
	withError.AssetError = &ErrorInfo{Code: ErrCodeNoAsset, Message: "no asset"}
	if svc.validatePersistedCheck(&withError) {
		t.Fatal("up-to-date check with asset_error accepted")
	}
	name, kind, err := expectedAssetName("v0.1.0", "0.1.0", "darwin", "arm64", "dmg")
	if err != nil {
		t.Fatal(err)
	}
	withAsset := base
	withAsset.ChecksumVerified = true
	withAsset.Asset = &AssetInfo{Name: name, Size: 1, SHA256: strings.Repeat("a", 64), Kind: kind}
	if svc.validatePersistedCheck(&withAsset) {
		t.Fatal("up-to-date check with asset accepted")
	}
}
