package orchestrator

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"
)

const (
	defaultLoginShellTimeout = 1500 * time.Millisecond
	defaultVersionTimeout    = 2 * time.Second
	maxLoginShellPATHBytes   = 64 * 1024
)

// EnvResolverOptions configures an EnvResolver. Zero values fall back to the host environment.
type EnvResolverOptions struct {
	HomeDir           string
	GOOS              string
	Getenv            func(string) string
	ShellTimeout      time.Duration
	VersionTimeout    time.Duration
	LoginShell        string
	DisableLoginShell bool
	AdditionalPaths   []string
}

// EnvResolver resolves the effective PATH for GUI-launched daemons and probes
// vendor CLI binaries (claude, codex, kimi) consistently across macOS/Linux/Windows.
// On macOS/Linux it merges the current process PATH, the login shell PATH (probed once
// with a short timeout and cached in memory), and well-known vendor install directories.
type EnvResolver struct {
	homeDir           string
	goos              string
	getenv            func(string) string
	shellTimeout      time.Duration
	versionTimeout    time.Duration
	loginShell        string
	disableLoginShell bool
	additionalPaths   []string

	pathOnce      sync.Once
	loginShellDir string
	resolvedPATH  string

	versionMu    sync.Mutex
	versionCache map[string]versionCacheEntry
}

type versionCacheEntry struct {
	version string
	err     error
}

var (
	defaultEnvResolverMu   sync.Mutex
	defaultEnvResolver     *EnvResolver
	defaultEnvResolverHome string
)

// DefaultEnvResolver returns the process-wide resolver (cached login shell PATH).
func DefaultEnvResolver() *EnvResolver {
	defaultEnvResolverMu.Lock()
	defer defaultEnvResolverMu.Unlock()
	home, _ := os.UserHomeDir()
	if defaultEnvResolver == nil || (home != "" && defaultEnvResolverHome != "" && home != defaultEnvResolverHome) {
		defaultEnvResolver = NewEnvResolver()
		defaultEnvResolverHome = home
	}
	return defaultEnvResolver
}

// SetDefaultEnvResolver overrides the process-wide resolver (primarily for tests).
func SetDefaultEnvResolver(r *EnvResolver) {
	defaultEnvResolverMu.Lock()
	defaultEnvResolver = r
	if r != nil {
		defaultEnvResolverHome = r.homeDir
	} else {
		defaultEnvResolverHome = ""
	}
	defaultEnvResolverMu.Unlock()
}

// NewEnvResolver builds a resolver bound to the host environment.
func NewEnvResolver() *EnvResolver {
	home, _ := os.UserHomeDir()
	return NewEnvResolverWithOptions(EnvResolverOptions{
		HomeDir: home,
		GOOS:    runtime.GOOS,
		Getenv:  os.Getenv,
	})
}

// NewEnvResolverWithOptions builds a resolver with explicit environment hooks.
func NewEnvResolverWithOptions(opts EnvResolverOptions) *EnvResolver {
	if opts.Getenv == nil {
		opts.Getenv = os.Getenv
	}
	if opts.GOOS == "" {
		opts.GOOS = runtime.GOOS
	}
	if opts.HomeDir == "" {
		opts.HomeDir = opts.Getenv("HOME")
		if opts.HomeDir == "" && opts.GOOS == "windows" {
			opts.HomeDir = opts.Getenv("USERPROFILE")
		}
		if opts.HomeDir == "" {
			opts.HomeDir, _ = os.UserHomeDir()
		}
	}
	if opts.ShellTimeout <= 0 {
		opts.ShellTimeout = defaultLoginShellTimeout
	}
	if opts.VersionTimeout <= 0 {
		opts.VersionTimeout = defaultVersionTimeout
	}
	return &EnvResolver{
		homeDir:           opts.HomeDir,
		goos:              opts.GOOS,
		getenv:            opts.Getenv,
		shellTimeout:      opts.ShellTimeout,
		versionTimeout:    opts.VersionTimeout,
		loginShell:        opts.LoginShell,
		disableLoginShell: opts.DisableLoginShell,
		additionalPaths:   opts.AdditionalPaths,
		versionCache:      make(map[string]versionCacheEntry),
	}
}

// VendorPaths returns the well-known vendor CLI directories scanned after PATH.
func (r *EnvResolver) VendorPaths() []string {
	if r.goos == "windows" {
		return nil
	}
	out := []string{}
	if r.homeDir != "" {
		out = append(out,
			filepath.Join(r.homeDir, ".local", "bin"),
			filepath.Join(r.homeDir, ".kimi-code", "bin"),
			filepath.Join(r.homeDir, ".npm-global", "bin"),
			filepath.Join(r.homeDir, ".bun", "bin"),
		)
	}
	out = append(out, "/opt/homebrew/bin", "/usr/local/bin")
	return out
}

// LoginShellPATH returns the cached PATH reported by the user's login shell ("" when unavailable).
func (r *EnvResolver) LoginShellPATH() string {
	r.ResolvePATH()
	return r.loginShellDir
}

func (r *EnvResolver) probeLoginShellPATH() string {
	if r.disableLoginShell || r.goos == "windows" {
		return ""
	}
	shell := strings.TrimSpace(r.getenv("SHELL"))
	if shell == "" {
		if r.goos == "darwin" {
			shell = "/bin/zsh"
		} else {
			shell = "/bin/bash"
		}
	}
	if r.loginShell != "" {
		shell = r.loginShell
	}
	ctx, cancel := context.WithTimeout(context.Background(), r.shellTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, shell, "-lc", `printf %s "$PATH"`)
	env := []string{"HOME=" + r.homeDir, "PATH=" + r.getenv("PATH")}
	if user := r.getenv("USER"); user != "" {
		env = append(env, "USER="+user)
	}
	if term := r.getenv("TERM"); term != "" {
		env = append(env, "TERM="+term)
	}
	cmd.Env = env
	out, err := cmd.Output()
	if err != nil {
		return ""
	}
	s := strings.TrimSpace(string(out))
	if len(s) > maxLoginShellPATHBytes {
		s = s[:maxLoginShellPATHBytes]
	}
	return s
}

// ResolvePATH returns the merged, de-duplicated PATH. The login shell probe runs at most once.
func (r *EnvResolver) ResolvePATH() string {
	r.pathOnce.Do(func() {
		r.loginShellDir = r.probeLoginShellPATH()
		parts := []string{r.getenv("PATH")}
		if r.loginShellDir != "" {
			parts = append(parts, r.loginShellDir)
		}
		if r.goos != "windows" {
			for _, p := range r.VendorPaths() {
				parts = append(parts, p)
			}
		}
		parts = append(parts, r.additionalPaths...)
		r.resolvedPATH = mergePathLists(r.goos, parts...)
	})
	return r.resolvedPATH
}

func mergePathLists(goos string, lists ...string) string {
	seen := map[string]bool{}
	dirs := make([]string, 0, 16)
	sep := string(os.PathListSeparator)
	if goos == "windows" {
		sep = ";"
	}
	for _, list := range lists {
		if list == "" {
			continue
		}
		for _, raw := range strings.Split(list, sep) {
			p := strings.TrimSpace(raw)
			if p == "" {
				continue
			}
			if !filepath.IsAbs(p) {
				continue
			}
			clean := filepath.Clean(p)
			key := clean
			if goos == "windows" {
				key = strings.ToLower(key)
			}
			if seen[key] {
				continue
			}
			seen[key] = true
			dirs = append(dirs, clean)
		}
	}
	if goos == "windows" {
		return strings.Join(dirs, ";")
	}
	return strings.Join(dirs, ":")
}

// LookPath resolves a CLI executable using the merged PATH and vendor directories.
func (r *EnvResolver) LookPath(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return "", fmt.Errorf("empty executable name")
	}
	if strings.ContainsRune(name, os.PathSeparator) || strings.ContainsRune(name, '/') {
		if isExecutableFile(name, r.goos) {
			return name, nil
		}
		return "", fmt.Errorf("%s: not found", name)
	}
	pathext := r.getenv("PATHEXT")
	for _, dir := range splitPathForOS(r.goos, r.ResolvePATH()) {
		if dir == "" {
			continue
		}
		base := filepath.Join(dir, name)
		for _, cand := range candidateExecNames(base, r.goos, pathext) {
			if isExecutableFile(cand, r.goos) {
				return cand, nil
			}
		}
	}
	return "", fmt.Errorf("executable file %q not found in resolved PATH", name)
}

func splitPathForOS(goos, path string) []string {
	sep := string(os.PathListSeparator)
	if goos == "windows" {
		sep = ";"
	}
	return strings.Split(path, sep)
}

func candidateExecNames(base, goos, pathext string) []string {
	if goos != "windows" {
		return []string{base}
	}
	if filepath.Ext(base) != "" {
		return []string{base}
	}
	exts := []string{".com", ".exe", ".bat", ".cmd"}
	if pathext != "" {
		exts = exts[:0]
		for _, e := range strings.Split(pathext, ";") {
			e = strings.ToLower(strings.TrimSpace(e))
			if e != "" {
				exts = append(exts, e)
			}
		}
	}
	out := make([]string, 0, len(exts))
	for _, e := range exts {
		out = append(out, base+e)
	}
	return out
}

func isExecutableFile(path, goos string) bool {
	if path == "" {
		return false
	}
	fi, err := os.Stat(path)
	if err != nil || fi.IsDir() {
		return false
	}
	if goos == "windows" {
		return true
	}
	return fi.Mode()&0o111 != 0
}

// FindKimiBinary prefers ~/.kimi-code/bin/kimi (v2.x native ACP binary) to bypass
// older Homebrew npm installs shadowing PATH that lack the `acp` subcommand.
func (r *EnvResolver) FindKimiBinary() string {
	if r.homeDir != "" {
		cand := filepath.Join(r.homeDir, ".kimi-code", "bin", "kimi")
		if isExecutableFile(cand, r.goos) {
			return cand
		}
	}
	if p, err := r.LookPath("kimi"); err == nil {
		return p
	}
	return ""
}

// Version probes `<cli> --version` and caches the result in memory.
func (r *EnvResolver) Version(ctx context.Context, nameOrPath string) (string, error) {
	nameOrPath = strings.TrimSpace(nameOrPath)
	if nameOrPath == "" {
		return "", fmt.Errorf("empty executable name")
	}
	resolved := nameOrPath
	if !strings.ContainsRune(nameOrPath, os.PathSeparator) && !strings.ContainsRune(nameOrPath, '/') {
		p, err := r.LookPath(nameOrPath)
		if err != nil {
			return "", err
		}
		resolved = p
	}
	if !isExecutableFile(resolved, r.goos) {
		return "", fmt.Errorf("%s: not executable", resolved)
	}
	r.versionMu.Lock()
	if entry, ok := r.versionCache[resolved]; ok {
		r.versionMu.Unlock()
		return entry.version, entry.err
	}
	r.versionMu.Unlock()

	vctx := ctx
	var cancel context.CancelFunc
	if _, ok := ctx.Deadline(); !ok {
		vctx, cancel = context.WithTimeout(ctx, r.versionTimeout)
		defer cancel()
	}
	cmd := exec.CommandContext(vctx, resolved, "--version")
	cmd.Env = r.EnvWithPATH(os.Environ(), nil)
	out, err := cmd.CombinedOutput()
	version := ""
	if err == nil {
		version = firstNonEmptyLine(string(out))
	} else {
		err = fmt.Errorf("probe %s --version: %w", filepath.Base(resolved), err)
	}
	if len(version) > 200 {
		version = version[:200]
	}
	r.versionMu.Lock()
	r.versionCache[resolved] = versionCacheEntry{version: version, err: err}
	r.versionMu.Unlock()
	return version, err
}

func firstNonEmptyLine(s string) string {
	for _, line := range strings.Split(s, "\n") {
		if t := strings.TrimSpace(line); t != "" {
			return t
		}
	}
	return ""
}

// EnvWithPATH applies the resolved PATH to base and extra, then runs the standard
// sensitive-variable scrubbing (tokens/keys are never forwarded or logged).
func (r *EnvResolver) EnvWithPATH(base []string, extra map[string]string) []string {
	merged := make(map[string]string, len(extra)+1)
	for k, v := range extra {
		merged[k] = v
	}
	if path := r.ResolvePATH(); path != "" {
		merged["PATH"] = path
	}
	return ScrubEnv(base, merged)
}
