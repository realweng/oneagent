package update

import (
	"context"
	"crypto/sha256"
	"errors"
	"io"
	"os"
	"path/filepath"
)

const dotDirName = ".oneagent"

// DefaultCacheDir returns the per-user update cache root. On Windows the
// default uses an unvirtualized user-profile path so MSIX hand-off sees real
// files; when ONEAGENT_DATA_DIR is set for tests/dev, keep the cache under the
// overridden data dir so it stays isolated from the real profile cache.
func DefaultCacheDir(platform, dataDir string) string {
	return defaultCacheDir(platform, dataDir, os.Getenv)
}

func defaultCacheDir(platform, dataDir string, getenv func(string) string) string {
	if platform == "windows" {
		if getenv == nil {
			getenv = os.Getenv
		}
		if getenv("ONEAGENT_DATA_DIR") == "" {
			if home, err := os.UserHomeDir(); err == nil && home != "" {
				return filepath.Join(home, dotDirName, "updates")
			}
		}
	}
	if dataDir == "" {
		return ""
	}
	return filepath.Join(dataDir, "updates")
}

func ensureSafeDir(path string) error {
	if path == "" {
		return errors.New("empty cache path")
	}
	if fi, err := os.Lstat(path); err != nil {
		if !os.IsNotExist(err) {
			return err
		}
		if mkErr := os.Mkdir(path, 0o700); mkErr != nil {
			if !os.IsExist(mkErr) {
				if mkAllErr := os.MkdirAll(path, 0o700); mkAllErr != nil {
					return mkAllErr
				}
			}
		}
	} else if !fi.IsDir() {
		return errors.New("cache path is not a directory")
	}
	if err := checkDirSecurity(path); err != nil {
		return err
	}
	return nil
}

func ensureCacheRoot(cacheDir string) error {
	if cacheDir == "" {
		return errors.New("cache directory is not configured")
	}
	return ensureSafeDir(filepath.Clean(cacheDir))
}

func ensureTagDir(cacheDir, tag string) (string, error) {
	if err := ensureCacheRoot(cacheDir); err != nil {
		return "", err
	}
	if err := validateTagForUse(tag); err != nil {
		return "", err
	}
	dir := filepath.Join(cacheDir, tag)
	if !filepathWithin(cacheDir, dir) {
		return "", newError(ErrCodeCheckFailed, "invalid cache tag path")
	}
	if err := ensureSafeDir(dir); err != nil {
		return "", newError(ErrCodeCheckFailed, "unsafe cache directory")
	}
	// Re-check containment after resolving existing directories.
	if !filepathWithin(cacheDir, dir) {
		return "", newError(ErrCodeCheckFailed, "invalid cache tag path")
	}
	return dir, nil
}

func verifyFileHash(path string, expectedSize int64, expectedSHA string) error {
	return verifyFileHashCtx(context.Background(), path, expectedSize, expectedSHA)
}

func verifyFileHashCtx(ctx context.Context, path string, expectedSize int64, expectedSHA string) error {
	if !validateSHA256Hex(expectedSHA) {
		return newError(ErrCodeChecksumMismatch, "expected checksum is invalid")
	}
	fi, err := os.Lstat(path)
	if err != nil {
		return newError(ErrCodeNotStaged, "staged artifact is missing")
	}
	if !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 {
		return newError(ErrCodeChecksumMismatch, "staged artifact is not a regular file")
	}
	if expectedSize > 0 && fi.Size() != expectedSize {
		return newError(ErrCodeChecksumMismatch, "staged artifact size mismatch")
	}
	f, err := secureOpenRead(path)
	if err != nil {
		return newError(ErrCodeChecksumMismatch, "unable to open staged artifact safely")
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !st.Mode().IsRegular() || (expectedSize > 0 && st.Size() != expectedSize) {
		return newError(ErrCodeChecksumMismatch, "staged artifact metadata mismatch")
	}
	h := sha256.New()
	buf := make([]byte, 64*1024)
	for {
		if ctx != nil {
			if err := ctx.Err(); err != nil {
				return err
			}
		}
		n, rerr := f.Read(buf)
		if n > 0 {
			_, _ = h.Write(buf[:n])
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			return newError(ErrCodeChecksumMismatch, "unable to read staged artifact")
		}
	}
	expected, err := hexDecode(expectedSHA)
	if err != nil || !digestsEqual(h.Sum(nil), expected) {
		return newError(ErrCodeChecksumMismatch, "staged artifact checksum mismatch")
	}
	return nil
}
