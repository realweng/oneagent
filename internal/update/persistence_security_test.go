package update

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func prepareReadyState(t *testing.T, data []byte) (*harness, string) {
	t.Helper()
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
	cacheDir := t.TempDir()
	svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatalf("Check: %v", err)
	}
	if _, err := svc.StartDownload(); err != nil {
		t.Fatalf("StartDownload: %v", err)
	}
	st := waitDownloadTerminal(t, svc)
	if st.State != "ready" || st.Staged == nil {
		t.Fatalf("not ready: %+v", st)
	}
	svc.Close()
	return h, cacheDir
}

func readPersistedStateFile(t *testing.T, cacheDir string) persistedState {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(cacheDir, "state.json"))
	if err != nil {
		t.Fatalf("read state.json: %v", err)
	}
	var ps persistedState
	if err := json.Unmarshal(b, &ps); err != nil {
		t.Fatalf("decode state.json: %v (%s)", err, b)
	}
	return ps
}

func writePersistedStateFile(t *testing.T, cacheDir string, ps persistedState) {
	t.Helper()
	b, err := json.Marshal(ps)
	if err != nil {
		t.Fatalf("marshal state: %v", err)
	}
	if err := os.WriteFile(filepath.Join(cacheDir, "state.json"), b, 0o600); err != nil {
		t.Fatalf("write state: %v", err)
	}
}

func newReloadService(t *testing.T, cacheDir string, mut ...func(*Options)) *Service {
	t.Helper()
	opts := Options{
		CurrentVersion: "0.1.0",
		Platform:       "darwin",
		Arch:           "arm64",
		CacheDir:       cacheDir,
		Transport: &fakeTransport{handler: func(*http.Request) (*http.Response, error) {
			t.Errorf("unexpected network during state load")
			return resp(500, nil, nil), nil
		}},
		OpenFunc: func(string, string) error {
			t.Errorf("unexpected opener during state load")
			return nil
		},
		Env:      func(string) string { return "" },
		LookPath: func(string) (string, error) { return "", io.EOF },
		Now:      func() time.Time { return time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC) },
	}
	for _, fn := range mut {
		fn(&opts)
	}
	svc, err := NewService(opts)
	if err != nil {
		t.Fatalf("NewService reload: %v", err)
	}
	t.Cleanup(svc.Close)
	return svc
}

func TestCorruptOrInvalidStateResetsCleanly(t *testing.T) {
	cases := []struct {
		name   string
		mutate func(t *testing.T, cacheDir string, statePath string)
	}{
		{"malformed json", func(t *testing.T, _ string, statePath string) {
			if err := os.WriteFile(statePath, []byte("{truncated"), 0o600); err != nil {
				t.Fatal(err)
			}
		}},
		{"future schema", func(t *testing.T, cacheDir string, _ string) {
			ps := readPersistedStateFile(t, cacheDir)
			ps.SchemaVersion = 2
			writePersistedStateFile(t, cacheDir, ps)
		}},
		{"repository mismatch", func(t *testing.T, cacheDir string, _ string) {
			ps := readPersistedStateFile(t, cacheDir)
			ps.Repository = "other/repo"
			writePersistedStateFile(t, cacheDir, ps)
		}},
		{"current version mismatch", func(t *testing.T, cacheDir string, _ string) {
			ps := readPersistedStateFile(t, cacheDir)
			ps.CurrentVersion = "9.9.9"
			writePersistedStateFile(t, cacheDir, ps)
		}},
		{"oversized state", func(t *testing.T, _ string, statePath string) {
			if err := os.WriteFile(statePath, bytes.Repeat([]byte("a"), MaxStateBytes+1), 0o600); err != nil {
				t.Fatal(err)
			}
		}},
		{"invalid check asset kind", func(t *testing.T, cacheDir string, _ string) {
			ps := readPersistedStateFile(t, cacheDir)
			ps.Check.Asset.Kind = "deb"
			writePersistedStateFile(t, cacheDir, ps)
		}},
		{"invalid asset url", func(t *testing.T, cacheDir string, _ string) {
			ps := readPersistedStateFile(t, cacheDir)
			ps.AssetURL = "https://evil.example/asset.dmg"
			writePersistedStateFile(t, cacheDir, ps)
		}},
		{"orphan staged without check", func(t *testing.T, cacheDir string, _ string) {
			ps := readPersistedStateFile(t, cacheDir)
			ps.Check = nil
			ps.AssetURL = ""
			writePersistedStateFile(t, cacheDir, ps)
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, cacheDir := prepareReadyState(t, []byte("state-data"))
			statePath := filepath.Join(cacheDir, "state.json")
			tc.mutate(t, cacheDir, statePath)
			svc := newReloadService(t, cacheDir)
			st := svc.Status()
			if st.State != "idle" || st.Check != nil || st.Staged != nil || st.LastInstall != nil || st.Download != nil || st.Error != nil {
				t.Fatalf("invalid state not reset: %+v", st)
			}
			// The clean reset is persisted atomically with 0600 permissions on POSIX platforms.
			fi, err := os.Stat(statePath)
			if err != nil || (runtime.GOOS != "windows" && fi.Mode().Perm() != 0o600) {
				t.Fatalf("clean state file: %v err=%v", fi, err)
			}
			ps := readPersistedStateFile(t, cacheDir)
			if ps.SchemaVersion != SchemaVersion || ps.Repository != DefaultRepository || ps.CurrentVersion != "0.1.0" || ps.Check != nil || ps.Staged != nil || ps.LastInstall != nil || ps.ETag != "" || ps.AssetURL != "" {
				t.Fatalf("clean reset state unexpected: %+v", ps)
			}
			// Orphaned artifacts under the orphaned tag directory are cleaned.
			if _, err := os.Stat(filepath.Join(cacheDir, "v0.2.0")); !os.IsNotExist(err) {
				t.Fatalf("orphan tag directory not cleaned: err=%v", err)
			}
		})
	}
}

func TestUnsafeStatePathsAreNotClobbered(t *testing.T) {
	t.Run("state symlink", func(t *testing.T) {
		_, cacheDir := prepareReadyState(t, []byte("symlink-state"))
		statePath := filepath.Join(cacheDir, "state.json")
		outside := filepath.Join(t.TempDir(), "outside.json")
		valid, err := os.ReadFile(statePath)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(outside, valid, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Remove(statePath); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(outside, statePath); err != nil {
			t.Fatal(err)
		}
		svc := newReloadService(t, cacheDir)
		st := svc.Status()
		if st.State != "idle" || st.Check != nil || st.Staged != nil {
			t.Fatalf("symlink state loaded: %+v", st)
		}
		fi, err := os.Lstat(statePath)
		if err != nil || fi.Mode()&os.ModeSymlink == 0 {
			t.Fatalf("state symlink was replaced: %v err=%v", fi, err)
		}
		after, err := os.ReadFile(outside)
		if err != nil || !bytes.Equal(after, valid) {
			t.Fatalf("outside symlink target modified: err=%v", err)
		}
		// Reset could not overwrite the unsafe path; cleanup still removes the
		// orphaned tag directory.
		if _, err := os.Stat(filepath.Join(cacheDir, "v0.2.0")); !os.IsNotExist(err) {
			t.Fatalf("orphan tag dir not cleaned: %v", err)
		}
	})

	t.Run("state directory", func(t *testing.T) {
		_, cacheDir := prepareReadyState(t, []byte("dir-state"))
		statePath := filepath.Join(cacheDir, "state.json")
		if err := os.Remove(statePath); err != nil {
			t.Fatal(err)
		}
		if err := os.Mkdir(statePath, 0o700); err != nil {
			t.Fatal(err)
		}
		svc := newReloadService(t, cacheDir)
		if st := svc.Status(); st.State != "idle" || st.Check != nil || st.Staged != nil {
			t.Fatalf("directory state loaded: %+v", st)
		}
		if fi, err := os.Lstat(statePath); err != nil || !fi.IsDir() {
			t.Fatalf("state directory was replaced: %v err=%v", fi, err)
		}
	})

	t.Run("broad cache permissions rejected without modification", func(t *testing.T) {
		if runtime.GOOS == "windows" {
			t.Skip("POSIX permission bits are not enforced on Windows; reparse points are checked instead")
		}
		_, cacheDir := prepareReadyState(t, []byte("perm-state"))
		statePath := filepath.Join(cacheDir, "state.json")
		before, err := os.ReadFile(statePath)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.Chmod(cacheDir, 0o755); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(cacheDir, 0o700) })
		svc := newReloadService(t, cacheDir)
		if st := svc.Status(); st.State != "idle" || st.Check != nil || st.Staged != nil {
			t.Fatalf("state loaded from broad cache dir: %+v", st)
		}
		after, err := os.ReadFile(statePath)
		if err != nil || !bytes.Equal(after, before) {
			t.Fatalf("unsafe cache state file modified: err=%v", err)
		}
		if _, err := os.Stat(filepath.Join(cacheDir, "v0.2.0")); err != nil {
			t.Fatalf("unsafe cache tag dir modified: %v", err)
		}
	})
}

func TestCacheRootSymlinkRejected(t *testing.T) {
	h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", []byte("symlink-cache"))
	target := t.TempDir()
	if err := os.Chmod(target, 0o700); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(t.TempDir(), "updates")
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	svc := h.newService(t, func(o *Options) { o.CacheDir = link })
	if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
		t.Fatalf("Check: %v", err)
	}
	if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeDownloadFailed {
		t.Fatalf("StartDownload with symlink cache = %v", err)
	}
	entries, err := os.ReadDir(target)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 0 {
		t.Fatalf("symlink target modified: %v", entries)
	}
	st := svc.Status()
	if st.State != "idle" || st.Check == nil || st.Staged != nil {
		t.Fatalf("unexpected status after rejected symlink cache: %+v", st)
	}
}

func TestStagedValidationDropsOnlyStaged(t *testing.T) {
	data := []byte("staged-validation-data")
	cases := []struct {
		name   string
		mutate func(t *testing.T, cacheDir string, ps *persistedState)
	}{
		{"path outside", func(t *testing.T, cacheDir string, ps *persistedState) {
			ps.Staged.Path = filepath.Join(cacheDir, "..", "outside", ps.Staged.Name)
		}},
		{"path wrong tag dir", func(t *testing.T, cacheDir string, ps *persistedState) {
			ps.Staged.Path = filepath.Join(cacheDir, "v9.9.9", ps.Staged.Name)
		}},
		{"verified false", func(_ *testing.T, _ string, ps *persistedState) {
			ps.Staged.Verified = false
		}},
		{"sha mismatch", func(_ *testing.T, _ string, ps *persistedState) {
			ps.Staged.SHA256 = strings.Repeat("0", 64)
		}},
		{"kind mismatch", func(_ *testing.T, _ string, ps *persistedState) {
			ps.Staged.Kind = "deb"
		}},
		{"name mismatch", func(_ *testing.T, _ string, ps *persistedState) {
			ps.Staged.Name = productName + "-0.2.0-macos-x86_64.dmg"
		}},
		{"tag mismatch", func(_ *testing.T, _ string, ps *persistedState) {
			ps.Staged.Tag = "v0.3.0"
		}},
		{"size mismatch", func(_ *testing.T, _ string, ps *persistedState) {
			ps.Staged.Size++
		}},
		{"missing artifact file", func(t *testing.T, _ string, ps *persistedState) {
			if err := os.Remove(ps.Staged.Path); err != nil {
				t.Fatal(err)
			}
		}},
		{"artifact replaced by symlink", func(t *testing.T, _ string, ps *persistedState) {
			outside := filepath.Join(t.TempDir(), "decoy.dmg")
			if err := os.WriteFile(outside, data, 0o600); err != nil {
				t.Fatal(err)
			}
			if err := os.Remove(ps.Staged.Path); err != nil {
				t.Fatal(err)
			}
			if err := os.Symlink(outside, ps.Staged.Path); err != nil {
				t.Fatal(err)
			}
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, cacheDir := prepareReadyState(t, data)
			ps := readPersistedStateFile(t, cacheDir)
			if ps.Staged == nil || ps.Check == nil {
				t.Fatalf("setup state missing staged/check: %+v", ps)
			}
			tc.mutate(t, cacheDir, &ps)
			writePersistedStateFile(t, cacheDir, ps)
			svc := newReloadService(t, cacheDir)
			st := svc.Status()
			if st.State != "idle" || st.Staged != nil || st.Error != nil || st.Check == nil || st.Check.LatestVersion != "0.2.0" || !st.Check.UpdateAvailable || st.Check.Asset == nil {
				t.Fatalf("staged mismatch should drop only staged: %+v", st)
			}
			cleaned := readPersistedStateFile(t, cacheDir)
			if cleaned.Staged != nil || cleaned.Check == nil {
				t.Fatalf("cleaned state file unexpected: %+v", cleaned)
			}
			if tc.name == "artifact replaced by symlink" {
				if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeDownloadFailed {
					t.Fatalf("StartDownload with symlink target = %v", err)
				}
				if fi, err := os.Lstat(filepath.Join(cacheDir, "v0.2.0", st.Check.Asset.Name)); err != nil || fi.Mode()&os.ModeSymlink == 0 {
					t.Fatalf("symlink target was clobbered: %v err=%v", fi, err)
				}
			}
		})
	}
}

func TestInstallRejectsTamperedStagedArtifact(t *testing.T) {
	t.Run("content tampered then recovery download", func(t *testing.T) {
		data := []byte("0123456789abcdef")
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		allowOpen := false
		opened := 0
		svc := h.newService(t, func(o *Options) {
			o.OpenFunc = func(opener, path string) error {
				opened++
				if !allowOpen {
					t.Errorf("opener called for corrupt artifact")
				}
				return nil
			}
		})
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		st := waitDownloadTerminal(t, svc)
		if st.Staged == nil {
			t.Fatalf("not staged: %+v", st)
		}
		stagedPath := st.Staged.Path
		corrupt := []byte("XXXXXXXXXXXXXXXX")
		if len(corrupt) != len(data) {
			t.Fatal("bad test fixture length")
		}
		if err := os.WriteFile(stagedPath, corrupt, 0o644); err != nil {
			t.Fatal(err)
		}
		if _, err := svc.Install(); CodeOf(err) != ErrCodeChecksumMismatch {
			t.Fatalf("Install corrupt = %v", err)
		}
		if opened != 0 {
			t.Fatalf("opener called on corrupt artifact")
		}
		st = svc.Status()
		if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeChecksumMismatch || st.Staged != nil || st.Check == nil || st.LastInstall != nil {
			t.Fatalf("unexpected status after corrupt install: %+v", st)
		}
		if _, err := os.Stat(stagedPath); !os.IsNotExist(err) {
			t.Fatalf("corrupt staged file not removed: %v", err)
		}
		if _, err := svc.Install(); CodeOf(err) != ErrCodeNotStaged {
			t.Fatalf("Install after clearing staged = %v", err)
		}
		// Recovery: re-download and install cleanly.
		allowOpen = true
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("recovery StartDownload: %v", err)
		}
		if st := waitDownloadTerminal(t, svc); st.State != "ready" || st.Staged == nil {
			t.Fatalf("recovery not ready: %+v", st)
		}
		if ir, err := svc.Install(); err != nil || ir.Status != "installer_launched" || opened != 1 {
			t.Fatalf("recovery Install: ir=%+v err=%v opened=%d", ir, err, opened)
		}
	})

	t.Run("symlink swap rejected without following", func(t *testing.T) {
		data := []byte("symlink-swap-data")
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		opened := 0
		svc := h.newService(t, func(o *Options) {
			o.OpenFunc = func(string, string) error { opened++; return nil }
		})
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		st := waitDownloadTerminal(t, svc)
		if st.Staged == nil {
			t.Fatalf("not staged: %+v", st)
		}
		stagedPath := st.Staged.Path
		target := filepath.Join(t.TempDir(), "target.bin")
		if err := os.WriteFile(target, []byte("do-not-touch"), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Remove(stagedPath); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(target, stagedPath); err != nil {
			t.Fatal(err)
		}
		if _, err := svc.Install(); CodeOf(err) != ErrCodeChecksumMismatch {
			t.Fatalf("Install symlink swap = %v", err)
		}
		if opened != 0 {
			t.Fatalf("opener called on symlink swap")
		}
		if _, err := os.Lstat(stagedPath); !os.IsNotExist(err) {
			t.Fatalf("swapped symlink not removed: %v", err)
		}
		got, err := os.ReadFile(target)
		if err != nil || string(got) != "do-not-touch" {
			t.Fatalf("symlink target modified: %q err=%v", got, err)
		}
		st = svc.Status()
		if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeChecksumMismatch || st.Staged != nil {
			t.Fatalf("unexpected status after symlink swap: %+v", st)
		}
	})
}

func TestReloadCorruptStagedInstallRejected(t *testing.T) {
	data := []byte("reload-corrupt-data")
	_, cacheDir := prepareReadyState(t, data)
	ps := readPersistedStateFile(t, cacheDir)
	if ps.Staged == nil {
		t.Fatalf("no staged in state")
	}
	corrupt := bytes.Repeat([]byte("Y"), len(data))
	if err := os.WriteFile(ps.Staged.Path, corrupt, 0o644); err != nil {
		t.Fatal(err)
	}
	opened := 0
	svc := newReloadService(t, cacheDir, func(o *Options) {
		o.OpenFunc = func(string, string) error { opened++; return nil }
	})
	st := svc.Status()
	if st.State != "ready" || st.Staged == nil {
		t.Fatalf("expected staged metadata loaded (size matches): %+v", st)
	}
	if _, err := svc.Install(); CodeOf(err) != ErrCodeChecksumMismatch {
		t.Fatalf("Install reloaded corrupt artifact = %v", err)
	}
	if opened != 0 {
		t.Fatalf("opener called for corrupt reloaded artifact")
	}
	st = svc.Status()
	if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeChecksumMismatch || st.Staged != nil {
		t.Fatalf("unexpected status: %+v", st)
	}
	if _, err := os.Stat(ps.Staged.Path); !os.IsNotExist(err) {
		t.Fatalf("corrupt artifact not removed: %v", err)
	}
}

func TestCacheHygienePreservesCurrentAndLastInstall(t *testing.T) {
	t.Run("ready state cleanup", func(t *testing.T) {
		data := []byte("hygiene-data")
		_, cacheDir := prepareReadyState(t, data)
		oldDir := filepath.Join(cacheDir, "v0.1.0")
		if err := os.Mkdir(oldDir, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(oldDir, "old.part"), []byte("old"), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(oldDir, "stale.dmg"), []byte("stale"), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(cacheDir, "root.part"), []byte("part"), 0o600); err != nil {
			t.Fatal(err)
		}
		currentDir := filepath.Join(cacheDir, "v0.2.0")
		if err := os.WriteFile(filepath.Join(currentDir, "stale.part"), []byte("part"), 0o600); err != nil {
			t.Fatal(err)
		}
		nonTagDir := filepath.Join(cacheDir, "notes")
		if err := os.Mkdir(nonTagDir, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(nonTagDir, "keep.txt"), []byte("keep"), 0o600); err != nil {
			t.Fatal(err)
		}
		svc := newReloadService(t, cacheDir)
		st := svc.Status()
		if st.State != "ready" || st.Staged == nil {
			t.Fatalf("ready state not preserved: %+v", st)
		}
		if _, err := os.Stat(st.Staged.Path); err != nil {
			t.Fatalf("current staged artifact removed: %v", err)
		}
		for _, gone := range []string{oldDir, filepath.Join(cacheDir, "root.part"), filepath.Join(currentDir, "stale.part")} {
			if _, err := os.Lstat(gone); !os.IsNotExist(err) {
				t.Fatalf("stale path not cleaned: %s err=%v", gone, err)
			}
		}
		if _, err := os.Stat(filepath.Join(nonTagDir, "keep.txt")); err != nil {
			t.Fatalf("non-tag directory was removed: %v", err)
		}
	})

	t.Run("last_install preserved until version change", func(t *testing.T) {
		data := []byte("last-install-data")
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		cacheDir := t.TempDir()
		svc := h.newService(t, func(o *Options) {
			o.CacheDir = cacheDir
			o.OpenFunc = func(string, string) error { return nil }
		})
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		waitDownloadTerminal(t, svc)
		if _, err := svc.Install(); err != nil {
			t.Fatalf("Install: %v", err)
		}
		svc.Close()
		ps := readPersistedStateFile(t, cacheDir)
		if ps.LastInstall == nil || ps.Staged != nil {
			t.Fatalf("unexpected installed state: %+v", ps)
		}
		artifact := ps.LastInstall.ArtifactPath
		oldDir := filepath.Join(cacheDir, "v0.1.0")
		if err := os.Mkdir(oldDir, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(oldDir, "stale.part"), []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}

		reloaded := newReloadService(t, cacheDir)
		st := reloaded.Status()
		if st.State != "idle" || st.LastInstall == nil || st.LastInstall.ArtifactPath != artifact {
			t.Fatalf("last_install not restored: %+v", st)
		}
		if _, err := os.Stat(artifact); err != nil {
			t.Fatalf("last_install artifact removed: %v", err)
		}
		if _, err := os.Stat(oldDir); !os.IsNotExist(err) {
			t.Fatalf("old tag dir not removed: %v", err)
		}
		reloaded.Close()

		// A successful check for a newer version clears last_install and its
		// tag directory becomes eligible for hygiene cleanup.
		h3 := newHarness(t, "darwin", "arm64", "", "v0.3.0", "0.3.0", []byte("new-version"))
		svc3 := h3.newService(t, func(o *Options) { o.CacheDir = cacheDir })
		res, err := svc3.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("Check v0.3.0: %v", err)
		}
		if res.LatestVersion != "0.3.0" {
			t.Fatalf("unexpected check result: %+v", res)
		}
		st3 := svc3.Status()
		if st3.LastInstall != nil || st3.State != "idle" {
			t.Fatalf("new version check did not clear last_install: %+v", st3)
		}
		if _, err := os.Stat(artifact); !os.IsNotExist(err) {
			t.Fatalf("old last_install artifact not cleaned after version change: %v", err)
		}
		if _, err := os.Stat(filepath.Join(cacheDir, "v0.2.0")); !os.IsNotExist(err) {
			t.Fatalf("old last_install tag dir not cleaned: %v", err)
		}
	})
}
