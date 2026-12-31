# OneAgent

Local-first, cross-platform desktop Agent orchestration platform built on the **v3.1 Pure-Native Architecture**: a single `CGO_ENABLED=0` Go 1.24+ orchestration core (`oneagent`) paired with OS-native desktop clients connecting directly over local OS IPC (Unix Domain Sockets / Named Pipes — zero WebView, zero `127.0.0.1` HTTP/WebSocket exposure, zero Rust/C++).

## Architecture & Platform Roadmap

- **Shared Core (V1a · Done)**: Go 1.24+ single static binary (`CGO_ENABLED=0`) handling frozen ACP v1 stdio orchestration (`kimi`, `claude`, `codex`, and custom ACP profiles), per-repo Git Worktree locking, Fail-Closed human approvals with `O_NOFOLLOW` path guards, scoped `mcp_lease_token`s, hybrid persistence (SQLite WAL `control.db` + per-thread NDJSON event logs), structured locale-independent `error_code`s, and zero-overhead Debug tracing (`internal/diag`).
- **macOS 15+ Client (V1a · Done)**: Pure-native **Swift 6 + SwiftUI + AppKit + SwiftTerm** (`clients/macos/`), connecting directly to `oneagentd.sock` via POSIX `AF_UNIX` 4-byte length-prefixed JSON-RPC 2.0, with Touch ID high-risk approval confirmation, menu bar tray (`NSStatusItem`), Light/Dark adaptive themes, `zh-CN`/`en-US` localization, and `os.Logger` + `OSSignposter` diagnostics.
- **Windows 11 Client (V1b · Planned)**: **WinUI 3 + ConPTY** over Named Pipe (`PIPE_REJECT_REMOTE_CLIENTS`) with `ETW`/`EventSource` tracing.
- **Linux Client (V1b · Planned)**: **Qt 6 + QTermWidget** over UDS with `QLoggingCategory` / `systemd-journald` tracing.
- **HarmonyOS PC (Phase 3 · Planned)**: **ArkTS / ArkUI** with `HiLog` + `HiTraceMeter` tracing.

### Design & Specification Assets

- Architecture specification (v3.1 Pure-Native + Observability Contract): [docs/designs/oneagent-architecture.md](docs/designs/oneagent-architecture.md)
- Cross-platform Native UI Design & Polish Guide (v3.1): [docs/designs/native-ui-design-guide.md](docs/designs/native-ui-design-guide.md)
- Tier-1 CLI protocol spike notes: [docs/designs/driver-spike-notes.md](docs/designs/driver-spike-notes.md)
- Brand identity (Keystone Monogram OA): [docs/designs/brand/brand-guidelines.md](docs/designs/brand/brand-guidelines.md)
- Dual-theme visual prototypes (12 Light + Dark screens): [docs/designs/stitch/index.html](docs/designs/stitch/index.html)

## Repository Layout

```text
cmd/oneagent/           Single-binary CLI entrypoint
internal/
  acp/                  Frozen ACP v1 stdio client (live-verified with kimi acp)
  adapters/claude/      Embedded Claude Code ACP adapter (oneagent internal adapter claude)
  cli/                  daemon, mcp-stdio, approve (TTY guard), token, inspect (--trace), doctor
  diag/                 Zero-overhead stdlib log/slog tracing, secret redaction, 10MB rotating JSONL
  id/                   Prefixed UUIDv7 generators
  orchestrator/         Per-repo Git Worktree locks, env scrubbing, Fail-Closed approvals & O_NOFOLLOW
  platform/             OS runtime paths & 0600 boot token management
  proto/v1/             Generated Protobuf v1 Go bindings
  storage/              Hybrid SQLite WAL control.db (9 tables, VACUUM INTO) + per-thread NDJSON
  transport/            4-byte big-endian length-prefixed JSON-RPC over UDS with trace_id propagation
protocol/               Protobuf v1 contracts (buf.yaml, envelope/session/orchestration/registry)
clients/macos/          macOS 15+ Swift 6 pure-native client (OneAgentCore + OneAgentApp + bundle_app.sh)
```

## Prerequisites

- **Go 1.24+** (release binaries are uniformly built with `CGO_ENABLED=0`; `go test -race` uses the host C toolchain)
- **macOS 15+ & Swift 6** (for building, testing, and bundling `dist/OneAgent.app`)

## Local Build & Verification

```bash
# 1. Build Go single binary for macOS, Linux, and Windows (all CGO_ENABLED=0, < 18 MB)
make size-check

# 2. Run Go static analysis and race-detector test suite (includes live kimi acp check when installed)
go vet ./...
make test-race

# 3. Run macOS Swift 6 unit tests (UDS direct daemon E2E, cross-layer tracing, CUJ 4 legacy migration)
make macos-test

# 4. Assemble and ad-hoc sign pure-native dist/OneAgent.app (embeds Contents/Helpers/oneagent)
make macos-bundle
```

## Probing Installed CLIs (`oneagent doctor`)

```bash
./bin/darwin/oneagent doctor
```

Probes Tier-1 CLI executables (`kimi`, `claude`, `codex`) and prints resolved paths and versions (preferring `~/.kimi-code/bin/kimi` for native v2 ACP support).

## Running `dist/OneAgent.app`

Launch interactively:

```bash
open dist/OneAgent.app
```

Launch with Debug cross-layer tracing enabled (automatically forwards `ONEAGENT_DEBUG=1` to embedded `oneagent daemon` and writes `<data_dir>/logs/{macos,daemon}-debug.jsonl`):

```bash
./dist/OneAgent.app/Contents/MacOS/OneAgent --debug
```

Automated dual-theme screenshot verification (boots bundled `Contents/Helpers/oneagent`, connects over UDS, renders the workbench, captures PNG, logs RSS, and exits cleanly):

```bash
./dist/OneAgent.app/Contents/MacOS/OneAgent --screenshot /tmp/oneagent-v1a-light.png --theme light --lang zh-Hans
./dist/OneAgent.app/Contents/MacOS/OneAgent --screenshot /tmp/oneagent-v1a-dark.png --theme dark --lang en
```

## CLI Subcommands

```bash
# Start single-instance local orchestrator daemon (writes 0600 run/ipc_boot_token & run/oneagentd.sock)
oneagent daemon [--debug]

# Inspect live daemon status and pending approvals
oneagent inspect

# Tail and merge Go + native client debug traces, highlighting slow spans (default >= 50ms)
oneagent inspect --trace --slow-ms 50 [--once]

# Issue, validate, or revoke a scoped mcp_lease_token (routed via daemon IPC)
oneagent token issue --thread thr_01 --scope write --ttl 900
oneagent token validate <token>
oneagent token revoke <token>

# Approve or deny a pending permission request (interactive TTY required; non-TTY calls are blocked)
oneagent approve <approval_id> --allow --reason "verified"
oneagent approve <approval_id> --deny --reason "unsafe command"

# Bridge SSH remote MCP JSON-RPC stdio calls into the local daemon
ssh host oneagent mcp-stdio --token-env ONEAGENT_MCP_LEASE_TOKEN

# Run embedded first-party Claude Code ACP adapter subprocess
oneagent internal adapter claude
```
