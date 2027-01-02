package platform

import (
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestAcquireInstanceLockExclusiveReleaseAndPID(t *testing.T) {
	lockPath := filepath.Join(t.TempDir(), "nested", "oneagentd.lock")

	first, err := AcquireInstanceLock(lockPath)
	if err != nil {
		t.Fatalf("AcquireInstanceLock first: %v", err)
	}
	if first.Path() != lockPath {
		t.Fatalf("Path() = %q, want %q", first.Path(), lockPath)
	}
	if gotPID := ReadLockPID(lockPath); gotPID != os.Getpid() {
		t.Fatalf("ReadLockPID = %d, want %d", gotPID, os.Getpid())
	}

	// Second acquisition while held must return ErrAlreadyLocked without overwriting PID.
	second, err := AcquireInstanceLock(lockPath)
	if err == nil || !errors.Is(err, ErrAlreadyLocked) || second != nil {
		t.Fatalf("second AcquireInstanceLock = (%v, %v), want ErrAlreadyLocked", second, err)
	}
	if gotPID := ReadLockPID(lockPath); gotPID != os.Getpid() {
		t.Fatalf("PID changed after rejected lock: %d, want %d", gotPID, os.Getpid())
	}

	// Release unlocks and is idempotent.
	if err := first.Release(); err != nil {
		t.Fatalf("Release first: %v", err)
	}
	if err := first.Release(); err != nil {
		t.Fatalf("Release idempotent: %v", err)
	}

	// Nil receiver helpers must be safe.
	var nilLock *InstanceLock
	if nilLock.Path() != "" {
		t.Fatalf("nil Path() = %q, want empty", nilLock.Path())
	}
	if err := nilLock.Release(); err != nil {
		t.Fatalf("nil Release() = %v", err)
	}

	// Lock can be re-acquired cleanly after release.
	reacquired, err := AcquireInstanceLock(lockPath)
	if err != nil {
		t.Fatalf("AcquireInstanceLock after release: %v", err)
	}
	defer func() { _ = reacquired.Release() }()
	if gotPID := ReadLockPID(lockPath); gotPID != os.Getpid() {
		t.Fatalf("ReadLockPID after reacquire = %d, want %d", gotPID, os.Getpid())
	}
}

func TestReadLockPIDInvalidInputs(t *testing.T) {
	dir := t.TempDir()
	if got := ReadLockPID(filepath.Join(dir, "missing.lock")); got != 0 {
		t.Fatalf("missing lock PID = %d, want 0", got)
	}
	for name, content := range map[string]string{
		"empty":    "",
		"text":     "not-a-pid\n",
		"zero":     "0\n",
		"negative": "-42\n",
	} {
		p := filepath.Join(dir, name+".lock")
		if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		if got := ReadLockPID(p); got != 0 {
			t.Errorf("ReadLockPID(%s) = %d, want 0", name, got)
		}
	}
}

func TestWriteBootToken(t *testing.T) {
	tokPath := filepath.Join(t.TempDir(), "run", "ipc_boot_token")
	tok, err := WriteBootToken(tokPath)
	if err != nil {
		t.Fatalf("WriteBootToken: %v", err)
	}
	if len(tok) != 64 {
		t.Fatalf("token length = %d, want 64", len(tok))
	}
	if _, err := hex.DecodeString(tok); err != nil {
		t.Fatalf("token is not valid hex: %v", err)
	}
	raw, err := os.ReadFile(tokPath)
	if err != nil {
		t.Fatalf("read token file: %v", err)
	}
	if strings.TrimSpace(string(raw)) != tok {
		t.Fatalf("token file content = %q, want %q", strings.TrimSpace(string(raw)), tok)
	}
	if runtime.GOOS != "windows" {
		fi, err := os.Stat(tokPath)
		if err != nil {
			t.Fatal(err)
		}
		if fi.Mode().Perm() != 0o600 {
			t.Fatalf("token mode = %o, want 0600", fi.Mode().Perm())
		}
	}
	if _, err := os.Stat(tokPath + ".tmp"); !os.IsNotExist(err) {
		t.Fatalf("expected temp token file cleaned up, stat err=%v", err)
	}
}

func TestSessionScopeSanitizationAndDataDirPriority(t *testing.T) {
	// Overlong custom session ID is prefixed with "custom-" then capped at 64 bytes.
	longID := strings.Repeat("x", 80)
	t.Setenv("ONEAGENT_SESSION_ID", longID)
	got := SessionScopeKey()
	if len(got) != 64 || !strings.HasPrefix(got, "custom-x") {
		t.Fatalf("long SessionScopeKey() = %q (len=%d), want 64-byte custom-x...", got, len(got))
	}

	// Non-ASCII and punctuation become '-'.
	t.Setenv("ONEAGENT_SESSION_ID", "会话:1/2*3")
	got = SessionScopeKey()
	if strings.ContainsAny(got, ":/ *") || !strings.HasPrefix(got, "custom-") {
		t.Fatalf("sanitized SessionScopeKey() = %q", got)
	}

	// Empty session scope leaves root unchanged.
	if res := sessionScopedRoot("/base/dir", ""); res != "/base/dir" {
		t.Fatalf("sessionScopedRoot empty = %q, want /base/dir", res)
	}
	if res := sessionScopedRoot("/base/dir", "asid-1"); res != filepath.Join("/base/dir", "sessions", "asid-1") {
		t.Fatalf("sessionScopedRoot scoped = %q", res)
	}

	// Empty ONEAGENT_SESSION_ID falls back to platform scope key (non-panic, valid path segment).
	t.Setenv("ONEAGENT_SESSION_ID", "   ")
	platformKey := SessionScopeKey()
	if platformKey == "." || platformKey == ".." || strings.ContainsAny(platformKey, `/\`) {
		t.Fatalf("invalid platform SessionScopeKey() = %q", platformKey)
	}
	if runtime.GOOS == "darwin" && platformKey != "" && !strings.HasPrefix(platformKey, "asid-") && !strings.HasPrefix(platformKey, "sec-") {
		t.Fatalf("unexpected darwin SessionScopeKey() = %q", platformKey)
	}

	// ONEAGENT_DATA_DIR always takes precedence over ONEAGENT_SESSION_ID and HOME.
	override := filepath.Join(t.TempDir(), "custom-root")
	t.Setenv("ONEAGENT_SESSION_ID", "ignored-session")
	t.Setenv("ONEAGENT_DATA_DIR", override)
	paths, err := DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths override: %v", err)
	}
	want := PathsFromRoot(override)
	if paths != want || paths.SessionScope != "" {
		t.Fatalf("override paths = %+v, want %+v", paths, want)
	}
}
