package orchestrator_test

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"oneagent/internal/orchestrator"
)

func writeExecutable(t *testing.T, path, body string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(path, []byte(body), 0o755); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

func TestEnvResolverMinimalPathFindsVendorClaude(t *testing.T) {
	home := t.TempDir()
	claudePath := filepath.Join(home, ".local", "bin", "claude")
	writeExecutable(t, claudePath, "#!/bin/sh\necho 'claude 9.9.9'\n")
	codexPath := filepath.Join(home, ".npm-global", "bin", "codex")
	writeExecutable(t, codexPath, "#!/bin/sh\necho 'codex 1.2.3'\n")

	minimalEnv := map[string]string{
		"PATH": "/usr/bin:/bin",
		"HOME": home,
	}
	resolver := orchestrator.NewEnvResolverWithOptions(orchestrator.EnvResolverOptions{
		HomeDir:           home,
		GOOS:              "darwin",
		Getenv:            func(k string) string { return minimalEnv[k] },
		DisableLoginShell: true,
	})

	got, err := resolver.LookPath("claude")
	if err != nil {
		t.Fatalf("LookPath(claude) under minimal PATH failed: %v", err)
	}
	if got != claudePath {
		t.Fatalf("LookPath(claude) = %q, want %q", got, claudePath)
	}
	gotCodex, err := resolver.LookPath("codex")
	if err != nil || gotCodex != codexPath {
		t.Fatalf("LookPath(codex) = %q, err=%v; want %q", gotCodex, err, codexPath)
	}
	ver, err := resolver.Version(context.Background(), "claude")
	if err != nil {
		t.Fatalf("Version(claude): %v", err)
	}
	if ver != "claude 9.9.9" {
		t.Fatalf("Version(claude) = %q, want claude 9.9.9", ver)
	}

	// Resolved PATH must be injected into driver subprocess environments while
	// sensitive host secrets remain scrubbed.
	env := resolver.EnvWithPATH([]string{
		"PATH=/usr/bin:/bin",
		"ONEAGENT_IPC_BOOT_TOKEN=must-not-leak",
		"GITHUB_TOKEN=ghp_must_not_leak",
		"KEEP_ME=1",
	}, map[string]string{"CUSTOM": "ok"})
	joined := strings.Join(env, "\n")
	if !strings.Contains(joined, claudePath[:len(claudePath)-len("/claude")]) {
		t.Fatalf("resolved PATH not injected into env: %s", joined)
	}
	for _, forbidden := range []string{"must-not-leak", "ghp_must_not_leak"} {
		if strings.Contains(joined, forbidden) {
			t.Fatalf("sensitive value leaked into driver env: %s", joined)
		}
	}
	if !strings.Contains(joined, "CUSTOM=ok") || !strings.Contains(joined, "KEEP_ME=1") {
		t.Fatalf("expected overrides/passthrough env missing: %s", joined)
	}
}

func TestEnvResolverMergesLoginShellPATHAndCaches(t *testing.T) {
	home := t.TempDir()
	loginDir := filepath.Join(home, "loginbin")
	counterFile := filepath.Join(home, "shell-calls.txt")
	fakeShell := filepath.Join(home, "fake-shell.sh")
	writeExecutable(t, fakeShell, "#!/bin/sh\n"+
		"echo call >> "+counterFile+"\n"+
		"printf '%s' "+loginDir+"\n")

	envMap := map[string]string{
		"PATH":  "/usr/bin:/bin",
		"HOME":  home,
		"SHELL": fakeShell,
		"USER":  "tester",
		"TERM":  "xterm",
	}
	resolver := orchestrator.NewEnvResolverWithOptions(orchestrator.EnvResolverOptions{
		HomeDir: home,
		GOOS:    "darwin",
		Getenv:  func(k string) string { return envMap[k] },
	})

	first := resolver.ResolvePATH()
	second := resolver.ResolvePATH()
	if first != second {
		t.Fatalf("ResolvePATH not stable: %q vs %q", first, second)
	}
	if !strings.Contains(first, loginDir) {
		t.Fatalf("login shell PATH %q not merged into %q", loginDir, first)
	}
	if !strings.Contains(first, filepath.Join(home, ".local", "bin")) {
		t.Fatalf("vendor path ~/.local/bin missing from %q", first)
	}
	calls, err := os.ReadFile(counterFile)
	if err != nil {
		t.Fatalf("read shell calls counter: %v", err)
	}
	if strings.Count(strings.TrimSpace(string(calls)), "call") != 1 {
		t.Fatalf("login shell probe should run once (cached), calls=%q", string(calls))
	}
}
