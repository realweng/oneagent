//go:build !windows

package orchestrator_test

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"oneagent/internal/orchestrator"
)

// TestAdapterLoaderHotpatchPOSIXPermissions keeps the POSIX permission-bit
// assertions that have no Windows equivalent: Windows chmod only toggles the
// read-only attribute, and the loader intentionally skips mode-bit checks
// there (privacy comes from the user-profile NTFS ACL). The symlink swap is
// re-asserted unconditionally here since POSIX hosts always support it.
func TestAdapterLoaderHotpatchPOSIXPermissions(t *testing.T) {
	ctx := context.Background()

	// Missing root is created 0700 and resolves to built-in fallback.
	fresh := filepath.Join(t.TempDir(), "nested", "adapters")
	lFresh := orchestrator.NewAdapterLoader(fresh)
	if spec, err := lFresh.Resolve(ctx, "claude", "/tmp"); err != nil || spec != nil {
		t.Fatalf("fresh root Resolve = %+v, %v; want nil, nil", spec, err)
	}
	if fi, err := os.Stat(fresh); err != nil || fi.Mode().Perm() != 0o700 {
		t.Fatalf("fresh root perms = %v err=%v, want 0700", fi, err)
	}

	root := t.TempDir()
	adapterPath, sha := writeLoaderFixture(t, root, "claude", "#!/bin/sh\nexit 0\n")
	loader := orchestrator.NewAdapterLoader(root)

	// Baseline: the fixture resolves cleanly before permission tampering.
	if spec, err := loader.Resolve(ctx, "claude", "/tmp"); err != nil || spec == nil || spec.Source != "hotpatch" {
		t.Fatalf("baseline Resolve = %+v, %v", spec, err)
	}

	// Loosen adapter permissions => fail closed even though content matches.
	if err := os.WriteFile(adapterPath, []byte("#!/bin/sh\nexit 0\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(adapterPath, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("loose adapter perms err = %v, want ErrAdapterChecksumMismatch", err)
	}
	_ = os.Chmod(adapterPath, 0o700)

	// Manifest with group/world perms => fail closed.
	mfPath := filepath.Join(root, "manifest.json")
	_ = os.Chmod(mfPath, 0o644)
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("loose manifest perms err = %v, want ErrAdapterChecksumMismatch", err)
	}
	_ = os.Chmod(mfPath, 0o600)

	// Non-executable adapter => fail closed.
	writeLoaderManifest(t, root, "claude", loaderAdapterFile("claude"), sha)
	if err := os.Chmod(adapterPath, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("non-executable adapter err = %v, want ErrAdapterChecksumMismatch", err)
	}
	_ = os.Chmod(adapterPath, 0o700)

	// Symlink swap => fail closed.
	realAdapter := filepath.Join(root, loaderAdapterFile("real-claude"))
	if err := os.Rename(adapterPath, realAdapter); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(realAdapter, adapterPath); err != nil {
		t.Fatal(err)
	}
	if _, err := loader.Resolve(ctx, "claude", "/tmp"); !errors.Is(err, orchestrator.ErrAdapterChecksumMismatch) {
		t.Fatalf("symlink adapter err = %v, want ErrAdapterChecksumMismatch", err)
	}
}
