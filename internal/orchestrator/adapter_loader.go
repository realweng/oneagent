package orchestrator

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"

	"oneagent/internal/diag"
)

// adapterManifestName is the manifest file expected inside the hot-patch root.
const adapterManifestName = "manifest.json"

// maxAdapterFileBytes bounds hot-patch adapter binaries; files larger are rejected without truncation.
const maxAdapterFileBytes = 256 << 20

var adapterIDPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)

// adapterManifestEntry pins one single-file hot-patch adapter.
type adapterManifestEntry struct {
	File   string   `json:"file"`
	SHA256 string   `json:"sha256"`
	Args   []string `json:"args,omitempty"`
}

// adapterManifest is the on-disk manifest.json schema.
type adapterManifest struct {
	Version  int                             `json:"version"`
	Adapters map[string]adapterManifestEntry `json:"adapters"`
}

// AdapterLoader resolves optional single-file hot-patch adapters under ~/.oneagent/adapters/<name>.
// When an adapter is pinned in manifest.json, its sha256 and filesystem permissions are validated
// fail-closed: any mismatch, missing file, symlink, or insecure permission aborts resolution with
// ErrAdapterChecksumMismatch and the adapter is never executed. When no manifest entry exists,
// Resolve returns (nil, nil) so the caller falls back to the built-in driver.
type AdapterLoader struct {
	RootDir string
}

// NewAdapterLoader creates a loader rooted at rootDir (or ~/.oneagent/adapters when empty).
func NewAdapterLoader(rootDir string) *AdapterLoader {
	return &AdapterLoader{RootDir: rootDir}
}

func (l *AdapterLoader) root() (string, error) {
	if l != nil && strings.TrimSpace(l.RootDir) != "" {
		return l.RootDir, nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", fmt.Errorf("resolve home dir: %w", err)
	}
	return filepath.Join(home, ".oneagent", "adapters"), nil
}

// Resolve returns a validated hot-patch DriverSpec or (nil, nil) to fall back to the built-in driver.
func (l *AdapterLoader) Resolve(ctx context.Context, driverID, workspacePath string) (*DriverSpec, error) {
	end := diag.StartSpan(ctx, "orchestrator", "adapter.resolve")
	root, err := l.root()
	if err != nil {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: %v", ErrAdapterChecksumMismatch, err)
	}

	// Ensure the hot-patch root exists with private permissions and verify it stays private.
	rootInfo, err := os.Lstat(root)
	if err != nil {
		if os.IsNotExist(err) {
			if mkErr := os.MkdirAll(root, 0o700); mkErr != nil {
				end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
				return nil, fmt.Errorf("%w: create adapter root: %v", ErrAdapterChecksumMismatch, mkErr)
			}
			// Directory was just created empty; nothing to resolve.
			end()
			return nil, nil
		}
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: stat adapter root: %v", ErrAdapterChecksumMismatch, err)
	}
	if !rootInfo.IsDir() || rootInfo.Mode()&os.ModeSymlink != 0 {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: adapter root %s is not a directory", ErrAdapterChecksumMismatch, root)
	}
	// Unix mode bits are not enforced on Windows (chmod is a no-op there; privacy comes
	// from the user-profile NTFS ACL), so the 0700/0600 bit checks apply on Unix only.
	if runtime.GOOS != "windows" && rootInfo.Mode().Perm()&0o077 != 0 {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: adapter root %s permissions %o must be 0700", ErrAdapterChecksumMismatch, root, rootInfo.Mode().Perm())
	}

	manifestPath := filepath.Join(root, adapterManifestName)
	mInfo, err := os.Lstat(manifestPath)
	if err != nil {
		if os.IsNotExist(err) {
			end()
			return nil, nil
		}
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: stat manifest: %v", ErrAdapterChecksumMismatch, err)
	}
	if !mInfo.Mode().IsRegular() || mInfo.Mode()&os.ModeSymlink != 0 {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: manifest must be a regular file", ErrAdapterChecksumMismatch)
	}
	if runtime.GOOS != "windows" && mInfo.Mode().Perm()&0o077 != 0 {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: manifest permissions %o must be 0600", ErrAdapterChecksumMismatch, mInfo.Mode().Perm())
	}
	if mInfo.Size() > 1<<20 {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: manifest too large", ErrAdapterChecksumMismatch)
	}
	raw, err := os.ReadFile(manifestPath)
	if err != nil {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: read manifest: %v", ErrAdapterChecksumMismatch, err)
	}
	var mf adapterManifest
	if err := json.Unmarshal(raw, &mf); err != nil {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: malformed manifest.json", ErrAdapterChecksumMismatch)
	}
	if mf.Adapters == nil {
		end()
		return nil, nil
	}
	if !adapterIDPattern.MatchString(driverID) {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: invalid driver id %q", ErrAdapterChecksumMismatch, driverID)
	}
	entry, ok := mf.Adapters[driverID]
	if !ok {
		end()
		return nil, nil
	}
	file := entry.File
	if file == "" {
		file = driverID
	}
	if file != filepath.Base(file) || file == "." || file == ".." || strings.ContainsAny(file, `/\`) {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: invalid adapter file path %q", ErrAdapterChecksumMismatch, entry.File)
	}
	want, err := hex.DecodeString(strings.TrimSpace(entry.SHA256))
	if err != nil || len(want) != sha256.Size {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: manifest sha256 for %s is malformed", ErrAdapterChecksumMismatch, driverID)
	}
	adapterPath := filepath.Join(root, file)
	aInfo, err := os.Lstat(adapterPath)
	if err != nil {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: stat adapter %s: %v", ErrAdapterChecksumMismatch, driverID, err)
	}
	if !aInfo.Mode().IsRegular() || aInfo.Mode()&os.ModeSymlink != 0 {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: adapter %s must be a regular file", ErrAdapterChecksumMismatch, driverID)
	}
	if runtime.GOOS == "windows" {
		switch strings.ToLower(filepath.Ext(file)) {
		case ".exe", ".com", ".bat", ".cmd":
			// Windows executables are validated by extension; mode bits carry no ACL meaning.
		default:
			end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
			return nil, fmt.Errorf("%w: adapter %s is not executable", ErrAdapterChecksumMismatch, driverID)
		}
	} else {
		if aInfo.Mode().Perm()&0o077 != 0 {
			end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
			return nil, fmt.Errorf("%w: adapter %s permissions %o must be 0700", ErrAdapterChecksumMismatch, driverID, aInfo.Mode().Perm())
		}
		if aInfo.Mode().Perm()&0o111 == 0 {
			end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
			return nil, fmt.Errorf("%w: adapter %s is not executable", ErrAdapterChecksumMismatch, driverID)
		}
	}
	got, err := fileSHA256(adapterPath)
	if err != nil {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: hash adapter %s: %v", ErrAdapterChecksumMismatch, driverID, err)
	}
	// Re-stat after hashing to detect a symlink/file swap between validation and hashing.
	afterInfo, err := os.Lstat(adapterPath)
	if err != nil || afterInfo.Mode()&os.ModeSymlink != 0 || !os.SameFile(aInfo, afterInfo) {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: adapter %s changed during checksum verification", ErrAdapterChecksumMismatch, driverID)
	}
	if subtle.ConstantTimeCompare(got[:], want) != 1 {
		end(slog.String("err_code", "ERR_ADAPTER_CHECKSUM_MISMATCH"))
		return nil, fmt.Errorf("%w: adapter %s sha256 mismatch", ErrAdapterChecksumMismatch, driverID)
	}
	end(slog.String("driver_id", driverID))
	return &DriverSpec{
		DriverID:                       driverID,
		Command:                        adapterPath,
		Args:                           append([]string(nil), entry.Args...),
		Source:                         "hotpatch",
		SupportsPermissionInterception: true,
		SupportsMCPInjection:           true,
	}, nil
}

func fileSHA256(path string) ([sha256.Size]byte, error) {
	var zero [sha256.Size]byte
	f, err := os.Open(path)
	if err != nil {
		return zero, err
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil {
		return zero, err
	}
	if !fi.Mode().IsRegular() {
		return zero, fmt.Errorf("not a regular file")
	}
	if fi.Size() > maxAdapterFileBytes {
		return zero, fmt.Errorf("adapter exceeds %d bytes", maxAdapterFileBytes)
	}
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(f, maxAdapterFileBytes+1))
	if err != nil {
		return zero, err
	}
	if n > maxAdapterFileBytes {
		return zero, fmt.Errorf("adapter exceeds %d bytes", maxAdapterFileBytes)
	}
	var out [sha256.Size]byte
	copy(out[:], h.Sum(nil))
	return out, nil
}
