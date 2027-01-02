# OneAgent

Local-first, cross-platform desktop Agent orchestration platform built on the **v3.2 Pure-Native Architecture**: a single `CGO_ENABLED=0` Go 1.24+ orchestration core (`oneagent`) paired with OS-native desktop clients connecting directly over local OS IPC (Unix Domain Sockets / Named Pipes — zero WebView, zero `127.0.0.1` HTTP/WebSocket exposure, zero Rust/C++).

## Architecture & Platform Roadmap

- **Shared Core (V1a · Done)**: Go 1.24+ single static binary (`CGO_ENABLED=0`) handling frozen ACP v1 stdio orchestration (`kimi`, `claude`, `codex`, and custom ACP profiles), per-repo Git Worktree locking, Fail-Closed human approvals with `O_NOFOLLOW` path guards, scoped `mcp_lease_token`s, hybrid persistence (SQLite WAL `control.db` + per-thread NDJSON event logs), structured locale-independent `error_code`s, zero-overhead Debug tracing (`internal/diag`), a shared stdlib-only update module (`internal/update`) backed by immutable GitHub Releases, dynamic model/effort/permission-mode switching with context compaction and per-turn TPS metrics, bounded (10 KiB) cross-driver handoff capsules, parallel subagent trees, and turn-level Git checkpoints.
- **macOS 15+ Client (V1a · Done)**: Pure-native **Swift 6 + SwiftUI + AppKit + SwiftTerm** (`clients/macos/`), connecting directly to `oneagentd.sock` via POSIX `AF_UNIX` 4-byte length-prefixed JSON-RPC 2.0, with Touch ID high-risk approval confirmation, menu bar tray (`NSStatusItem`), Light/Dark adaptive themes, `zh-CN`/`en-US` localization, and `os.Logger` + `OSSignposter` diagnostics.
- **Windows 11 Client (V1b · Done)**: Pure-native **WinUI 3 + ConPTY** (`clients/windows/`), with pure-Go Windows Named Pipe transport (`\\.\pipe\oneagentd-<user-SID>-<session_scope>`, protected DACL, `PIPE_REJECT_REMOTE_CLIENTS`), Mica backdrop, Windows Hello high-risk approval step-up, `ETW`/`EventSource` + JSONL diagnostics, and MSIX build/sign script. Windows 11 build (dotnet publish + unsigned MSIX via MakeAppx), Go Windows tests, and unpackaged client+daemon runtime update-card smoke were validated on a Windows devbox (VS 2026 / Windows SDK); signing, Windows Hello, ConPTY, tray and Mica theme switching remain for interactive/CI coverage.
- **Linux Client (V1b · Done)**: Pure-native **Qt 6 + QTermWidget** (`clients/linux/`), direct UDS IPC, Daylight Slate/Obsidian Navy themes, `zh_CN`/`en_US` translations, `QLoggingCategory` + JSONL diagnostics, and LGPL packaging notices with deb/rpm + AppImage build scripts. Deb/rpm packaging was built and smoke-tested in the devbox Ubuntu container; arm64 and GitHub-hosted Qt 6.8 builds are tracked by the Release workflow.
- **HarmonyOS PC (Phase 3 · Seam)**: **ArkTS / ArkUI** pure-native client seam documented in [clients/harmonyos/README.md](clients/harmonyos/README.md) with UDS 4-byte framing checklist, `HiLog` + `HiTraceMeter` diagnostics contract, bilingual requirements, and pending DevEco implementation items.

### Design & Specification Assets

- Architecture specification (v3.2 Pure-Native + Observability Contract): [docs/designs/oneagent-architecture.md](docs/designs/oneagent-architecture.md)
- Cross-platform Native UI Design & Polish Guide (v3.1): [docs/designs/native-ui-design-guide.md](docs/designs/native-ui-design-guide.md)
- Tier-1 CLI protocol spike notes: [docs/designs/driver-spike-notes.md](docs/designs/driver-spike-notes.md)
- Shared update module (GitHub Releases, security model, RPC/state contract): [docs/designs/update-module.md](docs/designs/update-module.md)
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
  transport/            4-byte big-endian length-prefixed JSON-RPC over UDS (Unix) / Named Pipe (Windows) with trace_id propagation
  update/               Shared Go update module (GitHub Releases check/download/verify/hand-off, stdlib only)
protocol/               Protobuf v1 contracts (buf.yaml, envelope/session/orchestration/registry)
clients/macos/          macOS 15+ Swift 6 pure-native client (OneAgentCore + OneAgentApp + bundle_app.sh)
clients/linux/          Linux Qt 6 + QTermWidget pure-native client (CMake, QML, translations, deb/rpm + AppImage scripts)
clients/windows/        Windows 11 WinUI 3 + ConPTY client (.NET 8, MSIX manifest, build_windows.ps1)
clients/harmonyos/      HarmonyOS PC ArkTS/ArkUI seam README (Phase 3 protocol checklist)
scripts/                Automated cross-platform performance gate (perf_gate.sh)
```

## Prerequisites

- **Go 1.26+** (release binaries are uniformly built with `CGO_ENABLED=0`; `go test -race` uses the host C toolchain)
- **macOS 15+ & Swift 6** (for building, testing, and bundling `dist/OneAgent.app`)
- **Optional target-OS toolchains**: Qt 6 + QTermWidget on Linux; .NET 8 SDK + Windows App SDK/Windows SDK on Windows (Go cross-builds and static checks run anywhere)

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

# 5. Run automated performance gate under ONEAGENT_DEBUG=1
#    (3-platform < 18 MiB binaries, daemon cold start < 500 ms,
#     Swift<->Go UDS RTT P99 < 5 ms, idle/light App + daemon RSS < 150 MB)
./scripts/perf_gate.sh

# 6. Build macOS DMG (ad-hoc default; Developer ID + notarize toggles)
#    --arch arm64|x86_64 and --version <version> select the release target.
./clients/macos/scripts/build_dmg.sh --ad-hoc --arch arm64 --version 0.1.0
./clients/macos/scripts/build_dmg.sh \
  --identity "Developer ID Application: <Team Name> (<TEAMID>)" \
  --notarize --keychain-profile oneagent-notary

# 7. Build Linux deb/rpm packages (on Linux with Qt 6.5+ and QTermWidget 6)
clients/linux/scripts/build_packages.sh --format deb,rpm --arch amd64 --version 0.1.0 --build

# 8. Static checks for Linux Qt and Windows WinUI 3 clients
python3 clients/linux/scripts/static_check.py
python3 clients/windows/scripts/static_check.py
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

## Release Packaging & Login Item (macOS)

- **Launch at Login**: Settings → Startup exposes a native `SMAppService.mainApp` toggle (`clients/macos/Sources/OneAgentCore/LoginItemManager.swift`). Status is refreshed when Settings opens; if macOS returns `requiresApproval`, the sheet shows a localized prompt directing the user to System Settings → General → Login Items.
- **DMG signing/notarization**: `clients/macos/scripts/build_dmg.sh` accepts `--arch arm64|x86_64` and `--version <version>`, builds/stages `dist/OneAgent.app`, applies ad-hoc or Developer ID Application signing (hardened runtime), produces `dist/OneAgent-<version>-macos-<arch>.dmg` with an Applications symlink, verifies signatures/checksums, and optionally runs `xcrun notarytool submit --wait`, `xcrun stapler staple`, and `xcrun stapler validate` when `--notarize` is passed. Credentials are never echoed or logged; the keychain profile flow (`xcrun notarytool store-credentials <profile>`) is recommended.
- **Linux packages**: `clients/linux/scripts/build_packages.sh` builds self-contained `.deb` and `.rpm` packages (amd64/arm64) with a `/usr/bin/oneagent-linux` launcher, bundled Qt 6/QTermWidget runtime under `/usr/lib/<package>/`, desktop entry, icons, QTermWidget color schemes, and notices under `/usr/share/doc/`. The AppImage script remains available for single-file distribution. See [clients/linux/README.md](clients/linux/README.md).
- **GitHub Actions releases**: Pushing a `v<major>.<minor>.<patch>` tag (or manually dispatching the Release workflow with an existing tag) queues Linux deb+rpm (amd64/arm64), Windows MSIX (x64/ARM64), and macOS DMG (arm64/x86_64) builds, uploads artifacts, generates `SHA256SUMS.txt`, and creates the GitHub Release. Published releases are immutable: publishing fails closed if a Release already exists for the tag and never uses `--clobber`; rollback is forward-only via a new version tag. Release artifacts are unsigned or ad-hoc/self-signed, and the in-app updater performs HTTPS checksum verification only (`publisher_verified=false`, no publisher signature verification) and displays an explicit warning in all clients. See [docs/release/packaging.md](docs/release/packaging.md), [docs/designs/update-module.md](docs/designs/update-module.md), and [.github/workflows/release.yml](.github/workflows/release.yml).
- **Client source status**: Linux Qt 6 and Windows WinUI 3 clients ship complete build/package scripts and static checks in this repository. On devboxes, the Windows WinUI 3 client was built/published and packed as an unsigned versioned MSIX (non-canonical `ONEAGENT_DATA_DIR` pipe parity and runtime update-card smoke verified), and the Linux Qt 6 client was rebuilt with Qt 6.8.2 and Xvfb-smoke-tested for the update card; Windows ARM64/signing, Linux arm64 package CI, and GitHub Actions runner executions remain tracked for target-OS CI. See [clients/linux/README.md](clients/linux/README.md), [clients/windows/README.md](clients/windows/README.md), and [clients/harmonyos/README.md](clients/harmonyos/README.md).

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
