//go:build windows

package orchestrator_test

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"oneagent/internal/orchestrator"
)

// TestAdapterLoaderHotpatchWindowsExecutableExtensions covers the Windows-only
// validation branch: hot-patch adapters are validated by executable extension
// (.exe/.com/.bat/.cmd) because Windows mode bits do not encode ACLs.
func TestAdapterLoaderHotpatchWindowsExecutableExtensions(t *testing.T) {
	ctx := context.Background()

	// Missing root is created as a directory and resolves to built-in fallback.
	fresh := filepath.Join(t.TempDir(), "nested", "adapters")
	lFresh := orchestrator.NewAdapterLoader(fresh)
	if spec, err := lFresh.Resolve(ctx, "claude", "/tmp"); err != nil || spec != nil {
		t.Fatalf("fresh root Resolve = %+v, %v; want nil, nil", spec, err)
	}
	if fi, err := os.Stat(fresh); err != nil || !fi.IsDir() {
		t.Fatalf("fresh root stat = %v err=%v, want directory", fi, err)
	}

	for _, ext := range []string{".exe", ".com", ".bat", ".cmd"} {
		t.Run("allowed "+ext, func(t *testing.T) {
			root := t.TempDir()
			content := "@echo off\r\nexit /b 0\r\n"
			file := "claude" + ext
			adapterPath := filepath.Join(root, file)
			if err := os.WriteFile(adapterPath, []byte(content), 0o700); err != nil {
				t.Fatal(err)
			}
			writeLoaderManifest(t, root, "claude", file, sha256Hex(content))
			loader := orchestrator.NewAdapterLoader(root)
			spec, err := loader.Resolve(ctx, "claude", "/tmp")
			if err != nil || spec == nil {
				t.Fatalf("Resolve = %+v, %v; want hotpatch spec", spec, err)
			}
			if spec.Source != "hotpatch" || spec.Command != adapterPath || !spec.SupportsPermissionInterception {
				t.Fatalf("unexpected hotpatch spec: %+v", spec)
			}
		})
	}

	t.Run("non-executable extension rejected", func(t *testing.T) {
		root := t.TempDir()
		content := "plain text payload"
		adapterPath := filepath.Join(root, "claude")
		if err := os.WriteFile(adapterPath, []byte(content), 0o700); err != nil {
			t.Fatal(err)
		}
		writeLoaderManifest(t, root, "claude", "claude", sha256Hex(content))
		loader := orchestrator.NewAdapterLoader(root)
		if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
			t.Fatalf("non-executable extension err = %v, want ErrAdapterChecksumMismatch", err)
		}
	})

	t.Run("tampered content fails closed", func(t *testing.T) {
		root := t.TempDir()
		file := "claude.exe"
		content := "MZ-fake-adapter-v1"
		adapterPath := filepath.Join(root, file)
		if err := os.WriteFile(adapterPath, []byte(content), 0o700); err != nil {
			t.Fatal(err)
		}
		writeLoaderManifest(t, root, "claude", file, sha256Hex(content))
		if err := os.WriteFile(adapterPath, []byte("MZ-fake-adapter-evil"), 0o700); err != nil {
			t.Fatal(err)
		}
		loader := orchestrator.NewAdapterLoader(root)
		if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
			t.Fatalf("tampered Resolve err = %v, want ErrAdapterChecksumMismatch", err)
		}
	})
}
