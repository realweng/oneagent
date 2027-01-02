package platform

import (
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestSanitizeSessionKey(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{"asid-100021", "asid-100021"},
		{"custom-a_b.c", "custom-a_b.c"},
		{"custom-a/b c", "custom-a-b-c"},
		{"custom-../x", "custom-..-x"},
		{".", ""},
		{"..", ""},
		{"   ", ""},
		{strings.Repeat("a", 80), strings.Repeat("a", 64)},
	}
	for _, tc := range cases {
		if got := sanitizeSessionKey(tc.in); got != tc.want {
			t.Errorf("sanitizeSessionKey(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestSessionScopeKeyOverride(t *testing.T) {
	t.Setenv("ONEAGENT_SESSION_ID", "  a/b  ")
	if got := SessionScopeKey(); got != "custom-a-b" {
		t.Fatalf("SessionScopeKey() with override = %q, want custom-a-b", got)
	}
}

func TestDefaultRuntimePathsSessionScopeAndOverride(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	t.Setenv("LOCALAPPDATA", filepath.Join(home, "AppData", "Local"))
	t.Setenv("XDG_DATA_HOME", filepath.Join(home, "xdg-data"))
	t.Setenv("XDG_RUNTIME_DIR", filepath.Join(home, "xdg-run"))
	t.Setenv("ONEAGENT_DATA_DIR", "")
	t.Setenv("ONEAGENT_SESSION_ID", "session one")

	paths, err := DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths: %v", err)
	}
	if paths.SessionScope != "custom-session-one" {
		t.Fatalf("SessionScope = %q, want custom-session-one", paths.SessionScope)
	}
	switch runtime.GOOS {
	case "darwin":
		wantData := filepath.Join(home, "Library", "Application Support", "OneAgent", "sessions", "custom-session-one")
		if paths.DataDir != wantData {
			t.Fatalf("DataDir = %q, want %q", paths.DataDir, wantData)
		}
		if paths.RunDir != filepath.Join(wantData, "run") {
			t.Fatalf("RunDir = %q, want %q", paths.RunDir, filepath.Join(wantData, "run"))
		}
	case "windows":
		wantData := filepath.Join(home, "AppData", "Local", "OneAgent", "sessions", "custom-session-one")
		if paths.DataDir != wantData {
			t.Fatalf("DataDir = %q, want %q", paths.DataDir, wantData)
		}
		if !strings.HasPrefix(paths.SocketPath, `\\.\pipe\oneagentd-`) || !strings.HasSuffix(paths.SocketPath, "-custom-session-one") {
			t.Fatalf("SocketPath = %q, want oneagentd-<sid>-custom-session-one pipe", paths.SocketPath)
		}
	default:
		wantData := filepath.Join(home, "xdg-data", "oneagent", "sessions", "custom-session-one")
		if paths.DataDir != wantData {
			t.Fatalf("DataDir = %q, want %q", paths.DataDir, wantData)
		}
		wantRun := filepath.Join(home, "xdg-run", "oneagent", "sessions", "custom-session-one")
		if paths.RunDir != wantRun {
			t.Fatalf("RunDir = %q, want %q", paths.RunDir, wantRun)
		}
	}
	if paths.LockPath != filepath.Join(paths.RunDir, "oneagentd.lock") {
		t.Fatalf("LockPath = %q", paths.LockPath)
	}
	if paths.BootTokenPath != filepath.Join(paths.RunDir, "ipc_boot_token") {
		t.Fatalf("BootTokenPath = %q", paths.BootTokenPath)
	}

	// Explicit ONEAGENT_DATA_DIR remains a self-contained root without session nesting.
	override := filepath.Join(home, "override")
	t.Setenv("ONEAGENT_DATA_DIR", override)
	overridden, err := DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths override: %v", err)
	}
	if overridden.SessionScope != "" {
		t.Fatalf("override SessionScope = %q, want empty", overridden.SessionScope)
	}
	if overridden.DataDir != override || overridden.RunDir != filepath.Join(override, "run") {
		t.Fatalf("override paths = %+v", overridden)
	}
}

func TestDefaultRuntimePathsDistinctSessions(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	t.Setenv("LOCALAPPDATA", filepath.Join(home, "AppData", "Local"))
	t.Setenv("XDG_DATA_HOME", filepath.Join(home, "xdg-data"))
	t.Setenv("XDG_RUNTIME_DIR", filepath.Join(home, "xdg-run"))
	t.Setenv("ONEAGENT_DATA_DIR", "")
	t.Setenv("ONEAGENT_SESSION_ID", "alpha")
	a, err := DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths alpha: %v", err)
	}
	t.Setenv("ONEAGENT_SESSION_ID", "beta")
	b, err := DefaultRuntimePaths()
	if err != nil {
		t.Fatalf("DefaultRuntimePaths beta: %v", err)
	}
	if a.DataDir == b.DataDir || a.RunDir == b.RunDir || a.SocketPath == b.SocketPath || a.LockPath == b.LockPath {
		t.Fatalf("session paths must be isolated: alpha=%+v beta=%+v", a, b)
	}
}
