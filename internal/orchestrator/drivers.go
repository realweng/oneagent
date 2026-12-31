package orchestrator

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
)

// DriverSpec describes how to spawn an ACP v1 stdio driver process for a driver_id.
type DriverSpec struct {
	DriverID                       string   `json:"driver_id"`
	Command                        string   `json:"command"`
	Args                           []string `json:"args"`
	Source                         string   `json:"source"` // native | builtin-adapter | hotpatch
	SupportsPermissionInterception bool     `json:"supports_permission_interception"`
	SupportsMCPInjection           bool     `json:"supports_mcp_injection"`
}

// DriverResolverFunc resolves a driver spec for the given driver_id and workspace path.
type DriverResolverFunc func(ctx context.Context, driverID, workspacePath string) (DriverSpec, error)

// ErrDriverUnavailable indicates the requested driver has no resolvable executable/adapter.
var ErrDriverUnavailable = errors.New("driver unavailable")

// FindKimiBinary prefers ~/.kimi-code/bin/kimi (v2.x native ACP binary) to bypass
// older Homebrew npm installs shadowing PATH that lack the `acp` subcommand.
func FindKimiBinary(home string) string {
	if home == "" {
		home, _ = os.UserHomeDir()
	}
	candidates := []string{}
	if home != "" {
		candidates = append(candidates, filepath.Join(home, ".kimi-code", "bin", "kimi"))
	}
	if p, err := exec.LookPath("kimi"); err == nil {
		candidates = append(candidates, p)
	}
	for _, p := range candidates {
		if fi, err := os.Stat(p); err == nil && !fi.IsDir() && fi.Mode()&0o111 != 0 {
			return p
		}
	}
	return ""
}

// DefaultDriverResolver resolves Tier-1 drivers: kimi (native ACP), claude/codex (builtin subprocess adapters).
func DefaultDriverResolver(selfExecutable string) DriverResolverFunc {
	return func(ctx context.Context, driverID, workspacePath string) (DriverSpec, error) {
		switch driverID {
		case "kimi":
			bin := FindKimiBinary("")
			if bin == "" {
				return DriverSpec{}, fmt.Errorf("%w: kimi binary not found (install kimi v2.x or ~/.kimi-code/bin/kimi)", ErrDriverUnavailable)
			}
			return DriverSpec{
				DriverID:                       "kimi",
				Command:                        bin,
				Args:                           []string{"acp"},
				Source:                         "native",
				SupportsPermissionInterception: true,
				SupportsMCPInjection:           true,
			}, nil
		case "claude":
			if selfExecutable == "" {
				selfExecutable, _ = os.Executable()
			}
			if selfExecutable == "" {
				return DriverSpec{}, fmt.Errorf("%w: cannot resolve oneagent executable for claude adapter", ErrDriverUnavailable)
			}
			return DriverSpec{
				DriverID:                       "claude",
				Command:                        selfExecutable,
				Args:                           []string{"internal", "adapter", "claude"},
				Source:                         "builtin-adapter",
				SupportsPermissionInterception: true,
				SupportsMCPInjection:           true,
			}, nil
		case "codex":
			if selfExecutable == "" {
				selfExecutable, _ = os.Executable()
			}
			if selfExecutable == "" {
				return DriverSpec{}, fmt.Errorf("%w: cannot resolve oneagent executable for codex adapter", ErrDriverUnavailable)
			}
			return DriverSpec{
				DriverID:                       "codex",
				Command:                        selfExecutable,
				Args:                           []string{"internal", "adapter", "codex"},
				Source:                         "builtin-adapter",
				SupportsPermissionInterception: true,
				SupportsMCPInjection:           true,
			}, nil
		default:
			return DriverSpec{}, fmt.Errorf("%w: unknown driver_id %q", ErrDriverUnavailable, driverID)
		}
	}
}

// HostPlatform returns runtime.GOOS for diagnostics payloads.
func HostPlatform() string { return runtime.GOOS }
