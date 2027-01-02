# OneAgent for Windows (WinUI 3)

Native Windows desktop workbench for the OneAgent orchestration daemon. It uses a .NET 8 / WinUI 3 client that connects **directly** to the pure-Go daemon over a local Windows Named Pipe — there is no WebView/WebView2 control or API in application code, no local TCP listener, and no Rust component. `Microsoft.WindowsAppSDK` transitively carries unused WebView2 loader/Core projection DLLs in publish output (see `NOTICE.md`).

## Architecture

- **Go daemon transport** (`internal/transport/ipc_windows.go`, `internal/platform/pipe_windows.go`)
  - Endpoint: `\\.\pipe\oneagentd-<current-user-SID>-<session_scope>` by default (`win-<TerminalServicesSessionId>`, or `custom-*` with `ONEAGENT_SESSION_ID`; legacy `\\.\pipe\oneagentd-<current-user-SID>` only when no session ID is available). When `ONEAGENT_DATA_DIR` is set for tests, both daemon and client join `<dir>` with `run\oneagentd.sock` and lexically clean the result (Go 1.26 Windows `filepath.Join`/`filepath.Clean` / C# `JoinWindowsPath`/`CleanWindowsPath`), then map it through FNV-1a 32-bit to `\\.\pipe\oneagentd-test-<hash>`, isolating parallel test data dirs.
  - Security descriptor: protected DACL `D:P(A;;GA;;;<user-sid>)` built from the current process token SID — only the current logged-in user can open the pipe.
  - Pipe mode includes `PIPE_REJECT_REMOTE_CLIENTS`; overlapped I/O with deadlines and cancellation.
  - Wire protocol: 4-byte big-endian length prefix + UTF-8 JSON-RPC 2.0 frames (16 MiB max), `auth.hello` with the daemon's 0600-equivalent `ipc_boot_token`, and full-duplex `events.push` notifications.
- **Client IPC** (`Services/NamedPipeIpcClient.cs`)
  - `NamedPipeClientStream` in full-duplex asynchronous mode, identical framing and `auth.hello` handshake.
  - Pending-call table by JSON-RPC id, `events.push` event pump, send serialization, 16 MiB frame guard, automatic disconnect/notification callbacks.
  - Opt-in diagnostics record `trace_id`, `dur_ms`, `bytes_in`, `bytes_out`, `err_code` with zero hot-path allocation when disabled.
- **Daemon launcher** (`Services/DaemonLauncher.cs`)
  - Resolves `%LOCALAPPDATA%\OneAgent\sessions\<session_scope>` (`%LOCALAPPDATA%\OneAgent` when no session scope), `run\ipc_boot_token`, `run\oneagentd.lock`, and the current user's pipe SID + session scope; `ONEAGENT_DATA_DIR` remains self-contained (`<override>\run`).
  - Finds `oneagent.exe` via `ONEAGENT_BIN` / `ONEAGENT_DAEMON_PATH`, the app directory, or `PATH`; starts `oneagent.exe daemon [--debug]` detached with `CreateNoWindow`, validating the hex boot token without logging it.
- **UI**
  - WinUI 3 shell with a 44px custom title bar, 256px workspace/thread sidebar, conversation stream, approvals, composer, and 392px inspector (Diff / Skills / Diagnostics).
  - **Mica** backdrop via `MicaBackdrop` plus DWM dark-mode/backdrop attributes (`Services/MicaHelper.cs`).
  - Dual theme tokens in `Themes/ThemeTokens.xaml`: “Daylight Slate” (Light) and “Obsidian Navy” (Dark), using the v3.1 design guide colors, radii (12/8/6), and dimensions.
  - **Windows Hello** step-up (`Windows.Security.Credentials.UI.UserConsentVerifier`) for high-risk approvals before `approval.resolve { allow: true }` is sent; denial/cancel/unavailable outcomes never approve.
  - **ConPTY terminal** (`Terminal/ConPtySession.cs`, `Terminal/TerminalView.xaml`): `CreatePseudoConsole` / `ResizePseudoConsole` / `ClosePseudoConsole`, `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE`, and a native terminal drawer.
  - **Tray icon** (`Services/TrayIcon.cs`): native `Shell_NotifyIconW` with `Assets/OneAgent.ico` and localized Show/Exit menu items.
  - **Updates card** in Settings (`Models/UpdateModels.cs`, `MainWindow.xaml(.cs)`): uses shared Go update RPCs (`update.status/check/download/cancel/install`) with 800 ms status polling while an update operation is active; the daemon publishes `update.state` push events (the Windows client currently refreshes status via RPC polling; push events are logged/received by the IPC event pump); checks the stable channel (the daemon RPC supports an opt-in pre-release channel, not exposed in v1 UI), shows download progress text, checksum-verified install hand-off via ShellExecute, localized update error codes, and the `publisher_verified=false` (checksum-only, unsigned MSIX) warning.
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
- `clients\windows\dist\OneAgent.Windows_<X.Y.Z.0>_x64.msix` — unsigned or signed MSIX; the four-part identity version is derived from `-Version` (for example `-Version 0.1.0` or `-Version 0.1.0-dev` produces `OneAgent.Windows_0.1.0.0_x64.msix` and `Identity Version="0.1.0.0"`).

Manual build:

```powershell
$env:CGO_ENABLED='0'; $env:GOOS='windows'; $env:GOARCH='amd64'
go build -trimpath -ldflags '-s -w -X oneagent/internal/cli.Version=0.1.0-dev' -o bin\windows\oneagent.exe ./cmd/oneagent

dotnet restore clients\windows\src\OneAgent.Windows\OneAgent.Windows.csproj
dotnet publish clients\windows\src\OneAgent.Windows\OneAgent.Windows.csproj `
  -c Release -r win-x64 --self-contained false -p:Platform=x64 -p:WindowsPackageType=None
```

To run unpackaged, keep `oneagent.exe` beside `OneAgent.Windows.exe` (or set `ONEAGENT_BIN`). The client launches the daemon automatically and connects to `\\.\pipe\oneagentd-<user_sid>-<session_scope>` (per-login-session).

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

Validated on a Windows 11 devbox (Visual Studio 2026 Enterprise + Windows SDK 10.0.26100 + .NET 8):

1. `dotnet restore` and WinUI 3 XAML compile/publish (`OneAgent.Windows.csproj`, Release x64, unpackaged) succeeded with generated `resources.pri`.
2. Standard `clients/windows/scripts/build_windows.ps1` built the staged payload and unsigned `OneAgent.Windows_0.1.0.0_x64.msix` with `MakeAppx.exe` (35.34 MiB; daemon 11.91 MiB). The final round 3 build with `-Version 0.2.0-rc.1` produced `OneAgent.Windows_0.2.0.0_x64.msix` (35.11 MiB, staged `Identity Version="0.2.0.0"`, `ProcessorArchitecture="x64"`), while the default build still produced `OneAgent.Windows_0.1.0.0_x64.msix`.
3. Go Windows tests for `internal/transport`, `internal/cli`, and `internal/update` passed on Windows, including the Named Pipe auth/concurrency suite and `ONEAGENT_DATA_DIR` pipe-hash vectors (`ba4c7b9e`, `34421701` after `C:/tmp/test` cleaning). An 89-case Go 1.26 vs C# `CleanWindowsPath`/`JoinWindowsPath`/`ToPipeName` parity harness (empty/relative/drive/UNC/device/forward-slash/dot segments) also passed on Windows.
4. Unpackaged client + daemon runtime smoke launched the window (`OneAgent`), connected over the Named Pipe (`auth.hello` + RPCs), and exercised the Settings update card: idle → checking → localized error state on GitHub check failure (network unavailable in the devbox). The round 3 smoke used a non-canonical mixed-slash/dot `ONEAGENT_DATA_DIR` override, connected on the expected `oneagentd-test-<hash>` pipe (`0.2.0-rc.1` shown in the client), and kept the localized error visible after the follow-up status refresh. Diagnostics recorded `update.state` events published by the daemon; the UI state was driven by status RPC responses and polling. Chinese UI verified from real screenshots; English resource parity remains statically checked.

Not covered by this smoke: signed MSIX installation (`signtool`/certificate), Windows Hello high-risk approval prompt, ConPTY shell interaction, tray icon menu, and Mica Light/Dark switching. These require interactive desktop/signing coverage on Windows CI.

Local macOS validation completed: `GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build/vet`, Windows test compilation, stripped daemon size `< 18 MiB`, and `python3 clients/windows/scripts/static_check.py`.
