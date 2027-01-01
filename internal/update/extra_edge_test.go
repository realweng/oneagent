package update

import (
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestCheckBusyMatrixWhileChecking(t *testing.T) {
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("busy-data"))
	entered := make(chan struct{})
	release := make(chan struct{})
	var once sync.Once
	h.setAPIResp(func(*http.Request) (*http.Response, error) {
		once.Do(func() { close(entered) })
		<-release
		return resp(500, nil, nil), nil
	})
	svc := h.newService(t)
	type checkRes struct {
		res CheckResult
		err error
	}
	done := make(chan checkRes, 1)
	go func() {
		res, err := svc.Check(context.Background(), CheckParams{})
		done <- checkRes{res, err}
	}()
	<-entered
	waitFor(t, 2*time.Second, func() bool { return svc.Status().State == "checking" })
	if st := svc.Status(); st.State != "checking" || st.Error != nil {
		t.Fatalf("unexpected checking status: %+v", st)
	}
	if _, err := svc.Check(context.Background(), CheckParams{}); CodeOf(err) != ErrCodeBusy {
		t.Fatalf("Check during check: %v", err)
	}
	if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeBusy {
		t.Fatalf("StartDownload during check: %v", err)
	}
	if _, err := svc.Install(); CodeOf(err) != ErrCodeBusy {
		t.Fatalf("Install during check: %v", err)
	}
	if st, err := svc.Cancel(); err != nil || st.State != "checking" {
		t.Fatalf("Cancel during check: st=%+v err=%v", st, err)
	}
	close(release)
	r := <-done
	if CodeOf(r.err) != ErrCodeCheckFailed {
		t.Fatalf("Check error = %v", r.err)
	}
	if st := svc.Status(); st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeCheckFailed {
		t.Fatalf("unexpected post-check status: %+v", st)
	}
}

func TestCheckContextCancellationRecovers(t *testing.T) {
	h := newHarness(t, "darwin", "arm64", "", "v0.3.0", "0.3.0", []byte("cancel-data"))
	var blockCtx sync.Once
	blocked := make(chan struct{})
	h.setAPIResp(func(req *http.Request) (*http.Response, error) {
		blockCtx.Do(func() { close(blocked) })
		<-req.Context().Done()
		return nil, req.Context().Err()
	})
	svc := h.newService(t)
	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		<-blocked
		time.Sleep(20 * time.Millisecond)
		cancel()
	}()
	_, err := svc.Check(ctx, CheckParams{})
	if CodeOf(err) != ErrCodeCancelledExternal {
		t.Fatalf("canceled Check error = %v (%s)", err, CodeOf(err))
	}
	st := svc.Status()
	if st.State == "checking" {
		t.Fatalf("service stuck in checking after cancellation: %+v", st)
	}
	h.setAPIResp(nil)
	res, err := svc.Check(context.Background(), CheckParams{})
	if err != nil || res.LatestVersion != "0.3.0" || res.Asset == nil {
		t.Fatalf("Check after cancellation: res=%+v err=%v", res, err)
	}
	if st := svc.Status(); st.State != "idle" || st.Error != nil || st.Check == nil {
		t.Fatalf("unexpected recovery status: %+v", st)
	}
}

func TestCheckClearsStagedOnNewTagOrMissingAsset(t *testing.T) {
	t.Run("new tag clears old staged and directory", func(t *testing.T) {
		data := []byte("old-version-data")
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		cacheDir := t.TempDir()
		svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check v0.2.0: %v", err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		if st := waitDownloadTerminal(t, svc); st.State != "ready" || st.Staged == nil {
			t.Fatalf("not ready: %+v", st)
		}
		svc.Close()

		h3 := newHarness(t, "darwin", "arm64", "", "v0.3.0", "0.3.0", []byte("new-version-data"))
		svc3 := h3.newService(t, func(o *Options) { o.CacheDir = cacheDir })
		if st := svc3.Status(); st.State != "ready" || st.Staged == nil {
			t.Fatalf("staged not loaded before new check: %+v", st)
		}
		res, err := svc3.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("Check v0.3.0: %v", err)
		}
		if !res.UpdateAvailable || res.Asset == nil || res.LatestVersion != "0.3.0" {
			t.Fatalf("unexpected v0.3.0 check: %+v", res)
		}
		st := svc3.Status()
		if st.State != "idle" || st.Staged != nil || st.Download != nil || st.Check == nil || st.Check.LatestTag != "v0.3.0" {
			t.Fatalf("old staged not cleared on new tag: %+v", st)
		}
		if _, err := os.Stat(filepath.Join(cacheDir, "v0.2.0")); !os.IsNotExist(err) {
			t.Fatalf("old tag dir not cleaned: %v", err)
		}
		ps := readPersistedStateFile(t, cacheDir)
		if ps.Staged != nil || ps.Check == nil || ps.Check.LatestTag != "v0.3.0" {
			t.Fatalf("persisted state after new tag check: %+v", ps)
		}
	})

	t.Run("same tag missing asset clears staged", func(t *testing.T) {
		data := []byte("same-tag-data")
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		svc := h.newService(t)
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		if st := waitDownloadTerminal(t, svc); st.State != "ready" || st.Staged == nil {
			t.Fatalf("not ready: %+v", st)
		}
		h.setAPIResp(func(*http.Request) (*http.Response, error) {
			return jsonResp(200, makeRelease("v0.2.0", "0.2.0", "no assets"), nil), nil
		})
		res, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("second Check: %v", err)
		}
		if !res.UpdateAvailable || res.Asset != nil || res.AssetError == nil || res.AssetError.Code != ErrCodeNoAsset {
			t.Fatalf("unexpected check result: %+v", res)
		}
		st := svc.Status()
		if st.State != "idle" || st.Staged != nil || st.Download != nil || st.Check == nil || st.Check.Asset != nil {
			t.Fatalf("staged not cleared when asset disappeared: %+v", st)
		}
		if st.Staged == nil {
			ps := readPersistedStateFile(t, svc.opts.CacheDir)
			if ps.Staged != nil {
				t.Fatalf("staged still persisted: %+v", ps)
			}
		}
	})
}

func TestHandoffEdgeCases(t *testing.T) {
	t.Run("macOS open failure is install failed", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		svc := h.newService(t, func(o *Options) {
			o.OpenFunc = func(string, string) error { return errors.New("open failed") }
		})
		_, err := svc.handoffArtifact(StagedArtifact{Version: "0.2.0", Name: h.assetName, Kind: "dmg", Path: "/tmp/x.dmg"}, AssetInfo{Name: h.assetName, Kind: "dmg"})
		if CodeOf(err) != ErrCodeInstallFailed {
			t.Fatalf("macOS open failure = %v, want %s", err, ErrCodeInstallFailed)
		}
	})

	t.Run("unsupported platform and artifact kinds", func(t *testing.T) {
		h := newHarness(t, "linux", "amd64", "deb", "v0.2.0", "0.2.0", []byte("x"))
		svc := h.newService(t, func(o *Options) {
			o.OpenFunc = func(string, string) error { return nil }
		})
		staged := StagedArtifact{Version: "0.2.0", Name: "wrong.dmg", Kind: "dmg", Path: "/tmp/wrong.dmg"}
		asset := AssetInfo{Name: "wrong.dmg", Kind: "dmg"}
		if _, err := svc.handoffArtifact(staged, asset); CodeOf(err) != ErrCodeUnsupported {
			t.Fatalf("linux dmg kind = %v", err)
		}
		svc.opts.Platform = "windows"
		if _, err := svc.handoffArtifact(staged, asset); CodeOf(err) != ErrCodeUnsupported {
			t.Fatalf("windows dmg kind = %v", err)
		}
		svc.opts.Platform = "freebsd"
		if _, err := svc.handoffArtifact(staged, asset); CodeOf(err) != ErrCodeUnsupported {
			t.Fatalf("freebsd platform = %v", err)
		}
	})

	t.Run("windows ShellExecute preserves special characters", func(t *testing.T) {
		h := newHarness(t, "windows", "arm64", "", "v0.2.0", "0.2.0", []byte("x"))
		var opener, opened string
		svc := h.newService(t, func(o *Options) {
			o.OpenFunc = func(op, path string) error {
				opener, opened = op, path
				return nil
			}
		})
		weird := filepath.Join(t.TempDir(), `up &%!"' $(x) `+"`tick`", productName+"-0.2.0-windows-arm64.msix")
		ir, err := svc.handoffArtifact(StagedArtifact{Version: "0.2.0", Name: filepath.Base(weird), Kind: "msix", Path: weird}, AssetInfo{Name: filepath.Base(weird), Kind: "msix"})
		if err != nil {
			t.Fatalf("handoff: %v", err)
		}
		if ir.Status != "installer_launched" || opener != "" || opened != weird || ir.ArtifactPath != weird {
			t.Fatalf("path mangled: result=%+v opener=%q opened=%q want=%q", ir, opener, opened, weird)
		}
	})
}

func TestSymlinkTagDirAndTempPartRejected(t *testing.T) {
	t.Run("tag directory symlink", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("tag-symlink"))
		cacheDir := t.TempDir()
		outside := t.TempDir()
		if err := os.Chmod(outside, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(outside, filepath.Join(cacheDir, "v0.2.0")); err != nil {
			t.Fatal(err)
		}
		svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeDownloadFailed {
			t.Fatalf("StartDownload with symlink tag dir = %v", err)
		}
		entries, err := os.ReadDir(outside)
		if err != nil {
			t.Fatal(err)
		}
		if len(entries) != 0 {
			t.Fatalf("symlink tag target modified: %v", entries)
		}
		if st := svc.Status(); st.State != "idle" || st.Check == nil || st.Staged != nil {
			t.Fatalf("unexpected status: %+v", st)
		}
	})

	t.Run("part file symlink", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("part-symlink"))
		cacheDir := t.TempDir()
		svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		tagDir := filepath.Join(cacheDir, "v0.2.0")
		if err := os.Mkdir(tagDir, 0o700); err != nil {
			t.Fatal(err)
		}
		outside := filepath.Join(t.TempDir(), "outside.bin")
		if err := os.WriteFile(outside, []byte("unchanged"), 0o600); err != nil {
			t.Fatal(err)
		}
		partLink := filepath.Join(tagDir, h.assetName+".1.part")
		if err := os.Symlink(outside, partLink); err != nil {
			t.Fatal(err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		st := waitDownloadTerminal(t, svc)
		if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeDownloadFailed || st.Check == nil {
			t.Fatalf("unexpected part symlink status: %+v", st)
		}
		got, err := os.ReadFile(outside)
		if err != nil || string(got) != "unchanged" {
			t.Fatalf("outside target modified: %q err=%v", got, err)
		}
		if _, err := os.Lstat(partLink); err == nil {
			// The temp cleanup removes the symlink itself; either way the target
			// must never be written.
			t.Logf("part symlink still present")
		}
	})
}

func TestClassifyDownloadCauseAndProgressWriter(t *testing.T) {
	t.Run("timeout cause", func(t *testing.T) {
		ctx, cancel := context.WithTimeoutCause(context.Background(), time.Nanosecond, errDownloadTimeout)
		defer cancel()
		<-ctx.Done()
		e := classifyDownloadCause(ctx, nil)
		if e.Code != ErrCodeDownloadFailed || !strings.Contains(e.Message, "timed out") {
			t.Fatalf("timeout cause = %+v", e)
		}
	})
	t.Run("stall cause", func(t *testing.T) {
		ctx, cancel := context.WithCancelCause(context.Background())
		cancel(errStalled)
		e := classifyDownloadCause(ctx, nil)
		if e.Code != ErrCodeDownloadFailed || !strings.Contains(e.Message, "stalled") {
			t.Fatalf("stall cause = %+v", e)
		}
	})
	t.Run("user cancel cause", func(t *testing.T) {
		ctx, cancel := context.WithCancelCause(context.Background())
		cancel(errUserCanceled)
		e := classifyDownloadCause(ctx, nil)
		if e.Code != ErrCodeCancelledExternal {
			t.Fatalf("cancel cause = %+v", e)
		}
	})
	t.Run("progress percent capped until finalize", func(t *testing.T) {
		svc := &Service{
			status:      Status{Download: &DownloadStatus{TotalBytes: 100, State: "downloading"}},
			downloadGen: 1,
		}
		p := &progressWriter{s: svc, gen: 1, w: io.Discard}
		if n, err := p.Write(make([]byte, 50)); n != 50 || err != nil {
			t.Fatalf("write: %d %v", n, err)
		}
		if d := svc.status.Download; d.BytesDownloaded != 50 || d.Percent != 50 {
			t.Fatalf("progress after 50: %+v", d)
		}
		if _, err := p.Write(make([]byte, 60)); err != nil {
			t.Fatal(err)
		}
		if d := svc.status.Download; d.BytesDownloaded != 110 || d.Percent != 99 {
			t.Fatalf("progress after 110: %+v", d)
		}
	})
}

func TestStatusDeepCopyIsolation(t *testing.T) {
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("copy-data"))
	var svc *Service
	svc = h.newService(t, func(o *Options) {
		o.OnState = func(st Status) {
			if st.Check != nil && st.Check.Asset != nil {
				st.Check.Asset.Name = "mutated-by-callback"
				st.Check.Notes = "mutated"
			}
			if st.Error != nil {
				st.Error.Message = "mutated"
			}
		}
	})
	res, err := svc.Check(context.Background(), CheckParams{})
	if err != nil {
		t.Fatalf("Check: %v", err)
	}
	if res.Asset == nil || res.Asset.Name != h.assetName {
		t.Fatalf("Check result mutated via callback: %+v", res)
	}
	st := svc.Status()
	if st.Check == nil || st.Check.Asset == nil || st.Check.Asset.Name != h.assetName || st.Check.Notes == "mutated" {
		t.Fatalf("status mutated via callback: %+v", st)
	}
	// Mutating a returned Status must not affect internal state.
	st.Check.Asset.Name = "caller-mutated"
	st.Check.Notes = "caller"
	st.State = "hacked"
	again := svc.Status()
	if again.State != "idle" || again.Check == nil || again.Check.Asset == nil || again.Check.Asset.Name != h.assetName || again.Check.Notes == "mutated" {
		t.Fatalf("status not deep copied: %+v", again)
	}
}
