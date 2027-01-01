package orchestrator

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"

	"oneagent/internal/diag"
)

const (
	// SkillLockFilename is the deterministic lockfile written at a workspace root.
	SkillLockFilename = "skills.lock.json"
	// DefaultSkillsDir is the default workspace-relative directory scanned by `oneagent skill lock`.
	DefaultSkillsDir = ".oneagent/skills"

	maxSkillLockBytes = 1 << 20
	maxSkillFileBytes = 8 << 20
)

// SkillPin records the deterministic sha256 digest of one pinned skill source file.
type SkillPin struct {
	Path   string `json:"path"`
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

// SkillLock is the on-disk format of skills.lock.json.
type SkillLock struct {
	Version int        `json:"version"`
	Root    string     `json:"root"`
	Files   []SkillPin `json:"files"`
}

// SkillLockState summarizes lock state for UI/CLI diagnostics.
type SkillLockState struct {
	WorkspacePath string   `json:"workspace_path"`
	Locked        bool     `json:"locked"`
	LockPath      string   `json:"lock_path"`
	Root          string   `json:"root,omitempty"`
	FileCount     int      `json:"file_count"`
	Valid         bool     `json:"valid"`
	DriftFiles    []string `json:"drift_files,omitempty"`
	Message       string   `json:"message,omitempty"`
}

// ErrSkillLockInvalid indicates a malformed or unsafe skills.lock.json.
var ErrSkillLockInvalid = errors.New("invalid skills.lock.json")

type skillDriftError struct {
	paths  []string
	reason string
}

func (e *skillDriftError) Error() string {
	if len(e.paths) > 0 {
		return fmt.Sprintf("%s: %s", ErrSkillHashMismatch.Error(), strings.Join(e.paths, ", "))
	}
	if e.reason != "" {
		return ErrSkillHashMismatch.Error() + ": " + e.reason
	}
	return ErrSkillHashMismatch.Error()
}

func (e *skillDriftError) Unwrap() error { return ErrSkillHashMismatch }

// CanonicalWorkspaceRoot resolves workspaceRoot to an absolute, symlink-free directory path.
func CanonicalWorkspaceRoot(workspaceRoot string) (string, error) {
	if strings.TrimSpace(workspaceRoot) == "" {
		return "", fmt.Errorf("%w: workspace root is required", ErrInvalidParams)
	}
	abs, err := filepath.Abs(workspaceRoot)
	if err != nil {
		return "", fmt.Errorf("%w: %v", ErrInvalidParams, err)
	}
	if canon, err := filepath.EvalSymlinks(abs); err == nil {
		abs = canon
	}
	fi, err := os.Stat(abs)
	if err != nil || !fi.IsDir() {
		return "", fmt.Errorf("%w: workspace root %q is not a directory", ErrInvalidParams, workspaceRoot)
	}
	return abs, nil
}

// normalizeRelPath validates and normalizes a workspace-relative slash path.
func normalizeRelPath(p string) (string, error) {
	if p == "" {
		return "", fmt.Errorf("%w: empty relative path", ErrSkillLockInvalid)
	}
	if strings.ContainsRune(p, '\\') || strings.ContainsRune(p, '\x00') {
		return "", fmt.Errorf("%w: unsupported path %q", ErrSkillLockInvalid, p)
	}
	if filepath.IsAbs(p) || strings.HasPrefix(p, "/") {
		return "", fmt.Errorf("%w: absolute path %q", ErrSkillLockInvalid, p)
	}
	cleaned := filepath.ToSlash(filepath.Clean(filepath.FromSlash(p)))
	if cleaned == "." || cleaned == ".." || strings.HasPrefix(cleaned, "../") {
		return "", fmt.Errorf("%w: path escapes workspace: %q", ErrSkillLockInvalid, p)
	}
	parts := strings.Split(cleaned, "/")
	for _, part := range parts {
		if part == "" || part == "." || part == ".." {
			return "", fmt.Errorf("%w: unsafe path %q", ErrSkillLockInvalid, p)
		}
	}
	return cleaned, nil
}

// resolveNoSymlink opens a workspace-relative file after walking every component with Lstat
// so symlinked components or targets are rejected before hashing.
func resolveNoSymlink(workspaceRoot, relSlash string) (string, error) {
	rel, err := normalizeRelPath(relSlash)
	if err != nil {
		return "", err
	}
	cur := workspaceRoot
	parts := strings.Split(rel, "/")
	for i, part := range parts {
		cur = filepath.Join(cur, part)
		fi, lerr := os.Lstat(cur)
		if lerr != nil {
			return "", lerr
		}
		if fi.Mode()&os.ModeSymlink != 0 {
			return "", fmt.Errorf("symlink blocked: %s", strings.Join(parts[:i+1], "/"))
		}
		if i < len(parts)-1 && !fi.IsDir() {
			return "", fmt.Errorf("not a directory: %s", strings.Join(parts[:i+1], "/"))
		}
		if i == len(parts)-1 && !fi.Mode().IsRegular() {
			return "", fmt.Errorf("not a regular file: %s", rel)
		}
	}
	return cur, nil
}

func hashFileNoSymlink(workspaceRoot, relSlash string) (sha string, size int64, err error) {
	full, err := resolveNoSymlink(workspaceRoot, relSlash)
	if err != nil {
		return "", 0, err
	}
	// Lstat then verify the opened descriptor refers to the exact same inode, blocking a
	// symlink swap between path validation and hashing.
	linfo, err := os.Lstat(full)
	if err != nil {
		return "", 0, err
	}
	if linfo.Mode()&os.ModeSymlink != 0 || !linfo.Mode().IsRegular() {
		return "", 0, fmt.Errorf("not a regular file: %s", relSlash)
	}
	f, err := os.Open(full)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil {
		return "", 0, err
	}
	if !fi.Mode().IsRegular() || !os.SameFile(linfo, fi) {
		return "", 0, fmt.Errorf("file changed during verification: %s", relSlash)
	}
	// Re-walk every component after opening to catch an intermediate directory swapped for a
	// symlink between the initial Lstat walk and os.Open.
	fullAfter, rerr := resolveNoSymlink(workspaceRoot, relSlash)
	if rerr != nil {
		return "", 0, fmt.Errorf("file changed during verification: %s", relSlash)
	}
	linfoAfter, lerr := os.Lstat(fullAfter)
	if lerr != nil || !os.SameFile(linfoAfter, fi) {
		return "", 0, fmt.Errorf("file changed during verification: %s", relSlash)
	}
	if fi.Size() > maxSkillFileBytes {
		return "", 0, fmt.Errorf("skill file too large (%d bytes): %s", fi.Size(), relSlash)
	}
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(f, maxSkillFileBytes+1))
	if err != nil {
		return "", 0, err
	}
	if n > maxSkillFileBytes {
		return "", 0, fmt.Errorf("skill file too large: %s", relSlash)
	}
	return hex.EncodeToString(h.Sum(nil)), n, nil
}

// ComputeSkillLock walks skillsDir (relative to workspaceRoot unless absolute) and returns a
// deterministic lock with per-file sha256 digests. Symlinks are rejected.
func ComputeSkillLock(workspaceRoot, skillsDir string) (SkillLock, error) {
	canonRoot, err := CanonicalWorkspaceRoot(workspaceRoot)
	if err != nil {
		return SkillLock{}, err
	}
	if strings.TrimSpace(skillsDir) == "" {
		skillsDir = DefaultSkillsDir
	}
	absSkills := skillsDir
	if !filepath.IsAbs(absSkills) {
		absSkills = filepath.Join(canonRoot, filepath.FromSlash(skillsDir))
	}
	if canonSkills, err := filepath.EvalSymlinks(absSkills); err == nil {
		absSkills = canonSkills
	} else {
		return SkillLock{}, fmt.Errorf("skills directory %q: %w", skillsDir, err)
	}
	fi, err := os.Stat(absSkills)
	if err != nil || !fi.IsDir() {
		return SkillLock{}, fmt.Errorf("skills directory %q is not a directory", skillsDir)
	}
	relRoot, err := filepath.Rel(canonRoot, absSkills)
	if err != nil {
		return SkillLock{}, fmt.Errorf("%w: skills dir outside workspace", ErrInvalidParams)
	}
	relRoot = filepath.ToSlash(relRoot)
	if relRoot == "." || relRoot == ".." || strings.HasPrefix(relRoot, "../") {
		return SkillLock{}, fmt.Errorf("%w: skills directory must be a subdirectory of the workspace", ErrInvalidParams)
	}
	if _, err := normalizeRelPath(relRoot); err != nil {
		return SkillLock{}, err
	}

	var files []SkillPin
	err = filepath.WalkDir(absSkills, func(path string, d os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if d.Type()&os.ModeSymlink != 0 {
			return fmt.Errorf("symlink blocked in skills directory: %s", path)
		}
		if d.IsDir() {
			return nil
		}
		if !d.Type().IsRegular() {
			return fmt.Errorf("unsupported non-regular file in skills directory: %s", path)
		}
		rel, rerr := filepath.Rel(canonRoot, path)
		if rerr != nil {
			return rerr
		}
		relSlash := filepath.ToSlash(rel)
		if _, nerr := normalizeRelPath(relSlash); nerr != nil {
			return nerr
		}
		sha, size, herr := hashFileNoSymlink(canonRoot, relSlash)
		if herr != nil {
			return herr
		}
		files = append(files, SkillPin{Path: relSlash, SHA256: sha, Size: size})
		return nil
	})
	if err != nil {
		return SkillLock{}, err
	}
	sort.Slice(files, func(i, j int) bool { return files[i].Path < files[j].Path })
	if files == nil {
		files = []SkillPin{}
	}
	return SkillLock{Version: 1, Root: relRoot, Files: files}, nil
}

// resolveLockPathWithinWorkspace validates lockPath and returns an absolute target that stays
// inside the canonical workspace root without traversing symlinked path components.
func resolveLockPathWithinWorkspace(canonRoot, lockPath string) (string, error) {
	if strings.TrimSpace(lockPath) == "" {
		lockPath = SkillLockFilename
	}
	// Backslash is the native path separator on Windows (callers pass filepath.Join
	// results); on Unix it is rejected to avoid cross-platform path confusion.
	if strings.ContainsRune(lockPath, '\x00') || (runtime.GOOS != "windows" && strings.ContainsRune(lockPath, '\\')) {
		return "", fmt.Errorf("%w: unsupported lock path", ErrInvalidParams)
	}
	var target string
	if filepath.IsAbs(lockPath) {
		target = filepath.Clean(lockPath)
	} else {
		target = filepath.Join(canonRoot, filepath.FromSlash(lockPath))
	}
	rel, err := filepath.Rel(canonRoot, target)
	if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) || filepath.IsAbs(rel) {
		return "", fmt.Errorf("%w: lock path must stay inside workspace", ErrInvalidParams)
	}
	cur := canonRoot
	parts := strings.Split(filepath.ToSlash(rel), "/")
	for i, part := range parts {
		cur = filepath.Join(cur, part)
		fi, lerr := os.Lstat(cur)
		if lerr != nil {
			if errors.Is(lerr, os.ErrNotExist) {
				break
			}
			return "", lerr
		}
		if fi.Mode()&os.ModeSymlink != 0 {
			return "", fmt.Errorf("%w: lock path contains symlink: %s", ErrSkillLockInvalid, strings.Join(parts[:i+1], "/"))
		}
		if i < len(parts)-1 && !fi.IsDir() {
			return "", fmt.Errorf("%w: lock path parent is not a directory", ErrSkillLockInvalid)
		}
		if i == len(parts)-1 && !fi.Mode().IsRegular() {
			return "", fmt.Errorf("%w: lockfile is not a regular file", ErrSkillLockInvalid)
		}
	}
	return target, nil
}

// WriteSkillLock computes and atomically writes skills.lock.json for the workspace.
func WriteSkillLock(workspaceRoot, skillsDir, lockPath string) (SkillLock, error) {
	canonRoot, err := CanonicalWorkspaceRoot(workspaceRoot)
	if err != nil {
		return SkillLock{}, err
	}
	lock, err := ComputeSkillLock(canonRoot, skillsDir)
	if err != nil {
		return SkillLock{}, err
	}
	data, err := json.MarshalIndent(lock, "", "  ")
	if err != nil {
		return SkillLock{}, err
	}
	data = append(data, '\n')
	target, err := resolveLockPathWithinWorkspace(canonRoot, lockPath)
	if err != nil {
		return SkillLock{}, err
	}
	if relTarget, rerr := filepath.Rel(canonRoot, target); rerr == nil {
		relTargetSlash := filepath.ToSlash(relTarget)
		if relTargetSlash == lock.Root || strings.HasPrefix(relTargetSlash, lock.Root+"/") {
			return SkillLock{}, fmt.Errorf("%w: lock path must not be inside locked skills root %q", ErrInvalidParams, lock.Root)
		}
	}
	dir := filepath.Dir(target)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return SkillLock{}, err
	}
	tmp, err := os.CreateTemp(dir, ".skills.lock-*.tmp")
	if err != nil {
		return SkillLock{}, err
	}
	tmpName := tmp.Name()
	cleanup := func() {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
	}
	if _, err := tmp.Write(data); err != nil {
		cleanup()
		return SkillLock{}, err
	}
	if err := tmp.Chmod(0o644); err != nil {
		cleanup()
		return SkillLock{}, err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return SkillLock{}, err
	}
	if err := os.Rename(tmpName, target); err != nil {
		_ = os.Remove(tmpName)
		return SkillLock{}, err
	}
	return lock, nil
}

// ReadSkillLock reads and validates skills.lock.json without following symlinks.
func ReadSkillLock(lockPath string) (SkillLock, error) {
	fi, err := os.Lstat(lockPath)
	if err != nil {
		return SkillLock{}, err
	}
	if fi.Mode()&os.ModeSymlink != 0 {
		return SkillLock{}, fmt.Errorf("%w: lockfile is a symlink: %s", ErrSkillLockInvalid, lockPath)
	}
	if !fi.Mode().IsRegular() {
		return SkillLock{}, fmt.Errorf("%w: lockfile is not a regular file", ErrSkillLockInvalid)
	}
	if fi.Size() > maxSkillLockBytes {
		return SkillLock{}, fmt.Errorf("%w: lockfile too large", ErrSkillLockInvalid)
	}
	f, err := os.Open(lockPath)
	if err != nil {
		return SkillLock{}, err
	}
	defer f.Close()
	fi2, err := f.Stat()
	if err != nil {
		return SkillLock{}, err
	}
	if !fi2.Mode().IsRegular() || !os.SameFile(fi, fi2) {
		return SkillLock{}, fmt.Errorf("%w: lockfile changed during read", ErrSkillLockInvalid)
	}
	raw, err := io.ReadAll(io.LimitReader(f, maxSkillLockBytes+1))
	if err != nil {
		return SkillLock{}, err
	}
	if len(raw) > maxSkillLockBytes {
		return SkillLock{}, fmt.Errorf("%w: lockfile too large", ErrSkillLockInvalid)
	}
	var lock SkillLock
	if err := json.Unmarshal(raw, &lock); err != nil {
		return SkillLock{}, fmt.Errorf("%w: %v", ErrSkillLockInvalid, err)
	}
	if lock.Version != 1 {
		return SkillLock{}, fmt.Errorf("%w: unsupported version %d", ErrSkillLockInvalid, lock.Version)
	}
	rootNorm, err := normalizeRelPath(lock.Root)
	if err != nil {
		return SkillLock{}, fmt.Errorf("%w: invalid root: %v", ErrSkillLockInvalid, err)
	}
	lock.Root = rootNorm
	seen := make(map[string]bool, len(lock.Files))
	for i := range lock.Files {
		p, perr := normalizeRelPath(lock.Files[i].Path)
		if perr != nil {
			return SkillLock{}, fmt.Errorf("%w: file entry: %v", ErrSkillLockInvalid, perr)
		}
		if p != rootNorm && !strings.HasPrefix(p, rootNorm+"/") {
			return SkillLock{}, fmt.Errorf("%w: file %q is outside locked root %q", ErrSkillLockInvalid, p, rootNorm)
		}
		if seen[p] {
			return SkillLock{}, fmt.Errorf("%w: duplicate file entry %q", ErrSkillLockInvalid, p)
		}
		seen[p] = true
		lock.Files[i].Path = p
		sha := strings.ToLower(lock.Files[i].SHA256)
		if len(sha) != 64 {
			return SkillLock{}, fmt.Errorf("%w: invalid sha256 for %q", ErrSkillLockInvalid, p)
		}
		if _, derr := hex.DecodeString(sha); derr != nil {
			return SkillLock{}, fmt.Errorf("%w: invalid sha256 for %q", ErrSkillLockInvalid, p)
		}
		lock.Files[i].SHA256 = sha
		if lock.Files[i].Size < 0 {
			return SkillLock{}, fmt.Errorf("%w: invalid size for %q", ErrSkillLockInvalid, p)
		}
	}
	sort.Slice(lock.Files, func(i, j int) bool { return lock.Files[i].Path < lock.Files[j].Path })
	return lock, nil
}

func verifySkillLockDetailed(ctx context.Context, workspaceRoot, lockPath string) (SkillLock, []string, error) {
	canonRoot, err := CanonicalWorkspaceRoot(workspaceRoot)
	if err != nil {
		return SkillLock{}, nil, err
	}
	lockFile, err := resolveLockPathWithinWorkspace(canonRoot, lockPath)
	if err != nil {
		if errors.Is(err, ErrSkillLockInvalid) {
			return SkillLock{}, nil, &skillDriftError{reason: err.Error()}
		}
		return SkillLock{}, nil, err
	}
	return verifySkillLockAtFile(ctx, canonRoot, lockFile)
}

// verifySkillLockAtFile verifies canonRoot against an already-validated lockfile path.
func verifySkillLockAtFile(ctx context.Context, canonRoot, lockFile string) (SkillLock, []string, error) {
	if err := ctx.Err(); err != nil {
		return SkillLock{}, nil, err
	}
	lock, err := ReadSkillLock(lockFile)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			// No lockfile means the workspace is unlocked, not drifted. Callers such as the
			// Settings Verify action surface this as a not-locked status instead of ERR_INTERNAL.
			return SkillLock{}, nil, nil
		}
		if errors.Is(err, ErrSkillLockInvalid) {
			return SkillLock{}, nil, &skillDriftError{reason: err.Error()}
		}
		return SkillLock{}, nil, err
	}

	var drift []string
	seen := make(map[string]bool, len(lock.Files))
	for _, pin := range lock.Files {
		if err := ctx.Err(); err != nil {
			return lock, nil, err
		}
		seen[pin.Path] = true
		sha, size, herr := hashFileNoSymlink(canonRoot, pin.Path)
		if herr != nil {
			drift = append(drift, pin.Path)
			continue
		}
		if size != pin.Size || sha != pin.SHA256 {
			drift = append(drift, pin.Path)
		}
	}

	// Detect unpinned extra files added under the locked skills root (drift).
	rootDir := filepath.Join(canonRoot, filepath.FromSlash(lock.Root))
	if fi, lerr := os.Lstat(rootDir); lerr == nil {
		if fi.Mode()&os.ModeSymlink != 0 || !fi.IsDir() {
			drift = append(drift, lock.Root)
		} else {
			walkErr := filepath.WalkDir(rootDir, func(path string, d os.DirEntry, walkErr error) error {
				if err := ctx.Err(); err != nil {
					return err
				}
				if walkErr != nil {
					if rel, rerr := filepath.Rel(canonRoot, path); rerr == nil {
						drift = append(drift, filepath.ToSlash(rel))
					} else {
						drift = append(drift, lock.Root)
					}
					if d != nil && d.IsDir() {
						return filepath.SkipDir
					}
					return nil
				}
				if d.Type()&os.ModeSymlink != 0 {
					if rel, rerr := filepath.Rel(canonRoot, path); rerr == nil {
						drift = append(drift, filepath.ToSlash(rel))
					}
					if d.IsDir() {
						return filepath.SkipDir
					}
					return nil
				}
				if d.IsDir() {
					return nil
				}
				rel, rerr := filepath.Rel(canonRoot, path)
				if rerr != nil {
					return nil
				}
				relSlash := filepath.ToSlash(rel)
				if !seen[relSlash] {
					drift = append(drift, relSlash)
				}
				return nil
			})
			if walkErr != nil {
				if ctx.Err() != nil {
					return lock, nil, ctx.Err()
				}
				drift = append(drift, lock.Root)
			}
		}
	} else if lerr != nil && !errors.Is(lerr, os.ErrNotExist) {
		// Fail closed on permission/I/O errors even when no files were pinned.
		drift = append(drift, lock.Root)
	}
	if len(drift) > 0 {
		sort.Strings(drift)
		// Deduplicate while preserving deterministic order.
		out := drift[:0]
		for _, p := range drift {
			if len(out) == 0 || out[len(out)-1] != p {
				out = append(out, p)
			}
		}
		drift = out
		return lock, drift, &skillDriftError{paths: drift}
	}
	return lock, nil, nil
}

// VerifySkillLock verifies every pinned file digest and rejects extra/unpinned files under
// the locked root. Any drift wraps ErrSkillHashMismatch.
func VerifySkillLock(ctx context.Context, workspaceRoot, lockPath string) error {
	return verifySkillWithSpan(ctx, workspaceRoot, func(ctx context.Context, canonRoot string) (SkillLock, []string, error) {
		return verifySkillLockDetailed(ctx, canonRoot, lockPath)
	})
}

// verifyWorktreeSkillsAgainstLock checks a worktree checkout using the canonical workspace's
// lockfile when the worktree itself has no lockfile. The lockfile path is resolved by the
// caller from the trusted workspace root, not from IPC input.
func verifyWorktreeSkillsAgainstLock(ctx context.Context, workspaceRoot, lockFile string) error {
	return verifySkillWithSpan(ctx, workspaceRoot, func(ctx context.Context, canonRoot string) (SkillLock, []string, error) {
		return verifySkillLockAtFile(ctx, canonRoot, lockFile)
	})
}

func verifySkillWithSpan(ctx context.Context, workspaceRoot string, verify func(ctx context.Context, canonRoot string) (SkillLock, []string, error)) error {
	end := diag.StartSpan(ctx, "orchestrator", "skill.verify")
	var bytesHashed int64
	finish := func(errCode string, hashed int64) {
		end(
			slog.Int64("bytes_in", hashed),
			slog.Int("bytes_out", 0),
			slog.String("err_code", errCode),
		)
	}
	if err := ctx.Err(); err != nil {
		finish("ERR_CANCELLED", 0)
		return err
	}
	canonRoot, err := CanonicalWorkspaceRoot(workspaceRoot)
	if err != nil {
		finish(errorCodeForSkillErr(err), 0)
		return err
	}
	lock, _, err := verify(ctx, canonRoot)
	for _, pin := range lock.Files {
		bytesHashed += pin.Size
	}
	if err != nil {
		finish(errorCodeForSkillErr(err), bytesHashed)
		return err
	}
	// Re-check cancellation after hashing so an aborted turn does not proceed.
	if err := ctx.Err(); err != nil {
		finish("ERR_CANCELLED", bytesHashed)
		return err
	}
	finish("", bytesHashed)
	return nil
}

func errorCodeForSkillErr(err error) string {
	switch {
	case errors.Is(err, ErrSkillHashMismatch):
		return "ERR_SKILL_HASH_MISMATCH"
	case errors.Is(err, ErrInvalidParams):
		return "ERR_INVALID_PARAMS"
	case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
		return "ERR_CANCELLED"
	default:
		return "ERR_INTERNAL"
	}
}

// VerifySkillsInWorkspace is the SessionManager SkillVerifier hook: workspaces without a
// skills.lock.json are unaffected; a present lockfile is enforced fail-closed.
func VerifySkillsInWorkspace(ctx context.Context, workspaceRoot string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	canonRoot, err := CanonicalWorkspaceRoot(workspaceRoot)
	if err != nil {
		return err
	}
	lockFile := filepath.Join(canonRoot, SkillLockFilename)
	if _, lerr := os.Lstat(lockFile); lerr != nil {
		if errors.Is(lerr, os.ErrNotExist) {
			return nil
		}
		return lerr
	}
	return VerifySkillLock(ctx, canonRoot, lockFile)
}

// SkillLockStatus reports whether the workspace has a lock, whether it currently verifies,
// and the drifted file list for Settings/CLI display.
func SkillLockStatus(ctx context.Context, workspaceRoot string) SkillLockState {
	return SkillLockStatusWithLock(ctx, workspaceRoot, "")
}

// SkillLockStatusWithLock is SkillLockStatus for a validated workspace-relative or in-workspace lock path.
func SkillLockStatusWithLock(ctx context.Context, workspaceRoot, lockPath string) SkillLockState {
	canonRoot, err := CanonicalWorkspaceRoot(workspaceRoot)
	if err != nil {
		return SkillLockState{WorkspacePath: workspaceRoot, Message: err.Error()}
	}
	lockFile, err := resolveLockPathWithinWorkspace(canonRoot, lockPath)
	if err != nil {
		return SkillLockState{WorkspacePath: canonRoot, Message: err.Error()}
	}
	st := SkillLockState{
		WorkspacePath: canonRoot,
		LockPath:      lockFile,
	}
	if _, lerr := os.Lstat(lockFile); lerr != nil {
		if errors.Is(lerr, os.ErrNotExist) {
			st.Valid = true
			return st
		}
		st.Message = lerr.Error()
		return st
	}
	st.Locked = true
	lock, drift, verr := verifySkillLockDetailed(ctx, canonRoot, lockPath)
	if lock.Version == 1 {
		st.Root = lock.Root
		st.FileCount = len(lock.Files)
	}
	if verr != nil {
		st.Valid = false
		st.DriftFiles = drift
		st.Message = verr.Error()
		var de *skillDriftError
		if errors.As(verr, &de) && len(de.paths) == 0 && de.reason != "" {
			st.DriftFiles = []string{}
		}
		return st
	}
	st.Valid = true
	return st
}
