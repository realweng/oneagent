# OneAgent

Local-first, cross-platform desktop Agent orchestration platform built around a single `CGO_ENABLED=0` Go 1.24+ core binary (`oneagent`), a shared dual-theme WebView UI (`webview-ui/`), and thin OS-native shells (V1a: macOS 15+ Swift 6).

## Architecture & Design Assets

- Architecture specification (v3.0): [docs/designs/oneagent-architecture.md](docs/designs/oneagent-architecture.md)
- Tier-1 CLI protocol spike notes: [docs/designs/driver-spike-notes.md](docs/designs/driver-spike-notes.md)
- Brand identity (Keystone Monogram OA): [docs/designs/brand/brand-guidelines.md](docs/designs/brand/brand-guidelines.md)
- Dual-theme visual prototypes (12 Light + Dark screens): [docs/designs/stitch/index.html](docs/designs/stitch/index.html)

## Repository Layout

```text
cmd/oneagent/           Single-binary CLI entrypoint
internal/
  acp/                  Frozen ACP v1 stdio client (verified live with kimi acp)
  adapters/claude/      Embedded Claude Code ACP adapter (oneagent internal adapter claude)
  cli/                  daemon, mcp-stdio, approve (TTY guard), token, inspect, doctor
  id/                   Prefixed UUIDv7 generators
  orchestrator/         Per-repo Git Worktree locks, env scrubbing, Fail-Closed approvals & O_NOFOLLOW
  platform/             OS runtime paths & 0600 boot token management
  proto/v1/             Generated Protobuf v1 Go bindings
  storage/              Hybrid SQLite WAL control.db (9 tables, VACUUM INTO) + per-thread NDJSON
  transport/            4-byte big-endian length-prefixed JSON-RPC over UDS
protocol/               Protobuf v1 contracts (buf.yaml, envelope/session/orchestration/registry)
webview-ui/             Vite + TypeScript dual-theme workbench, xterm.js PTY panel, sandbox preview & CSP gate
clients/macos/          macOS 15+ Swift 6 thin shell (OneAgentCore + OneAgentApp + bundle_app.sh)
```

## Prerequisites

- **Go 1.24+** (release builds are uniformly `CGO_ENABLED=0`; `go test -race` uses the host C toolchain)
- **Node.js 20+ / npm 10+** (for `webview-ui/`)
- **macOS 15+ & Swift 6** (for `clients/macos/` and `.app` bundling)

## Local Build & Verification

```bash
# 1. Build Go single binary for macOS, Linux, and Windows (all CGO_ENABLED=0) & check sizes
make size-check

# 2. Run Go static checks and race-detector test suite (includes live kimi acp check if installed)
go vet ./...
make test-race

# 3. Build shared webview-ui and run static CSP/sandbox security gate
make ui-build

# 4. Run macOS Swift 6 unit tests (CUJ 4 legacy migration + Loopback Bridge security)
make macos-test

# 5. Assemble and ad-hoc sign dist/OneAgent.app
make macos-bundle
```

## Probing Installed CLIs (`oneagent doctor`)

```bash
./bin/darwin/oneagent doctor
```

Probes Tier-1 CLI executables (`kimi`, `claude`, `codex`) and reports resolved paths and versions (preferring `~/.kimi-code/bin/kimi` for native v2 ACP support).

## Running the macOS App

Launch interactively:

```bash
open dist/OneAgent.app
```

Automated dual-theme screenshot verification (launches embedded `oneagent daemon`, starts the `127.0.0.1` loopback bridge, waits for first paint, writes PNG, and exits cleanly):

```bash
./dist/OneAgent.app/Contents/MacOS/OneAgent --screenshot /tmp/oneagent-verify-light.png --theme light
./dist/OneAgent.app/Contents/MacOS/OneAgent --screenshot /tmp/oneagent-verify-dark.png --theme dark
```

## CLI Subcommands

```bash
# Start single-instance local orchestrator daemon (writes 0600 run/ipc_boot_token & run/oneagentd.sock)
oneagent daemon

# Inspect live daemon status and pending approval queue
oneagent inspect

# Issue, validate, or revoke a scoped mcp_lease_token (routed via daemon IPC)
oneagent token issue --thread thr_01 --scope write --ttl 900
oneagent token validate <token>
oneagent token revoke <token>

# Approve or deny a pending permission request (requires interactive TTY; non-TTY calls are blocked)
oneagent approve <approval_id> --allow --reason "verified"
oneagent approve <approval_id> --deny --reason "unsafe command"

# Bridge SSH remote MCP JSON-RPC stdio calls into the local daemon
ssh host oneagent mcp-stdio --token-env ONEAGENT_MCP_LEASE_TOKEN

# Run embedded first-party Claude Code ACP adapter subprocess
oneagent internal adapter claude
```
