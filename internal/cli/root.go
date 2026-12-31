package cli

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"

	claudeadapter "oneagent/internal/adapters/claude"
	codexadapter "oneagent/internal/adapters/codex"
	"oneagent/internal/diag"
	"oneagent/internal/platform"
)

// Version is overridden at build time via -ldflags.
var Version = "0.1.0-dev"

// Execute dispatches the single-binary multi-subcommand CLI using os.Stdin.
func Execute(args []string, stdout, stderr io.Writer) int {
	return ExecuteWithIO(args, os.Stdin, stdout, stderr)
}

// ExecuteWithIO dispatches the single-binary multi-subcommand CLI with explicit I/O streams.
func ExecuteWithIO(args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	debugGlobal := false
	for len(args) > 0 && args[0] == "--debug" {
		debugGlobal = true
		args = args[1:]
	}
	if len(args) == 0 {
		printUsage(stdout)
		return 0
	}
	switch args[0] {
	case "version", "-v", "--version":
		fmt.Fprintf(stdout, "oneagent %s\n", Version)
		return 0
	case "help", "-h", "--help":
		printUsage(stdout)
		return 0
	case "doctor":
		return runDoctor(stdout)
	case "daemon":
		subArgs := args[1:]
		if debugGlobal {
			subArgs = append([]string{"--debug"}, subArgs...)
		}
		return runDaemon(subArgs, stdout, stderr)
	case "approve":
		return runApprove(args[1:], stdout, stderr)
	case "token":
		return runToken(args[1:], stdout, stderr)
	case "skill":
		return runSkill(args[1:], stdout, stderr)
	case "inspect":
		return runInspect(args[1:], stdout, stderr)
	case "mcp-stdio":
		return runMCPStdio(args[1:], stdin, stdout, stderr)
	case "internal":
		if len(args) >= 3 && args[1] == "adapter" && args[2] == "claude" {
			if debugGlobal || diag.EnvEnabled() {
				if paths, err := platform.DefaultRuntimePaths(); err == nil {
					_ = diag.Configure(diag.Config{Enabled: true, DataDir: paths.DataDir, Stderr: stderr})
					defer diag.Close()
				}
			}
			ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
			defer stop()
			ad := &claudeadapter.Adapter{In: stdin, Out: stdout}
			if err := ad.Run(ctx); err != nil {
				fmt.Fprintf(stderr, "claude adapter error: %v\n", err)
				return 1
			}
			return 0
		}
		if len(args) >= 3 && args[1] == "adapter" && args[2] == "codex" {
			if debugGlobal || diag.EnvEnabled() {
				if paths, err := platform.DefaultRuntimePaths(); err == nil {
					_ = diag.Configure(diag.Config{Enabled: true, DataDir: paths.DataDir, Stderr: stderr})
					defer diag.Close()
				}
			}
			ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
			defer stop()
			ad := &codexadapter.Adapter{In: stdin, Out: stdout}
			if err := ad.Run(ctx); err != nil {
				fmt.Fprintf(stderr, "codex adapter error: %v\n", err)
				return 1
			}
			return 0
		}
		if len(args) >= 2 && (args[1] == "adapter" || args[1] == "watchdog") {
			fmt.Fprintf(stderr, "oneagent internal %s: skeleton ready\n", args[1])
			return 0
		}
		fmt.Fprintf(stderr, "usage: oneagent internal <adapter|watchdog> ...\n")
		return 2
	default:
		fmt.Fprintf(stderr, "unknown command %q\n", args[0])
		printUsage(stderr)
		return 2
	}
}

func printUsage(w io.Writer) {
	fmt.Fprintln(w, "OneAgent — Local-first cross-platform Agent orchestration core")
	fmt.Fprintln(w, "")
	fmt.Fprintln(w, "Usage: oneagent [--debug] <command> [flags]")
	fmt.Fprintln(w, "")
	fmt.Fprintln(w, "Commands:")
	fmt.Fprintln(w, "  daemon      Start the single-instance local orchestrator daemon [--debug]")
	fmt.Fprintln(w, "  mcp-stdio   Bridge SSH remote MCP stdio calls into the local daemon")
	fmt.Fprintln(w, "  approve     Approve or deny a pending permission request (TTY required)")
	fmt.Fprintln(w, "  inspect     Inspect daemon status or tail debug traces [--trace --slow-ms 50]")
	fmt.Fprintln(w, "  doctor      Probe installed Tier-1 CLIs (kimi, claude, codex)")
	fmt.Fprintln(w, "  token       Issue or revoke scoped mcp_lease_token entries")
	fmt.Fprintln(w, "  skill       Generate, verify, or inspect skills.lock.json sha256 skill pins")
	fmt.Fprintln(w, "  internal    Internal subprocess entrypoints (adapter, watchdog)")
	fmt.Fprintln(w, "  version     Print version")
}

func runDoctor(w io.Writer) int {
	home, _ := os.UserHomeDir()
	// Check kimi: prefer ~/.kimi-code/bin/kimi (v2.x native ACP) over shadowed older PATH installs.
	kimiCandidates := []string{}
	if home != "" {
		kimiCandidates = append(kimiCandidates, filepath.Join(home, ".kimi-code", "bin", "kimi"))
	}
	if p, err := exec.LookPath("kimi"); err == nil {
		kimiCandidates = append(kimiCandidates, p)
	}
	printProbe(w, "kimi", firstExisting(kimiCandidates))

	claudePath, _ := exec.LookPath("claude")
	printProbe(w, "claude", claudePath)

	codexPath, _ := exec.LookPath("codex")
	printProbe(w, "codex", codexPath)
	return 0
}

func firstExisting(paths []string) string {
	for _, p := range paths {
		if p == "" {
			continue
		}
		if fi, err := os.Stat(p); err == nil && !fi.IsDir() {
			return p
		}
	}
	return ""
}

func printProbe(w io.Writer, name, binPath string) {
	if binPath == "" {
		fmt.Fprintf(w, "  %-8s NOT FOUND\n", name)
		return
	}
	out, err := exec.Command(binPath, "--version").CombinedOutput()
	ver := strings.TrimSpace(string(out))
	if idx := strings.IndexByte(ver, '\n'); idx >= 0 {
		ver = ver[:idx]
	}
	if err != nil {
		ver = fmt.Sprintf("error: %v", err)
	}
	fmt.Fprintf(w, "  %-8s %s (%s)\n", name, binPath, ver)
}
