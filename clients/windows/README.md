# OneAgent for Windows (WinUI 3)

Native Windows desktop workbench for the OneAgent orchestration daemon. It uses a .NET 8 / WinUI 3 client that connects **directly** to the pure-Go daemon over a local Windows Named Pipe — there is no WebView/WebView2 control or API in application code, no local TCP listener, and no Rust component. `Microsoft.WindowsAppSDK` transitively carries unused WebView2 loader/Core projection DLLs in publish output (see `NOTICE.md`).

## Architecture

- **Go daemon transport** (`internal/transport/ipc_windows.go`, `internal/platform/pipe_windows.go`)
  - Endpoint: `\\.\pipe\oneagentd-<current-user-SID>` (default; override with `ONEAGENT_DATA_DIR` for tests only).
  - Security descriptor: protected DACL `D:P(A;;GA;;;<user-sid>)` built from the current process token SID — only the current logged-in user can open the pipe.
  - Pipe mode includes `PIPE_REJECT_REMOTE_CLIENTS`; overlapped I/O with deadlines and cancellation.
  - Wire protocol: 4-byte big-endian length prefix + UTF-8 JSON-RPC 2.0 frames (16 MiB max), `auth.hello` with the daemon's 0600-equivalent `ipc_boot_token`, and full-duplex `events.push` notifications.
- **Client IPC** (`Services/NamedPipeIpcClient.cs`)
  - `NamedPipeClientStream` in full-duplex asynchronous mode, identical framing and `auth.hello` handshake.
  - Pending-call table by JSON-RPC id, `events.push` event pump, send serialization, 16 MiB frame guard, automatic disconnect/notification callbacks.
  - Opt-in diagnostics record `trace_id`, `dur_ms`, `bytes_in`, `bytes_out`, `err_code` with zero hot-path allocation when disabled.
- **Daemon launcher** (`Services/DaemonLauncher.cs`)
  - Resolves `%LOCALAPPDATA%\OneAgent`, `run\ipc_boot_token`, `run\oneagentd.lock`, and the current user's pipe SID.
  - Finds `oneagent.exe` via `ONEAGENT_BIN` / `ONEAGENT_DAEMON_PATH`, the app directory, or `PATH`; starts `oneagent.exe daemon [--debug]` detached with `CreateNoWindow`, validating the hex boot token without logging it.
- **UI**
  - WinUI 3 shell with a 44px custom title bar, 256px workspace/thread sidebar, conversation stream, approvals, composer, and 392px inspector (Diff / Skills / Diagnostics).
  - **Mica** backdrop via `MicaBackdrop` plus DWM dark-mode/backdrop attributes (`Services/MicaHelper.cs`).
  - Dual theme tokens in `Themes/ThemeTokens.xaml`: “Daylight Slate” (Light) and “Obsidian Navy” (Dark), using the v3.1 design guide colors, radii (12/8/6), and dimensions.
  - **Windows Hello** step-up (`Windows.Security.Credentials.UI.UserConsentVerifier`) for high-risk approvals before `approval.resolve { allow: true }` is sent; denial/cancel/unavailable outcomes never approve.
  - **ConPTY terminal** (`Terminal/ConPtySession.cs`, `Terminal/TerminalView.xaml`): `CreatePseudoConsole` / `ResizePseudoConsole` / `ClosePseudoConsole`, `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE`, and a native terminal drawer.
  - **Tray icon** (`Services/TrayIcon.cs`): native `Shell_NotifyIconW` with `Assets/OneAgent.ico` and localized Show/Exit menu items.
  - Bilingual UI resources: `Strings/en-US/Resources.resw` and `Strings/zh-CN/Resources.resw` with key parity verified by static checks.
- **Diagnostics** (`Services/Diagnostics.cs`)
  - ETW `EventSource` provider `OneAgent-Windows`.
  - Structured JSONL: `%LOCALAPPDATA%\OneAgent\logs\windows-debug.jsonl` with `trace_id`, `dur_ms`, `bytes_in`, `bytes_out`, `err_code`, `rss_mb` (`GetProcessMemoryInfo`), and daemon memory samples.
  - Enabled only by the Diagnostics setting or `ONEAGENT_DEBUG=1`; disabled by default so hot paths skip trace IDs, timers, and allocations. Tokens/secrets are never logged.

## Requirements

- Windows 10 1809+ (build 17763) or Windows 11.
- .NET 8 SDK.
- Windows App SDK runtime (the client is configured self-contained; NuGet restore fetches `Microsoft.WindowsAppSDK` 1.6 and `Microsoft.Windows.SDK.BuildTools`).
- Windows SDK for `MakeAppx.exe` / `signtool.exe` when producing or signing MSIX.
- Go 1.26+ and Python 3 to rebuild/validate from source.

## Build and package

From the repository root:

```powershell
# Full build: Go daemon (CGO_ENABLED=0) + WinUI 3 client + MSIX staging/packing
powershell -ExecutionPolicy Bypass -File clients\windows\scripts\build_windows.ps1

# Require MSIX output and sign with a certificate thumbprint
powershell -ExecutionPolicy Bypass -File clients\windows\scripts\build_windows.ps1 `
  -Platform x64 -RequireMakeAppx -CertThumbprint <SHA1_THUMBPRINT>

# ARM64
powershell -ExecutionPolicy Bypass -File clients\windows\scripts\build_windows.ps1 -Platform ARM64
```

Script outputs:

- `bin\windows\oneagent.exe` — Go daemon (`CGO_ENABLED=0`, asserted `< 18 MiB`).
- `clients\windows\dist\publish\x64\` — unpackaged WinUI 3 client with `oneagent.exe` and `Assets\`.
- `clients\windows\dist\msix-stage\x64\` — MSIX staging directory.
- `clients\windows\dist\OneAgent.Windows_0.1.0.0_x64.msix` — unsigned or signed MSIX.

Manual build:

```powershell
$env:CGO_ENABLED='0'; $env:GOOS='windows'; $env:GOARCH='amd64'
go build -trimpath -ldflags '-s -w -X oneagent/internal/cli.Version=0.1.0-dev' -o bin\windows\oneagent.exe ./cmd/oneagent

dotnet restore clients\windows\src\OneAgent.Windows\OneAgent.Windows.csproj
dotnet publish clients\windows\src\OneAgent.Windows\OneAgent.Windows.csproj `
  -c Release -r win-x64 --self-contained false -p:Platform=x64 -p:WindowsPackageType=None
```

To run unpackaged, keep `oneagent.exe` beside `OneAgent.Windows.exe` (or set `ONEAGENT_BIN`). The client launches the daemon automatically and connects to `\\.\pipe\oneagentd-<user_sid>`.

## Static validation

```bash
python3 clients/windows/scripts/static_check.py
```

Checks XML/XAML well-formedness, en-US/zh-CN resw parity and x:Uid/code key coverage, forbidden mechanisms (WebView/WebView2/TCP), Named Pipe/DACL/Windows Hello/ConPTY/ETW/Mica/tray/MSIX seams, ICO/PNG assets, C#/PowerShell delimiter balance, and build script constraints.

On the Go side, cross-compile and vet without Windows toolchain:

```bash
gofmt -l internal cmd
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build ./...
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go vet ./...
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go test -c -o /tmp/oneagent-transport.test.exe ./internal/transport
```

## Validation status

This repository's development host is macOS without `dotnet`, PowerShell (`pwsh`), or the Windows SDK, so the following must be validated on a Windows host / Windows CI:

1. `dotnet restore` and WinUI 3 XAML compile (`OneAgent.Windows.csproj`).
2. Go Windows named-pipe runtime tests (`go test ./internal/transport ./internal/platform ./internal/cli` on Windows; `ipc_windows_test.go` is build-tagged `windows`).
3. End-to-end launch of client + daemon over `\\.\pipe\oneagentd-<SID>`, Windows Hello prompt for a high-risk approval, ConPTY shell interaction, tray icon menu, and Mica Light/Dark switching.
4. MSIX packing/signing with the Windows SDK (`MakeAppx.exe`, `signtool.exe`).

Local validation completed: `GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build/vet`, Windows test compilation, stripped daemon size `< 18 MiB`, and `python3 clients/windows/scripts/static_check.py`.
