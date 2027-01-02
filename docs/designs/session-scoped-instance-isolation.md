# Per-Login-Session Daemon & GUI Isolation — EGM Design (v1)

Status: EGM design review rounds 1-2 + implementation code review rounds 3-4 complete; real-machine verified (macOS, Kylin Linux VM, Windows 11 VM)
Date: 2027-01-02

## 1. Problem & Goals

`oneagent daemon` is a user-level, on-demand process (never a root/system service). The
original v3.2 single-instance guard scoped everything by `<data_dir>/run`, which on all three
platforms is shared by every login session of the same OS user (Windows Terminal Services
sessions, Linux logind sessions, macOS security sessions).

Goals:

1. Strict **per-login-session** isolation for the daemon and GUI:
   - scope = (OS user data root, OS login-session identifier);
   - within one scope: at most one daemon and one GUI instance;
   - across scopes (different OS users, or multiple login sessions of the same OS user): each
     scope has its own daemon, GUI single-instance lock, IPC endpoint, boot token, lock file,
     and data directory;
   - duplicate launch in the same scope fails early with `ERR_DAEMON_ALREADY_RUNNING` without
     deleting the live socket or overwriting `ipc_boot_token`.
2. Keep Go core language-independent and static (`CGO_ENABLED=0`), no WebView, no local TCP;
   keep all three clients (macOS SwiftUI+AppKit, Windows WinUI 3, Linux Qt 6) path- and
   behavior-compatible with the Go core.
3. Keep `ONEAGENT_DATA_DIR` as an explicit, self-contained override root (`<root>/run`) for
   tests, automation, and isolated development; session scoping is not re-applied to it.
4. No secrets (boot token, env secrets) in logs; diagnostics record only non-sensitive scope
   metadata (`session_scope`, lock path, PID).

Non-goals:

- No system-wide/root daemon or OS service installer.
- No network listener changes; UDS/Named Pipe remain the only control-plane transports.
- No automatic destructive migration of the legacy per-user data directory; explicit
  `ONEAGENT_DATA_DIR` remains available to open legacy data.

## 2. Session Scope Identity

A sanitized scope key (`session_scope`) is derived in this priority order:

1. Explicit test/automation override `ONEAGENT_SESSION_ID` (non-empty) → `custom-<sanitized>`.
2. Windows: `ProcessIdToSessionId(GetCurrentProcessId())` → `win-<session_id>`
   (C# client: `Process.GetCurrentProcess().SessionId`).
3. macOS: `getaudit_addr(&info, sizeof(info))` → `asid-<ai_asid>` (pure Go raw syscall
   `SYS_GETAUDIT_ADDR`; Swift imports `Darwin.getaudit_addr`). Fallback if unavailable:
   `SECURITYSESSIONID` env → `sec-<sanitized>`.
4. Linux: `/proc/self/sessionid` (skip unset sentinel `4294967295`) →
   `audit-<sanitized>`; fallback `XDG_SESSION_ID` env → `xdg-<sanitized>` (kernel ID is
   process-independent within a login session, so GUI/terminal/ssh processes agree even if
   one lacks `XDG_SESSION_ID`); if neither exists, scope is empty and legacy per-user paths
   are used (headless/container compatibility).

Sanitization is byte-wise and identical across Go/Swift/C++/C#: keep ASCII
`[A-Za-z0-9._-]`, replace every other byte with `-`, cap at 64 bytes, reject empty/`.`/`..`.
The scope key is non-secret and safe as one path component.

## 3. Path & IPC Layout

When `ONEAGENT_DATA_DIR` is unset and `session_scope` is non-empty:

| Platform | DataDir | RunDir / IPC |
|---|---|---|
| macOS | `~/Library/Application Support/OneAgent/sessions/<scope>` | `<DataDir>/run`; UDS `oneagentd.sock`, token/lock in `run/` |
| Windows | `%LOCALAPPDATA%\OneAgent\sessions\<scope>` | `<DataDir>\run`; pipe `\\.\pipe\oneagentd-<user_sid>-<scope>`; token/lock in `run\` |
| Linux | `$XDG_DATA_HOME/oneagent/sessions/<scope>` (or `~/.local/share/oneagent/sessions/<scope>`) | `$XDG_RUNTIME_DIR/oneagent/sessions/<scope>` if set, else `<DataDir>/run` |

When `session_scope` is empty (unsupported/headless Linux/macOS fallback) use the legacy
per-user paths (`<base>` / `run`).

When `ONEAGENT_DATA_DIR` is set (including macOS `--data-dir`, perf gate, tests), use exactly
`PathsFromRoot(override)`: `<override>/run/oneagentd.sock` (Windows deterministic hashed pipe)
and no session nesting.

Each daemon writes `run/ipc_boot_token` (0600) and `run/oneagentd.lock` (PID) inside its own
scope. Multiple sessions of the same OS user therefore never share a lock, socket/pipe, token,
or SQLite/NDJSON data directory. This is mandatory because `control.db` is single-writer and
`RecoverAfterRestart` interrupts all `running` turns on startup; sharing data across
simultaneous daemons would corrupt/recover another session's active turns.

## 4. Single-Instance Semantics

- Daemon: acquire non-blocking exclusive lock on `RunDir/oneagentd.lock` (Unix `flock`,
  Windows `LockFileEx`) before touching socket/token/DB. Loser emits structured
  `ERR_DAEMON_ALREADY_RUNNING` JSON with `healthy`, `lock_path`, optional `pid`, exits non-zero;
  never unlinks socket or rewrites token. Same scope duplicate fails; different scope has a
  different lock path and starts independently.
- macOS GUI: single-instance lock file is `DataDir/run/oneagent-gui.lock`; session-scoped data
  dir makes it per-session. `NSRunningApplication` peer activation is only attempted when *our*
  lock acquisition fails; a peer in another login session must not block a valid new session.
- Linux GUI: `QLocalServer` name includes uid + session scope
  (`oneagent-linux-gui-<uid>-<scope>`), so same-uid different sessions are independent.
- Windows GUI: `Local\...` named mutex/event are already Terminal Services session-scoped; add
  the scope key to mutex/event/AppInstance registration keys for deterministic same-session
  dedup and to prevent cross-session AppInstance redirect.

## 5. Three-Platform Sync Matrix

| Concern | Go core | macOS Swift | Windows C# | Linux Qt/C++ |
|---|---|---|---|---|
| scope key | platform files + env override | audit API + env override | SessionId + env override | XDG_SESSION_ID / `/proc/self/sessionid` + env override |
| data/run paths | `DefaultRuntimePaths` | `RuntimePaths.defaultMacOSPaths` | `DaemonPaths.Resolve` | `DaemonPaths::resolve` |
| IPC endpoint | UDS / pipe name incl. SID+scope | UDS from paths | pipe from paths | UDS from paths |
| GUI single-instance | — | lock path per scope; lock authoritative | Local mutex/event/AppInstance key incl. scope | QLocalServer name incl. scope |
| diagnostics | lock_path + session_scope (no secrets) | paths shown in spans | paths in logs | paths in logs |

## 6. Compatibility, Failure Modes & Security

- Explicit `ONEAGENT_DATA_DIR` override bypasses session scoping; existing tests/perf/temp
  environments remain deterministic.
- Unset session ID falls back to legacy per-user path (never a shared `/tmp` or system path).
- Legacy default per-user directory is left untouched (no socket/token deletion, no DB move);
  users who need old data can point `ONEAGENT_DATA_DIR` at it. New default runs create
  session-scoped dirs with 0700/token 0600.
- Token remains per-scope, 0600, never logged; diagnostics must not log env values.
- If session key is malformed (path traversal/empty after sanitize), treat as empty/fallback,
  never escape `sessions/` or the user data root.
- Windows pipe DACL remains current-user-only (`D:P(A;;GA;;;<sid>)`) and
  `PIPE_REJECT_REMOTE_CLIENTS`.

## 7. Verification Plan

1. Go unit tests: scope sanitization, override precedence, default path resolution with
   `ONEAGENT_SESSION_ID` per platform, existing `ONEAGENT_DATA_DIR` behavior unchanged;
   cross-process daemon test: two session scopes under one HOME both run; same scope second
   gets `ERR_DAEMON_ALREADY_RUNNING` and preserves socket/token/PID.
2. macOS Swift tests: session-scoped default paths, audit session key non-empty, existing
   `SingleInstanceGuard` and path tests; `swift test`, `bundle_app.sh`.
3. Static checks: Windows `static_check.py`, Linux `static_check.py`; Go cross-compile
   `GOOS=windows`, `GOOS=linux` (`make size-check`), all binaries `< 18 MB`, zero TCP/WebView.
4. Real-machine macOS:
   - isolated HOME + real audit session: first daemon healthy, duplicate same scope rejected
     with `ERR_DAEMON_ALREADY_RUNNING`, boot token/socket unchanged;
   - same HOME + distinct `ONEAGENT_SESSION_ID` second daemon starts in separate
     `sessions/custom-*/run`, both daemons healthy, separate tokens/sockets;
   - `swift test`, bundle, existing GUI single-instance script with isolated data dirs, and
     `scripts/perf_gate.sh` remain green (no touching user's live daemon/app).
5. Code review loop: review diff (path parity, lock ordering, error handling, secret redaction,
   client sync), fix findings, rerun full gates; record rounds below.

## 8. EGM Review Log

### Round 1 — design critique

Findings:

1. **Per-user lock is not per-login-session**: `<data_dir>/run` is shared across sessions of
   one UID (Windows RDP, Linux logind, macOS audit sessions). Fixed by scope key + session
   paths in §2/§3.
2. **Cannot share `control.db` between simultaneous daemons**: single-writer pool and
   `RecoverAfterRestart` would interfere across sessions. Fixed by per-session `DataDir` and
   keeping `ONEAGENT_DATA_DIR` override self-contained.
3. **macOS `NSRunningApplication` peer check can reject another session's GUI**: lock must be
   authoritative; peer activation only on lock failure. Captured in §4.
4. **Windows GUI AppInstance key may be user-scoped, not session-scoped**: include scope in
   mutex/event/AppInstance keys and in daemon pipe name. Captured in §4/§5.
5. **Cross-language path drift risk**: every client must derive the same scope key and path
   layout; extract byte-wise identical sanitizer and test with injected `ONEAGENT_SESSION_ID`.
   Captured in §2/§5/§7.
6. **Legacy data compatibility**: no destructive migration; keep explicit `ONEAGENT_DATA_DIR`
   override and leave legacy dir untouched. Documented in §6.

### Round 2 — design re-review

- Verified failure-mode ordering: lock acquisition precedes socket/token/DB writes, so a
  rejected duplicate cannot damage live state.
- Verified scope fallback cannot escape root: sanitizer rejects `..` and caps length; empty
  scope falls back to legacy user-scoped path.
- Verified override precedence: `ONEAGENT_DATA_DIR` bypasses session nesting on Go/Swift/C++/C#
  (including Windows hashed pipe contract).
- Verified tests/perf isolation: existing tests and perf gate set explicit `ONEAGENT_DATA_DIR`;
  new real-machine tests use temporary HOME + session override, never the user's default
  data dir or live daemon.
- Result: no remaining design blockers; approved for implementation, followed by code review
  and real-machine validation loops.

## 9. Implementation Code Review & Verification Log

### Round 3 — implementation review

Findings fixed:

1. **Swift `defaultMacOSPaths` ignored an injected `HOME`** while Go `os.UserHomeDir` honors it,
   breaking path parity and isolated real-machine GUI tests. Added `RuntimePaths.legacyDataDir(
   environment:)` and used `environment["HOME"]` when present; added Swift test coverage.
2. **Swift daemon launcher always forwarded `ONEAGENT_DATA_DIR`**, which flattened a
   session-scoped default path into an override for the child daemon and lost the reported
   `session_scope` in `daemon.status`/diagnostics. Added `RuntimePaths.explicitDataDirOverride`:
   explicit override/`--data-dir`/screenshot still forwards `ONEAGENT_DATA_DIR`, while default
   session-scoped launches let the daemon resolve the same scope itself. `OneAgentAppMain` now
   keeps the resolved `RuntimePaths` for the launcher instead of rebuilding from `dataDir`.
3. **Linux scope-key priority could diverge within one login session** when some processes had
   `XDG_SESSION_ID` and others only `/proc/self/sessionid` (or vice versa). Switched Go and C++
   to prefer the process-independent kernel `/proc/self/sessionid` (`audit-*`) and fall back to
   `XDG_SESSION_ID` (`xdg-*`); design updated.
4. **Swift `LegacyStateMigrator` could re-run legacy prototype migration into a new session
   data dir** when the legacy per-user directory already contained a migrated `control.db`.
   Added a guard in `OneAgentAppMain` (skip only when session-scoped and legacy `control.db`
   exists); legacy directory remains untouched. Added `legacyDataDir` unit test.
5. **macOS UDS `sun_path` limit in tests**: temporary HOME with the long default session path
   exceeded 104 bytes; test temp HOME is shortened (`/tmp/oas-*`). Current real-user default
   socket path is 92 bytes (under the 104-byte limit); failure surfaces as a clear listen error.

### Round 4 — re-review

- Verified lock acquisition still precedes any socket/token/DB write; duplicate rejection keeps
  live socket/token/PID intact and reports the offending `session_scope`/`lock_path`.
- Verified sanitize/path/pipe formulas match across Go, Swift, C++, C# for ASCII OS IDs and
  `ONEAGENT_SESSION_ID` override; explicit override bypasses session nesting on all four paths.
- Verified client builds/checks: `swift test` 35 tests / 0 failures; Swift app bundle built;
  Go `GOOS=linux`/`GOOS=windows` builds and cross-compiled test binaries; Linux/Windows static
  checks pass; no new TCP listener/WebView/CGO dependency.
- Result: no remaining code-review blockers.

### Real-machine validation (macOS, 2027-01-02)

- Actual Go daemon login scope: `asid-100021`; independent Swift `getaudit_addr` probe returned
  `asid=100021`, `sizeof(auditinfo_addr)=48` (Go/Swift scope parity).
- Same-session duplicate daemon (isolated temp HOME, no override): exited non-zero with
  `ERR_DAEMON_ALREADY_RUNNING` + `"session_scope":"asid-100021"`; socket, token, and PID
  preserved; first daemon still healthy.
- Second session (`ONEAGENT_SESSION_ID=beta` under same temp HOME): independent
  `sessions/custom-beta` daemon healthy alongside actual-session daemon with distinct data dir,
  token, socket, and PID.
- Real GUI bundle single-instance test (temp HOME, alpha/beta sessions): duplicate alpha exited
  0 while first app+daemon stayed alive; beta started a separate GUI lock and daemon; only test
  PIDs were shut down/cleaned; existing user daemon (pid 74661) left untouched.
- Gates: `go test -race -coverprofile ... ./internal/... ./cmd/...` all packages pass
  (`internal/platform` coverage rose 0.0% → 26.5%); `go vet ./...` clean; `make size-check`
  binaries 12,069,474 / 12,837,024 / 12,987,904 bytes (11.51 / 12.24 / 12.39 MiB, all < 18 MB);
  `scripts/perf_gate.sh` passed (cold start 151.575 ms; RTT p50/p95/p99/max 0.207/0.310/0.364/
  0.597 ms; RSS app 127.47 MB + daemon 18.55 MB = 146.02 MB < 150 MB).

### Real-machine validation (Kylin Linux V10 SP1 x86_64 VM on winbox, 2027-01-02)

- Uploaded the Go linux-amd64 binary (`sha256 b176df78...`, 12,837,024 bytes); verified matching
  SHA-256 and `oneagent 0.1.0-dev` inside the Kylin VM.
- Actual Go daemon login scope from `/proc/self/sessionid`: `audit-240` (isolated temp
  HOME/XDG directories; `XDG_SESSION_ID` matched the same login session). Socket/token resolved
  under `<XDG_RUNTIME_DIR>/oneagent/sessions/audit-240`; `daemon.status.session_scope=audit-240`.
- Same-session duplicate daemon: rejected non-zero with `ERR_DAEMON_ALREADY_RUNNING` and the
  offending `session_scope`; socket, token, and PID preserved and the first daemon stayed healthy.
- Second session (`ONEAGENT_SESSION_ID=beta`): independent `custom-beta` daemon healthy alongside
  the actual-session daemon with distinct data dir, token, socket, and PID.
- Explicit `ONEAGENT_DATA_DIR` override: self-contained `<override>/run/oneagentd.sock`,
  `session_scope` empty; graceful RPC shutdown OK; temporary directories cleaned.
- Note (daemon-only round): the Kylin image has no Qt6 runtime/dev packages (`libQt6Core`
  absent); follow-up GUI validation below uses a self-contained `.deb` built on devbox.

### Real-machine validation (Windows 11 x64 VM on winbox, 2027-01-02)

- Uploaded the Go windows-amd64 binary (`sha256 bdd6321c...`, 12,987,904 bytes) to the Win11 VM;
  verified matching SHA-256 and `oneagent 0.1.0-dev`. SSH login processes in this VM run in
  Windows Terminal Services session 0 (`ProcessIdToSessionId` → `win-0`), using isolated temp
  `LOCALAPPDATA`.
- Actual daemon scope `win-0`; pipe
  `\\.\pipe\oneagentd-S-1-5-21-2853974873-141389069-284195645-1001-win-0`;
  `daemon.status.session_scope=win-0`, data dir under temp
  `%LOCALAPPDATA%\OneAgent\sessions\win-0`; reported PID matched the live daemon.
- Same-session duplicate: exited non-zero with `ERR_DAEMON_ALREADY_RUNNING` and
  `"session_scope":"win-0"`; token unchanged, pipe/status still served the live PID.
- Second session (`ONEAGENT_SESSION_ID=beta`): independent `custom-beta` daemon on the
  `...-custom-beta` pipe with distinct data dir, token, and PID; both daemons healthy
  simultaneously.
- Explicit `ONEAGENT_DATA_DIR` override: self-contained `<override>\run`, deterministic hashed
  test pipe, `session_scope` empty; all daemons shut down gracefully via RPC; temporary files and
  directories removed; Win11 VM restored to powered off (Kylin VM left running).
- Note (daemon-only round): the Win11 VM has no .NET/WinUI toolchain or installed OneAgent
  Windows client; follow-up GUI validation below deploys a WinUI publish from winbox and runs it
  in real interactive session 1.

### Real-machine GUI validation (Kylin Linux V10 SP1 x86_64 VM on winbox, 2027-01-02)

- Built the Linux Qt client from current source (Qt 6.8.3 + QTermWidget 2.4.0, including the
  `AppController.cpp` lambda-capture compile fix) into a self-contained `.deb`;
  `oneagent-linux --version` = `OneAgentLinux 0.2.5`; packaged daemon SHA-256
  `b176df7806ae5eb8579ea6c4c5db622d0f8f20d2658f21392d311878b235d41d` matched the updated
  session-scoped Go linux-amd64 binary.
- Extracted the package and ran the real Qt GUI against the live X11 session (`DISPLAY=:0`,
  `XAUTHORITY=/home/wxg/.Xauthority`) with isolated temp `HOME`/`XDG_*` directories.
  Actual login scope from `/proc/self/sessionid` (`XDG_SESSION_ID` matched): `audit-260`;
  data dir `<temp XDG_DATA_HOME>/oneagent/sessions/audit-260`, run dir
  `<temp XDG_RUNTIME_DIR>/oneagent/sessions/audit-260`.
- Real window created and mapped: `wmctrl` / `xwininfo -id` reported `OneAgent — Workbench`
  (`0x00400007`), geometry `1360x860+144+288`, `Map State: IsViewable`; activating it with
  `wmctrl -i -a` and capturing the root window confirmed the rendered OneAgent Workbench UI on
  the Kylin desktop. Daemon `daemon.status` reported `session_scope=audit-260` and the matching
  data dir/socket.
- Same-session duplicate GUI: exited `rc=0` in 0.06s; first GUI, daemon PID, boot token, and
  socket preserved.
- Second session (`ONEAGENT_SESSION_ID=beta`): started a separate GUI and daemon with
  `session_scope=custom-beta` under separate `sessions/custom-beta` data/run dirs; both GUI/daemon
  pairs healthy simultaneously and both windows reported `OneAgent — Workbench`; duplicate beta
  exited `rc=0`; RPC shutdown and cleanup removed all test processes and temp dirs. `RESULT=PASS`.
- Note: the fresh manylinux build container lacked `libxcb-cursor.so.0` and related XCB helper
  libraries; they were copied from the prior v0.2.4 package into the build environment to produce
  the test `.deb`. No product code change was needed for the GUI behavior.

### Real-machine GUI validation (Windows 11 x64 VM on winbox, 2027-01-02)

- Built the WinUI client (`dotnet publish -c Release -r win-x64 --self-contained false
  -p:Platform=x64 -p:WindowsPackageType=None`) from updated source with scope-keyed GUI
  mutex/event/AppInstance (`DaemonPaths.Resolve().SessionScope`), replaced `oneagent.exe` with
  the updated session-scoped Go windows-amd64 daemon, and deployed the 173-file payload to the
  Win11 VM.
- Launched the real GUI in interactive console session 1 under a temporary local standard user
  (`ProcessIdToSessionId` → `win-1`, user SID `S-1-5-21-2853974873-141389069-284195645-1006`)
  after dismissing the first-logon privacy screen; `%LOCALAPPDATA%\OneAgent\sessions\win-1` and
  pipe `\\.\pipe\oneagentd-S-1-5-21-2853974873-141389069-284195645-1006-win-1` were used.
- First GUI: visible top-level window `OneAgent`; GUI PID 8036, daemon PID 5944,
  `daemon.status.session_scope=win-1`; screenshot showed the rendered OneAgent Workbench window
  on the Windows 11 desktop (status bar `守护进程在线 · PID 5944`).
- Same-session duplicate GUI: exited `rc=0` in 0.54s; first GUI, daemon, token, and pipe
  preserved.
- Second session (`ONEAGENT_SESSION_ID=beta`): GUI PID 1180 + daemon PID 6352 with
  `session_scope=custom-beta` on a separate pipe/data dir; both GUI/daemon pairs healthy
  simultaneously; screenshot showed the second window (status bar `守护进程在线 · PID 6352`);
  duplicate beta exited `rc=0` in 0.69s; RPC shutdown terminated both test daemons and GUIs.
  `RESULT=PASS`.
- Cleanup: removed temporary user/profile, AutoAdminLogon registry values, scheduled tasks,
  Startup launcher, and `C:\Users\Public\oa-gui-session`; verified no `OneAgent` test processes
  remained and powered the Win11 VM off (Kylin VM left running).
