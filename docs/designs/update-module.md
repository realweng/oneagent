# OneAgent Update Module — Design (Post-EGM Review v3)

Status: Revised after EGM design/implementation review rounds 1-4 (2027-01-01); round 4 notes resolved, ready for release verification
Reviewers: Elephant (architecture), Goldfish (security/adversarial), Critic (cross-platform clients)

Review round 1 verdicts: PASS_WITH_CHANGES (architecture), FAIL (security),
PASS_WITH_CHANGES (clients). All blocking findings are addressed below; see
§13 for the resolution mapping.

## 1. Goal and v1 scope

Add a shared, fail-closed update capability for the three native desktop
clients (macOS Swift, Windows WinUI 3, Linux Qt 6). Release discovery,
verification, download, and staging live in one pure-Go package used by the
single Go daemon; each client adds a small Settings UI surface and consumes the
daemon RPC contract. Update source: this repository's GitHub Releases
(`realweng/oneagent`, matching `${{ github.repository }}` in
`.github/workflows/release.yml`).

In scope (v1):

- Manual update check against GitHub Releases (stable channel by default; RPC
  supports an opt-in `include_prerelease` flag, UI sends stable only).
- Exact platform/arch asset selection, download, size/shape checks, and
  SHA256 verification against release `SHA256SUMS.txt`.
- Local staging under a per-user cache directory, opaque atomic persistence.
- OS hand-off:
  - **Linux**: deb or rpm package hand-off (`xdg-open` if usable, otherwise
    verified path + single-quoted command hint); no privilege escalation and
    no package-manager invocation by the daemon.
  - **macOS**: DMG hand-off via fixed `/usr/bin/open` with quarantine xattr.
  - **Windows**: MSIX hand-off via `ShellExecuteW` (no `cmd.exe` shell).
- Minimal Settings UI in all three clients with polling-driven state, Cancel,
  Install/Open installer, localized errors, and disabled-error-code rendering.
- No CLI subcommand in v1 (RPC/UI only; "CLI" removed from scope).

Explicitly out of scope / deferred (documented accepted risks):

- No AppImage update path in v1. `release.yml` publishes only deb/rpm on Linux
  and `build_appimage.sh` is not wired into Releases; AppImage matching and
  atomic self-replace are removed from v1 to avoid dead/unreachable code.
- No silent background auto-check, auto-install, daemon restart, or killing of
  client/daemon processes. On Windows, an MSIX upgrade can terminate packaged
  processes; clients treat disconnect during/after hand-off as expected and
  reconnect.
- No code signing/notarization PKI changes in this iteration (DMGs remain
  ad-hoc; MSIX remains unsigned unless release admin supplies a certificate).
  Unsigned MSIX may be rejected by App Installer (not merely warned).
- **Trust anchor / publisher authenticity**: v1 verifies `SHA256SUMS.txt` over
  HTTPS from GitHub and displays a "checksum verified — publisher signature
  not configured" label (`publisher_verified=false`). This is an explicit
  accepted risk for v1. Mitigations: exact pinned repository, no user/client
  URLs, immutable published releases (remove `--clobber` from the release
  workflow; releases require a new tag), strict validation, and a reserved
  `SHA256SUMS.txt.sig` extension point for future Ed25519/minisign signing.
  Docs/release notes must label unsigned DMG/MSIX and checksum-only
  verification clearly. Tag protection/release immutability is a REQUIRED pre-release checklist
  item in repository settings (the residual-risk framing depends on it).

## 2. Constraints and principles

- Pure Go standard library only (no new Go module dependencies). Daemon stays
  `CGO_ENABLED=0`, cross-buildable for darwin/windows/linux amd64/arm64.
- Offline-first: no network I/O on startup. `update.check` is explicit.
- Fail closed: HTTPS only; per-hop redirect validation; strict URL/repo/asset
  validation; bounded response/body reads; streaming SHA256 verification; no
  install without re-verifying the staged file.
- Clients never contact GitHub and never supply URLs or filesystem paths to the
  daemon; clients only send RPC intents. All network/install code stays in the
  Go daemon.
- Same-user trust boundary: any same-user process that can authenticate to the
  local socket/pipe can invoke update RPCs. This is consistent with existing
  daemon IPC (0600 boot token; current-user socket/pipe DACL) and documented.

## 3. Package layout

New package `internal/update`:

| File | Responsibility |
|---|---|
| `types.go` | Exported JSON models (`Status`, `CheckResult`, `AssetInfo`, `ErrorInfo`, `DownloadStatus`, `StagedArtifact`, `InstallResult`), `Options`, constants/error codes |
| `semver.go` | Strict tag version parse/compare (`v?X.Y.Z[-pre][+build]`; current version parse also accepts package `~` prerelease; invalid current/release versions fail closed) |
| `validate.go` | Repo/asset-name/tag/path/URL validators, checksum parser, release-note sanitizer, digest comparison, `RepositoryFromEnv` |
| `github.go` | API fetch (`/releases/latest`, `/releases?per_page=30`), asset selection, checksum fetch, redirect-safe HTTP clients (ETag state lives on `Service`) |
| `service.go` | State machine, mutex/busy flags, per-download generation token, persistence, `Status/Check/StartDownload/Cancel/Install/Close`, `OnState` outside lock |
| `download.go` | Streaming download with size/encoding caps, stall watchdog, progress, context-aware SHA256 verify, `<asset>.<gen>.part` atomic staging and finalize cancellation checks |
| `install.go` | Common install validation, platform decision logic, POSIX single-quote hints, injectable opener (`Options.OpenFunc`; defaults to fixed platform openers) |
| `handoff_unix.go` / `handoff_windows.go` | Platform opener implementations (build-tagged; Windows uses `ShellExecuteW`; Unix uses fixed absolute openers detached via setsid) |
| `quarantine_darwin.go` / `quarantine_other.go` | Best-effort macOS quarantine xattr before DMG hand-off; no-op elsewhere |
| `paths.go` | Shared `DefaultCacheDir`, no-follow hash verification (`verifyFileHashCtx`), directory fsync helper |
| `paths_unix.go` / `paths_windows.go` | Platform no-follow regular-file open and cache dir ownership/mode/reparse checks |
| `*_test.go` | Unit/security/race/contract tests; HTTP via test transport rewriting validated GitHub URLs to `httptest` server |

Daemon wiring (`internal/cli/daemon.go`): construct one `update.Service` with
`CurrentVersion: Version`, validated repository override
`ONEAGENT_UPDATE_REPO` (dev/test override; invalid values fall back to
`DefaultRepository` with a diagnostic log line), `DataDir: paths.DataDir`,
`CacheDir: update.DefaultCacheDir(...)` (Windows unvirtualized path; see §7),
and `OnState` publishing `events.push` event `"update.state"`; register RPC
handlers; `defer svc.Close()`. Add `"update"` to `daemon.status.capabilities`.

Transport error constants (`internal/transport/ipc_server.go`):

- `ERR_UPDATE_CHECK_FAILED`
- `ERR_UPDATE_NO_ASSET`
- `ERR_UPDATE_NO_CHECKSUM`
- `ERR_UPDATE_NOT_CHECKED`
- `ERR_UPDATE_NOT_AVAILABLE`
- `ERR_UPDATE_DOWNLOAD_FAILED`
- `ERR_UPDATE_CHECKSUM_MISMATCH`
- `ERR_UPDATE_BUSY`
- `ERR_UPDATE_NOT_STAGED`
- `ERR_UPDATE_UNSUPPORTED`
- `ERR_UPDATE_INSTALL_FAILED`

Cancellation uses existing `ERR_CANCELLED` (no duplicate
`ERR_UPDATE_CANCELLED`). Error mapping (`mapUpdateError`):

| Service code | JSON-RPC code |
|---|---|
| `ERR_UPDATE_BUSY` | `CodeConflict` (-32009) |
| `ERR_UPDATE_NOT_CHECKED`, `NO_ASSET`, `NO_CHECKSUM`, `NOT_AVAILABLE`, `NOT_STAGED`, `CHECKSUM_MISMATCH`, `UNSUPPORTED` | `CodeInvalidRequest` (-32600) |
| `ERR_UPDATE_CHECK_FAILED`, `DOWNLOAD_FAILED`, `INSTALL_FAILED` | `CodeInternalError` (-32603) |
| `CANCELLED` | `CodeInternalError` with `ERR_CANCELLED` |

Success/error details are bounded, sanitized messages; raw URLs with queries
and API response bodies are never returned/logged.

## 4. Release source, versions, asset resolution

### GitHub API (per-hop validated)

- Default API base: `https://api.github.com/repos/realweng/oneagent` (raw bytes match
  `gh repo view --json nameWithOwner`, `git remote get-url origin`, and
  `build_packages.sh` `Source`; never
  env-configurable; only tests inject an HTTP transport rewriting the same
  validated URLs to a local test server).
- Stable channel: `GET /releases/latest`; `include_prerelease=true`:
  `GET /releases?per_page=30` (filter `draft==false`, choose highest valid
  semver tag). Headers: `Accept: application/vnd.github+json`,
  `X-GitHub-Api-Version: 2022-11-28`, `User-Agent: OneAgent/<current>`,
  `Accept-Encoding: identity`.
- API client: separate `http.Client{Timeout: 20s}` with `CheckRedirect`
  allowing only HTTPS `api.github.com` on default port 443, no userinfo, max
  10 requests per redirect chain (initial request + up to 9 redirects;
  `CheckRedirect` rejects when `len(via) >= 10`). Checksum client has the same
  20s total timeout but uses the asset redirect allowlist; download client uses
  the asset allowlist with no total timeout. API response body capped at 2 MiB
  measured on actual read bytes; reject non-identity `Content-Encoding`; status
  200 only (304 only with cache); HTTP 403/429 => bounded
  `ERR_UPDATE_CHECK_FAILED` "GitHub API rate limit or access denied"; HTTP 404
  => `ERR_UPDATE_CHECK_FAILED` "no published release found" (no network retry
  loop); errors redact URLs/queries.
- ETag cache is **stable-channel only**, keyed by `(repository, current_version)`:
  conditional requests and saved `etag` apply only to `/releases/latest`;
  `include_prerelease=true` checks never read or write the stable ETag; repo or
  current version change discards cache. On 304 reuse cached `Check` and refresh
  `checked_at`; if cache missing, fail check.
- Tag validation: optional `v`, `MAJOR.MINOR.PATCH`, optional `-pre` and
  `+build`; invalid tags ignored (list) / fail check (latest). Current version
  parse accepts the same strict SemVer grammar plus `v` and the Linux package
  convention that encodes the prerelease `-` as `~` (for example `0.2.0~rc.1`);
  release tags themselves never accept `~`. Current version parse failure fails
  closed with `ERR_UPDATE_CHECK_FAILED` (no update offered).
- `update_available = compare(latest, current) > 0` per SemVer 2.0 (numeric
  parts, prerelease ordering, numeric < alphanumeric, build ignored);
  `0.1.0-dev` is a prerelease of `0.1.0`, so `v0.1.0` is newer.
- Release `title` (<=512 bytes) and `notes` (<=16 KiB) are sanitized (strip ANSI escape/control/bidi
  characters, valid UTF-8; notes truncated 16 KiB). `html_url` is validated with
  `url.Parse`: scheme https, host `github.com`, no query/fragment, path.Clean
  equal to `/realweng/oneagent/releases/tag/<validated-tag>` (validated tag from
  the release); otherwise omitted. `browser_download_url` rejects query/fragment.

### Asset resolution (exact release artifact contract)

Asset names are matched exactly against release-expanded output of
`.github/workflows/release.yml` and `clients/linux/scripts/build_packages.sh`
(fixtures in tests must use real names, including a `~` prerelease version):

- Linux deb (`kind=deb`): `^<PACKAGE_NAME>_[0-9][A-Za-z0-9.+~]*-1_(amd64|arm64)\.deb$`
- Linux rpm (`kind=rpm`): `^<PACKAGE_NAME>-[0-9][A-Za-z0-9.+~]*-1\.(x86_64|aarch64)\.rpm$`
- Windows (`kind=msix`): `^OneAgent-[0-9][A-Za-z0-9.+~-]*-windows-(x64|arm64)\.msix$`
- macOS (`kind=dmg`): `^OneAgent-[0-9][A-Za-z0-9.+~-]*-macos-(arm64|x86_64)\.dmg$`

(If the RPM filename prefix differs in the actual script, the pattern is
derived from the same `PACKAGE_NAME` value and frozen by tests.) Linux format
selection: read `ONEAGENT_OS_RELEASE` or `/etc/os-release` (`ID`, `ID_LIKE`):
debian/ubuntu/linuxmint/pop -> deb; rhel/fedora/centos/rocky/almalinux/suse/
opensuse -> rpm; fallback `LookPath("dpkg")` -> deb, `LookPath("rpm")` -> rpm,
else deb. No AppImage selection in v1. Arch normalized (`amd64|x86_64` ->
amd64; `arm64|aarch64` -> arm64; unsupported -> `ERR_UPDATE_UNSUPPORTED`).

Expected artifact names are derived deterministically from the release tag
(version = tag without leading `v`; Linux deb/rpm replace every `-` in the
version with `~`, matching workflow `LINUX_VERSION`):
`OneAgent-<version>-windows-<x64|arm64>.msix`,
`OneAgent-<version>-macos-<arm64|x86_64>.dmg`,
`<PACKAGE_NAME>_<linuxVersion>-1_<amd64|arm64>.deb`,
`<PACKAGE_NAME>-<linuxVersion>-1.<x86_64|aarch64>.rpm` (both Linux prefixes
are the script's `PACKAGE_NAME` value, verified byte-for-byte by tests).
Selection requires an exact match for the derived filename and
also validates against the regexes above; zero matches fails closed.

Asset name validation shared by selection and state load: length <= 255,
`filepath.Base(name)==name`, regex `^[A-Za-z0-9][A-Za-z0-9._+~-]*$`, no leading/
trailing dot, no `..` substring anywhere, no reserved Windows device names
(`CON`, `PRN`, `AUX`, `NUL`, `COM1..9`, `LPT1..9` case-insensitive), no
control chars. Exactly one match required; zero or multiple ->
`ERR_UPDATE_NO_ASSET` (ambiguous fails closed).
Asset `size` must be >0 and <= 300 MiB. The browser_download_url must parse as
HTTPS `github.com` default port, no userinfo, no query/fragment, exact
path.Clean path `/realweng/oneagent/releases/download/<tag>/<assetName>`.

`SHA256SUMS.txt` release asset is required (`size` <= 256 KiB):
- Fetch with asset/checksum client; actual read cap 256 KiB; strict parser:
  CRLF tolerated, line max 4096 bytes, regex `^([0-9a-fA-F]{64}) [ *](.+)$`,
  strip leading `./`, reject duplicates after normalization, reject malformed
  lines/empty subject/slash/backslash/`..`/reserved names; look up exact asset
  name; compare decoded digest bytes. Duplicate/malformed/absent -> fail check
  or `asset_error` with `ERR_UPDATE_NO_CHECKSUM`.
- If release exists and is newer but asset selection or checksum entry fails
  (`NO_ASSET`/`NO_CHECKSUM`), `Check` still returns `update_available=true`
  without `asset` (`asset` omitted) and `asset_error` populated; network/API/parser failures
  fail the check with `ERR_UPDATE_CHECK_FAILED` while retaining the previous
  cached `check` (if any) and setting `error`.

## 5. HTTP validation and download safety

- Three separate clients:
  - **API client**: total timeout 20s; redirect per-hop allowlist `api.github.com`
    (JSON/ETag requests only).
  - **Checksum client**: total timeout 20s; redirect per-hop allowlist
    `github.com` / dot-boundary `*.githubusercontent.com` (used for
    `SHA256SUMS.txt` release asset).
  - **Download client**: `Transport` with `Dialer{Timeout:10s, KeepAlive:30s}`,
    `TLSHandshakeTimeout=10s`, `ResponseHeaderTimeout=20s`,
    `ExpectContinueTimeout=5s`, `DisableCompression=true`,
    no `Client.Timeout`; overall context deadline 10 minutes plus a
    60-second read-stall watchdog (timer reset on each successful body read
    cancels the request). `Cancel`/`Close` cancel the context; headers include
    `Accept-Encoding: identity`.
- `CheckRedirect` validates EVERY hop before it is sent: scheme exactly
  `https`, default port only, no userinfo, host exactly `api.github.com` for
  API or `github.com` / dot-boundary `*.githubusercontent.com` for asset and
  checksum downloads (reject `evilgithubusercontent.com`, `github.com.`, IP
  literals, non-443 ports), max 10 requests per redirect chain (initial
  request + up to 9 redirects; `CheckRedirect` rejects when `len(via) >= 10`).
  Initial URL validated by the same URL validator; only GitHub API
  `browser_download_url` is used (never `url`). Validation uses `net/url`, not
  string prefix checks. Checksum requests use the checksum client/allowlist,
  never the API client.
- Download: reject `Content-Encoding` other than identity/empty; enforce size
  cap on actual read bytes (`io.LimitReader(max+1)`), reject `Content-Length` >
  max, verify actual bytes == declared asset size (if >0) and == Content-Length
  when present; chunked oversize rejected. Stream to unique temp path
  `<asset>.<generation>.part` in `updates/<strict-tag>/` opened with
  `O_CREATE|O_EXCL|O_WRONLY` mode 0600 (no following symlink); compute SHA256
  while streaming; progress updated <= every 100 ms under mutex; `OnState`
  emitted throttled (~100 ms) and at terminal transitions, always outside
  lock.
- On completion: `Sync`, `Close`, constant-time digest compare with expected
  bytes from `SHA256SUMS.txt`; verify staged file via fd/no-follow with a
  context-aware hash (`verifyFileHashCtx` checks `ctx` between chunks); on
  success `Chmod(0644)`, `Rename` into final path, fsync parent directory
  (Unix), and persist `StagedArtifact{Verified:true}`. Cancel is checked after
  the copy, after verify, and after `Chmod`; Close is also checked before
  rename; after rename + sync the context/closed state is checked again, and
  `finishDownload` re-checks the context under the lock before committing
  `ready` (Cancel signals the per-download cancellation while holding that
  same lock). A cancel/Close that lands during finalize removes the temp/final
  artifact and finishes via the canceled path (never `ready`); a closed
  service removes the final artifact on success. Only HTTP 200 is accepted for
  the final download response
  (`206`/partial is rejected). On checksum mismatch: remove temp, invalidate
  ETag/cached check so next check refreshes (mitigates release asset
  clobber/replacement), set `ERR_UPDATE_CHECKSUM_MISMATCH`.
- Cancel: in non-download states is a no-op returning the current status;
  during downloading it sets per-download cancel and waits for the goroutine
  to finish (join) before returning terminal status; temp removed; state
  returns to `ready` if a previously verified staged artifact exists, else
  `idle`; `download.state="canceled"`.

## 6. State machine, concurrency, persistence

States: `idle`, `checking`, `downloading`, `ready` (only when a verified
staged artifact exists), `installing`, `error`.

Allowed transitions / busy rules (all guarded by mutex; deep-copied statuses):

- `idle`/`ready`/`error`: `check` allowed (clears `error`; retains old `check`
  until new result); `download` allowed iff cached check has
  `update_available`, `asset`, and an internal download URL from the same
  generation/persistence (otherwise `ERR_UPDATE_NOT_CHECKED` /
  `ERR_UPDATE_NOT_AVAILABLE` / `ERR_UPDATE_NO_ASSET`); `install` allowed iff verified staged artifact
  exists.
- `checking`: `check`/`download`/`install` -> `ERR_UPDATE_BUSY`; `status`
  allowed; no cancel (short bounded context).
- `downloading`: `check`/`download`/`install` -> `ERR_UPDATE_BUSY`; `cancel`
  allowed and joins goroutine; `status` allowed.
- `installing`: all check/download/cancel/install -> `ERR_UPDATE_BUSY`
  (including second install); `status` allowed; set `installing` flag before
  releasing lock and clear after hand-off.
- `error`: same as idle for allowed actions; `error` cleared on next
  successful action (or check start); `download.state` failed/canceled
  retained until next action.
- Each download has a monotonically increasing generation token and unique
  temp filename; stale goroutine completions are ignored if generation no
  longer current. `Close` marks closed, cancels, and waits for all goroutines;
  no state/disk writes after Close returns. `OnState` callbacks run outside
  locks (re-entrant `Status` safe), but must not synchronously call blocking
  Service methods (`Cancel`/`Close`/`Check`/`StartDownload`/`Install`);
  schedule those asynchronously. `status.download` state is authoritative
  for progress; top-level `error` is authoritative for failures. A concurrent
  second `Close` returns immediately; the daemon owns a single deferred
  `Close` in normal use.
- Failed `check` retains previous cached `check` and sets `error`; successful
  `check` clears `error`, stores new check, updates ETag ONLY for
  `include_prerelease=false` (prerelease checks never read/write the stable
  ETag), clears `staged` metadata if `staged.tag != check.latest_tag` OR
  `staged.version != check.latest_version` OR the new check has no valid
  `asset` OR any of staged `name`/`sha256`/`size`/`kind` differs from the new
  `asset` (same-tag asset replacement clears stale ready state), and sets
  state `ready` iff staged exists else `idle`. `Install` also fails closed with
  `ERR_UPDATE_NO_ASSET` if `check` or `check.asset` is missing. Only HTTP 200
  is accepted for the final download response (`206`/partial is rejected).

Persistence (`<CacheDir>/state.json`, mode 0600; dirs 0700):

- `CacheDir` resolution: Unix `<DataDir>/updates`; Windows
  `%USERPROFILE%\.oneagent\updates` (unvirtualized user-profile path so MSIX
  hand-off sees real files; mirrors the daemon adapter dir convention), unless
  `ONEAGENT_DATA_DIR` is set, in which case Windows uses `<DataDir>/updates`
  like Unix so tests/dev overrides never touch the real profile cache. Tests
  also inject temp `CacheDir`.
- Schema v1: `{schema_version, repository, current_version, etag, check,
  asset_url, staged, last_install}`. Max state file 2 MiB; atomic temp+rename
  (fsync file; best-effort fsync parent). Corrupted/unknown-schema/truncated
  state is ignored, logged with error code only, and reset to idle (and
  persisted cleanly if possible). No network on load. A saved `etag` is
  discarded on load because schema v1 does not record which check/channel it
  belongs to; the next successful stable check rebuilds the ETag cache.
- Load validation: repository/current version match required; check fields
  type/regex validated; `asset_error.code` must be `ERR_UPDATE_NO_ASSET` or
  `ERR_UPDATE_NO_CHECKSUM` and `asset_error.message` must be <=1024 bytes and
  already sanitized (no control/ANSI/bidi characters); asset kind re-derived
  from asset name and must equal; SHA256 must be 64 lowercase hex; `asset_url`
  validated against release download URL pattern; staged `tag` must parse via strict SemVer `ParseTag` and satisfy
  `^v?[0-9][0-9A-Za-z.+~-]*$` with no `..`/trailing dot/reserved, `name` validated, `kind`
  derived, `verified` must be true, `sha256` must match `check.asset.sha256`,
  `path` must equal recomputed `<CacheDir>/<tag>/<name>` and be contained under
  `CacheDir`; `Lstat` path must be regular non-symlink with matching size. Any
  mismatch drops staged metadata. On Unix cache dirs must be euid-owned, not
  symlinks, mode `&077==0`; unsafe pre-existing dirs are rejected (firm rule).
  On Windows files are opened with `FILE_FLAG_OPEN_REPARSE_POINT` and any
  reparse point is rejected, not just symlink-mode Lstat.
- Cache hygiene: best-effort remove stale `.part` and old tag directories
  (never current staged/tag, and never `last_install.artifact_path` until the
  next install/version change so a displayed manual command hint stays valid);
  no automatic download without user action.
  Insufficient free disk space (Unix `Statfs` preflight where available)
  returns `ERR_UPDATE_DOWNLOAD_FAILED` before writing.

## 7. Install / hand-off behavior

`Install` requires `staged` and re-verifies it via a no-follow file descriptor:
`Lstat` regular non-symlink, size match, SHA256 match against
`check.asset.sha256` (not only self-stored hash), open via `O_NOFOLLOW` on
Unix; mismatch clears staged/removes corrupt file and returns
`ERR_UPDATE_CHECKSUM_MISMATCH`. No check/download/cancel during installing.
Result schema (`InstallResult`, omitempty optional fields):

- `status`: `installed` | `installer_launched` | `staged`
- `manual_install_required` bool, `restart_required` bool
- `artifact_path`, `version`, `command_hint` (omitempty), `message`
  (omitempty, English stable; clients localize by status/flags)

Platform rules:

- **Linux deb/rpm**: never invokes `sudo`, package manager, or PATH-resolved
  programs. Try fixed absolute `/usr/bin/xdg-open <artifact>` detached (setsid,
  stdio to `/dev/null`); if started -> `status="installer_launched"`,
  `manual_install_required=true`, `restart_required=false`, `artifact_path`,
  `command_hint` POSIX single-quoted (`'` -> `'\''`) e.g.
  `sudo apt install '<path>'` (deb) or `sudo dnf install '<path>'` (rpm;
  deterministic single hint). If xdg-open absent/fails -> `status="staged"`,
  same forced manual result + command_hint; never error for missing opener.
- **macOS DMG**: best-effort set quarantine xattr on staged DMG before hand-off
  (if supported); run fixed `/usr/bin/open <artifact>` detached; success ->
  `status="installer_launched"`, `manual_install_required=true`,
  `restart_required=false`, message "drag OneAgent to Applications and
  restart"; start failure -> `ERR_UPDATE_INSTALL_FAILED`.
- **Windows MSIX**: launch via `ShellExecuteW` (`shell32.dll`, `open` verb,
  `SW_SHOWNORMAL`, no `cmd.exe`/shell interpolation; path with
  `& % ! ^ " '` is safe). Success -> `status="installer_launched"`,
  `manual_install_required=true`, `restart_required=false`, message notes
  App Installer prompts and that unsigned/untrusted MSIX may be rejected;
  failure -> `ERR_UPDATE_INSTALL_FAILED`. MSIX upgrade may terminate package
  processes: state persisted `last_install` before/after launch as feasible;
  clients treat disconnect as expected and reconnect, then show `status`/
  `last_install`. `build_windows.ps1` derives the MSIX `Identity Version` from
  `-Version`'s numeric `X.Y.Z` core as `X.Y.Z.0` (components must be 0..65535;
  prerelease/build suffixes are stripped from the package identity) and names
  the packed file `OneAgent.Windows_<X.Y.Z.0>_<Platform>.msix`; release workflow
  publishes it as `OneAgent-<version>-windows-<arch>.msix`. Prerelease and
  stable releases sharing the same numeric core therefore share the same MSIX
  identity version (stable hand-off target; rc→stable reinstall may require
  removing the prerelease package).
- After successful hand-off, clear `staged` metadata (artifact file remains in
  cache for manual command use until stale-cache cleanup), state -> `idle`,
  persist `last_install`. On hand-off failure, staged remains for retry and
  state -> `error` with error code.

## 8. RPC contract and JSON schema (exact)

All methods exist only on the authenticated local daemon connection. Optional
fields are omitted when empty (`omitempty`), never `null` except where noted
(none). Byte sizes/counters are JSON int64; `percent` is int 0–100; timestamps
are RFC3339 UTC strings; booleans are booleans.

| Method | Params | Result |
|---|---|---|
| `update.status` | `{}` | `Status` |
| `update.check` | `{}` or `{"include_prerelease": false}` | `CheckResult` (also stored in `Status.check`) |
| `update.download` | `{}` | `Status` immediately (async; `state="downloading"` on success; preconditions checked synchronously) |
| `update.cancel` | `{}` | `Status` after download goroutine joined |
| `update.install` | `{}` | `InstallResult` |

Golden contract fixtures are frozen by a Go test (`testdata/contract_*.json`)
and mirrored by Swift XCTest decoding the same JSON fields.


### Field presence rules (frozen contract)

Optional fields use Go `omitempty` and are absent (never `null`) when empty.
Swift properties for optional fields are `Optional`; C# treats missing as null/0.

| Struct | Field | JSON type | Presence |
|---|---|---|---|
| Status | `current_version`, `platform`, `arch`, `repository`, `state` | string | required |
| Status | `check` | CheckResult | optional (omitted) |
| Status | `download`, `staged`, `last_install`, `error` | object | optional (omitted) |
| CheckResult | `update_available`, `prerelease`, `checksum_verified`, `publisher_verified` | bool | required |
| CheckResult | `current_version`, `latest_version`, `latest_tag`, `checked_at` | string | required |
| CheckResult | `title`, `notes`, `published_at`, `release_url` | string | optional (omitted) |
| CheckResult | `asset` | AssetInfo | optional (present iff checksum+asset resolved) |
| CheckResult | `asset_error` | ErrorInfo | optional (present iff asset/checksum selection failed) |
| AssetInfo | `name`, `sha256`, `kind` | string | required |
| AssetInfo | `size` | int64 | required |
| ErrorInfo | `code`, `message` | string | required |
| DownloadStatus | `version`, `asset_name`, `state` | string | optional (present while download exists) |
| DownloadStatus | `bytes_downloaded`, `total_bytes`, `percent` | int64/int64/int | required (present when download object exists) |
| StagedArtifact | `version`, `tag`, `name`, `path`, `sha256`, `kind` | string | required |
| StagedArtifact | `size` | int64 | required |
| StagedArtifact | `verified` | bool | required (true) |
| InstallResult | `status`, `artifact_path`, `version` | string | required |
| InstallResult | `manual_install_required`, `restart_required` | bool | required |
| InstallResult | `command_hint`, `message` | string | optional (omitted) |

Golden fixtures freeze: idle Status with none of `check/download/staged/last_install/error`;
CheckResult with `asset_error` and no `asset`; full ready Status; InstallResult
with and without `command_hint`. Contract tests must not include `null` values.

### Status

```json
{
  "current_version": "0.1.0",
  "platform": "darwin",
  "arch": "arm64",
  "repository": "realweng/oneagent",
  "state": "idle",
  "check": { "...": "CheckResult" },
  "download": { "...": "DownloadStatus" },
  "staged": { "...": "StagedArtifact" },
  "last_install": { "...": "InstallResult" },
  "error": { "code": "ERR_UPDATE_CHECK_FAILED", "message": "..." }
}
```

Field names: `current_version`, `platform`, `arch`, `repository`, `state`,
`check`, `download`, `staged`, `last_install`, `error`. `platform` is
`darwin|windows|linux`; `arch` normalized `amd64|arm64`; `state` is
`idle|checking|downloading|ready|installing|error`.

### CheckResult

```json
{
  "update_available": true,
  "current_version": "0.1.0",
  "latest_version": "0.2.0",
  "latest_tag": "v0.2.0",
  "title": "OneAgent 0.2.0",
  "notes": "sanitized release notes (<=16 KiB)",
  "published_at": "2027-01-01T00:00:00Z",
  "release_url": "https://github.com/realweng/oneagent/releases/tag/v0.2.0",
  "prerelease": false,
  "asset": {
    "name": "OneAgent-0.2.0-macos-arm64.dmg",
    "size": 123456,
    "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
    "kind": "dmg"
  },
  "checksum_verified": true,
  "publisher_verified": false,
  "checked_at": "2027-01-01T00:00:00Z"
}
```

Field names: `update_available` bool; `current_version`, `latest_version`
(without leading v), `latest_tag`, `title`, `notes`, `published_at`,
`release_url`, `prerelease`; `asset` (`AssetInfo`), `asset_error`
(`ErrorInfo`); `checksum_verified` bool (true only when expected digest was
resolved from a validated `SHA256SUMS.txt`); `publisher_verified` bool (false
in v1; reserved for future signature verification); `checked_at` RFC3339.
`AssetInfo`: `name` string, `size` int64, `sha256` 64 lowercase hex string,
`kind` `deb|rpm|msix|dmg`. `ErrorInfo`: `code`, `message` strings.

### DownloadStatus

```json
{
  "version": "0.2.0",
  "asset_name": "OneAgent-0.2.0-macos-arm64.dmg",
  "bytes_downloaded": 0,
  "total_bytes": 123456,
  "percent": 0,
  "state": "downloading"
}
```

`state`: `downloading|verifying|ready|failed|canceled`.

### StagedArtifact

```json
{
  "version": "0.2.0",
  "tag": "v0.2.0",
  "name": "OneAgent-0.2.0-macos-arm64.dmg",
  "path": "/absolute/cache/path",
  "size": 123456,
  "sha256": "0123...cdef",
  "kind": "dmg",
  "verified": true
}
```

### InstallResult

```json
{
  "status": "installer_launched",
  "manual_install_required": true,
  "restart_required": false,
  "artifact_path": "/absolute/cache/path",
  "version": "0.2.0",
  "command_hint": "sudo apt install '/absolute/cache/path'",
  "message": "..."
}
```

`status`: `installed|installer_launched|staged` (in v1 `installed` is reserved
for future self-updating formats; OS hand-offs use `installer_launched` or
`staged`).

### Event push

`events.push` event `"update.state"` with `data = Status` (sanitized, same
schema) is emitted throttled outside locks. `thread_id` is empty; it reaches
connections subscribed with an empty `thread_id` filter (all current clients
subscribe unfiltered; keep this). Push queue drops events for slow consumers,
so **client polling of `update.status` is authoritative**; neither clients nor
daemon depend on push delivery for correctness.

## 9. Client UI (minimal, shared contract)

Common behavior: Settings section shows current version + state/error; Buttons
Check (`update.check {}`), Download (`update.download {}` when
`update_available` and `asset` present, hidden/disabled otherwise), Cancel
(`update.cancel` while downloading), Install/Open Installer
(`update.install {}` when `staged.verified`). Poll `update.status` while
`state` is `downloading` (500–1000 ms) and refresh on Settings open/after
RPCs. All clients store `error.code` and localize at render time (language
switches retranslate); show localized `error.<code>` if present, fallback to
daemon message. Show `publisher_verified=false` notice and asset_error. No
client-side HTTP calls, no URL/path inputs, no HTML rendering of notes (plain
wrapped text; client may display sanitized text up to 16 KiB or truncate
visually). Android? no; keep existing settings layout only.

- **macOS** (`WorkbenchStore.swift`, `WorkbenchView.swift` SettingsSheet,
  `OneAgentCore`): add public `Codable, Equatable, Sendable` update models with
  explicit `CodingKeys` (new `UpdateModels.swift` in OneAgentCore); RPC via
  `UDSIPCClient.call(method:params:as:)`; `@Observable` fields + poll `Task`
  canceled on sheet close; hook `reloadSettingsState()`; add `Section` in
  `SettingsSheet`; add all new keys to BOTH
  `Sources/OneAgentCore/Resources/en.lproj/Localizable.strings` and
  `zh-Hans.lproj/Localizable.strings` (including `error.ERR_UPDATE_*` keys so
  `OneAgentL10n.formatDaemonError` resolves them); if offering release URL open
  action, validate `https://github.com/realweng/oneagent/` before
  `NSWorkspace.open`; XCTest decoding the contract fixture(s) in
  `Tests/OneAgentCoreTests/`.
- **Windows** (`MainWindow.xaml`, `MainWindow.xaml.cs`, new
  `Models/UpdateModels.cs` or explicit JSON helpers): update card inline in
  `SettingsPanelGeneral` using only `Border`/`StackPanel`/`TextBlock`/`Button`
  (+ optional `ToggleSwitch`), `x:Uid` on static TextBlock/Button elements;
  dynamic text set via `x:Name` in code; wire with `RegisterXamlLocalizers` /
  `LocalizeText` / `LocalizeButton`; no `ContentDialog`/`InfoBar`/
  `HyperlinkButton` in `MainWindow.xaml` (static_check restriction). RPC via
  `NamedPipeIpcClient.CallAsync`; handle `IpcCallException.Error.ErrorCode`;
  poll using `DispatcherTimer` only while downloading; add automation IDs; add
  all new keys (including update error keys) to both
  `Strings/en-US/Resources.resw` and `zh-CN/Resources.resw`; `static_check.py`
  must pass. Refresh on `SetSettingsPage("general")`.
- **Linux** (`SettingsSheet.qml`, `AppController.h/.cpp`, both
  `translations/oneagent_*.ts`): add `Q_PROPERTY(QVariantMap updateStatus ...)`,
  `Q_PROPERTY(bool updateBusy ...)` (or derive), `Q_INVOKABLE` refresh/check/
  download/cancel/install, `QTimer` poll while downloading; `Q_EMIT` signals
  (no `emit`/`signals:`); add a `SettingsCard` in `SettingsSheet.qml` General
  using existing `Icon` names (`refresh`, `check`, `info`, `link` etc. — see
  `Icon.qml`), existing `ActionButton`; no new QML files needed (if added, list
  in `CMakeLists.txt` `qt_add_resources`); add every new QML `qsTr()` to
  context `SettingsSheet` and every new C++ `tr()` literal to context
  `AppController` in both `.ts` files; en_US must equal source exactly; no
  stale/duplicate/unfinished entries; `static_check.py` must pass; handle
  `languageChanged` for error-code localization.

## 10. Observability and privacy

- `internal/diag` zero-overhead tracing: record operation outcomes with
  error_code only (`update check/download/install`); never log full URLs,
  query strings, API bodies, checksum file contents, or file paths containing
  user environment beyond basename/kind when debug disabled (no file overhead
  when disabled).
- `state.json` holds only public release metadata, staged path/hash, last
  install result; no tokens/cookies/credentials. File mode 0600, cache dirs
  0700; logs never include tokens.

## 11. Testing plan (expanded per review)

Go (`go test -race ./internal/update/... ./internal/cli/... ./internal/transport/...`):

- Semver table: valid/invalid tags, prerelease ordering, build metadata,
  `dev` suffix, invalid current version fails closed.
- Asset selection fixture table: real workflow/build_packages filenames for
  deb/rpm/msix/dmg, amd64/arm64 (x64/x86_64/aarch64), `~` prerelease, missing,
  ambiguous multiple matches fails, wrong arch, spoof/path-traversal/enclosed
  slash, reserved Windows names, >255 length.
- URL/repo validation: owner/repo regex, html_url spoofs, initial asset URL
  path prefix/query/userinfo/port/IP; redirect matrix with hit counters proving
  disallowed hosts never contacted (`http://`, `127.0.0.1`, `169.254.169.254`,
  `evilgithubusercontent.com`, `github.com.evil`, `github.com@evil`, port 8443,
  >10 hops, API/asset allowlist crossover).
- Checksum parser: malformed, truncated/overlong line, CRLF, `./` duplicate,
  uppercase hex, missing asset, >256 KiB chunked; API/checksum response caps.
- Service + `httptest` via validated-URL transport: stable/prerelease check,
  ETag 304, cache key separation (repo/current version/channel), update
  available/up-to-date, asset_error cases, failed check retains cache, error
  clears, state transitions and busy matrix.
- Download: success atomic verify/progress/mode; lying Content-Length; chunked
  oversize; `Content-Encoding: gzip` rejected; stall timeout; cancel at phases;
  cancel→immediate new download generation isolation; idempotent re-stage;
  checksum mismatch removes temp and invalidates cache; disk full/IO errors;
  no stale temp reuse.
- Concurrency `-race`: concurrent check/download/install, double install,
  check/download/cancel during installing busy, Close mid-download joins,
  OnState re-entrant calling Status, stale generation cannot overwrite state.
- Persistence/security: malformed/future/oversize state.json reset; tampered
  path/kind/url/hash/tag; symlink matrix for `updates`, `<tag>`, `.part`,
  final artifact, state.json; ownership/mode checks; staged file swapped
  between download and install rejected; startup performs zero network
  requests (transport failing test).
- Install: Linux deb/rpm decision logic with injected `Options.OpenFunc`
  (success/failure), fixed `/usr/bin/xdg-open` opener path not PATH-controlled,
  POSIX single-quote hints with `$()`, backticks, quotes; macOS open
  success/failure via `Options.OpenFunc` and quarantine best-effort; Windows
  ShellExecute path compile-checked (`GOOS=windows go build ./...`) and
  decision logic tests with injected opener/path containing `&%!"'`; staged
  hash mismatch rejected before hand-off.
- Contract golden JSON: Go test marshals/unmarshals fixtures and freezes
  field names; Swift XCTest decodes fixture; Linux/Windows static checks
  validate localization keys/parity.

Client validation:

- `go vet ./...`, `go test ./...` (and `-race` for update/transport/cli as
  feasible); cross-compile updates for windows/linux/darwin amd64/arm64.
- macOS: `swift build`, `make macos-test` (new UpdateModels XCTest),
  `build_dmg.sh --ad-hoc --arch arm64 --version 0.1.0` smoke.
- Linux: `python3 clients/linux/scripts/static_check.py`; clean Qt 6.8.2 +
  QTermWidget rebuild and Xvfb update-card smoke in the devbox container
  (`debian:trixie-slim`) in addition to the earlier Ubuntu 20.04 package/install
  validation. Verified English Settings update card idle → checking → localized
  error with the latest Go daemon; the round 3 rebuild (version `0.2.0-rc.1`)
  and Xvfb smoke again showed the online daemon and preserved the localized
  check error across the follow-up status refresh.
- Windows: `python3 clients/windows/scripts/static_check.py`; full
  `build_windows.ps1` WinUI 3 publish + unsigned MSIX pack, Go Windows tests,
  and unpackaged client+daemon runtime update-card smoke were actually run on a
  Windows 11 devbox (VS 2026 Enterprise + Windows SDK 10.0.26100 + .NET 8).
  Chinese Settings update card idle → checking → localized error was verified
  from real screenshots and diagnostics (`auth.hello`, RPCs, `update.state`
  event published). Round 3 rebuilt from the final tree: `-Version 0.2.0-rc.1`
  produced `OneAgent.Windows_0.2.0.0_x64.msix` (35.11 MiB, staged
  `Identity Version="0.2.0.0"`, `x64`) while the default build still produced
  `0.1.0.0`; Go Windows tests (`internal/transport`, `internal/update`,
  `internal/cli`) passed; an 89-case Go 1.26/C# `CleanWindowsPath`/
  `JoinWindowsPath`/pipe-hash parity harness passed on Windows; and the
  unpackaged smoke with a non-canonical mixed-slash/dot `ONEAGENT_DATA_DIR`
  override connected on the expected test pipe and kept the localized check
  error visible after the follow-up status refresh. Caveats: signed MSIX
  install, Windows Hello prompt, ConPTY interaction, tray menu, and Mica theme
  switching remain for interactive/CI coverage; Windows ARM64 build and GitHub
  Actions runners were not executed locally.

## 12. Rollout and documentation

- Update `docs/designs/oneagent-architecture.md` error-code/capability list,
  `docs/release/packaging.md` (remove `--clobber` behavior; document update
  module trust model/unsigned artifacts), `README.md` feature/release notes,
  and client READMEs/static checks.
- Release workflow: remove `--clobber`; if a GitHub Release already exists
  for the tag, fail closed and tell the user to publish a new tag/version.
  Document tag protection and optional future signing.

## 13. Review round 1 resolution map

| Finding | Resolution in v2 |
|---|---|
| Architecture #1 / Clients #2: Linux asset names | Exact deb/rpm regexes derived from build_packages/workflow, `~` prerelease fixture tests |
| Architecture #2: Windows MSIX virtualization | Windows cache root `%USERPROFILE%\.oneagent\updates`; MSIX upgrade disconnect treated expected |
| Architecture #3 / Security #6: HTTP timeouts | Three clients: API (20s/api.github.com), checksum (20s/github+githubusercontent), download (no Client.Timeout, header/stall watchdog, context cancel, caps/encoding) |
| Architecture #4 / Security #5: state/cancel races | Transition table, busy flags incl. installing, generation token, join on cancel/Close, OnState outside lock |
| Architecture #5 / Clients #3: AppImage dead path | AppImage update removed from v1; Linux deb/rpm hand-off only |
| Architecture #6 / Security #4: state/path/symlink | Strict tag/name/sha/kind/path validation on load, recomputed containment, Lstat/no-follow/ownership, fd re-verify on install, fsync |
| Security #1: redirect/URL per-hop | Per-hop CheckRedirect with separate allowlists, strict URL/repo validation, tests with hit counters |
| Security #2: checksum authenticity | Explicit accepted risk + checksum-only label `publisher_verified=false`, remove `--clobber`, immutable releases, future signature extension point |
| Security #3: shell interpolation | Windows ShellExecuteW; fixed `/usr/bin/open`, `/usr/bin/xdg-open`; POSIX single-quote hints |
| Security #6: bounds/parser/stall | Identity encoding, actual-byte caps, strict checksum parser, stall watchdog, digest bytes compare |
| Clients #1: JSON schema | Full snake_case literal schemas + golden fixtures + Swift XCTest |
| Clients #4/#5: static-check constraints | Explicit Windows XAML tag/l10n wiring and Linux TS context/rules |
| Clients #6: macOS l10n | `Localizable.strings` both languages incl. `error.ERR_UPDATE_*` |
| Non-blocking | cache keying, error mapping table, invalid current version fail-closed, repo concrete, push caveat, InstallResult shape, rate-limit message, corrupted state reset, cache hygiene, CLI mention removed, `ERR_CANCELLED` reused, UI stable channel note, release notes sanitize, ETag invalidation on mismatch |

## 14. Review round 3 resolution map

| Finding | Resolution in v3 |
|---|---|
| Architecture F1: cancel/Close ignored during download finalize | Context/closed checks after copy, verify, Chmod; Close before rename; context/closed check after rename + sync; `finishDownload` re-checks context under lock while `Cancel` signals under the same lock; `verifyFileHashCtx` polls ctx; cancel/Close during verify or after rename removes artifact and finishes canceled (tests in `round3_fixes_test.go`) |
| Architecture F2 / Security F4: Windows cache dir ignored `ONEAGENT_DATA_DIR` | `DefaultCacheDir` uses `<DataDir>/updates` when `ONEAGENT_DATA_DIR` is set; Windows profile default stays unvirtualized; override/none tests added |
| Architecture F3 / Clients F1: static MSIX Identity Version `0.1.0.0` | `build_windows.ps1` derives `X.Y.Z.0` from `-Version`, rewrites staged `Identity Version`, names MSIX accordingly; workflow wildcard continues to stage release-named MSIX |
| Architecture F4 / Security F1 / Clients F3: non-canonical Windows override pipe hash | C# `JoinWindowsPath`/`CleanWindowsPath` mirror Go 1.26 Windows `filepath.Join`/`filepath.Clean` (incl. `/`, `.`, `..`, drive/UNC/device volume), `ToPipeName` includes `:`, `hasOverride = !string.IsNullOrEmpty`; Go Windows vectors `ba4c7b9e`/`34421701` pinned and 89-case Go/C# clean/join/pipe parity run on winbox |
| Security F2: stale staged same-tag digest change | Successful `check` clears staged unless tag/version/name/sha256/size/kind all match new asset and best-effort removes the superseded regular artifact inside the cache; test covers changed digest, removed old file + `Install` fails closed with `ERR_UPDATE_NOT_STAGED` |
| Security F3: persisted `asset_error.message` unsanitized / QML error Text markup | Persisted check validates allowed code and exact sanitized message; Linux QML update notice/asset/error texts use `Text.PlainText` |
| Clients F2: local error latching across clients | Refresh/poll failures no longer set action errors; authoritative clean status clears local action error; action callbacks ignore errors when disconnected; Linux disconnect emits `updateStatusChanged`; action-failure follow-up status preserves local error |
| Architecture F5/F6/F7/F8: docs, fixtures, hygiene | `~` current-version parse documented; fixtures carry real install messages; file table/redirect wording/`..` rule/MSIX identity documented; `RepositoryFromEnv` wired with valid flag; dead AppImage token removed; concurrent second `Close` documented |

## 15. Review round 4 resolution map

| Finding | Resolution |
|---|---|
| Clients Minor 1: Windows C# `CleanWindowsPath` backtracking index | `..` backtrack loop now checks the character at the lazy-buffer write index (`Index(b.Length)` after `Back()`), matching Go 1.26 `filepathlite.Clean`; `ToPipeName` hashes the trimmed endpoint directly. Windows static check and parity re-verification on the target Windows host remain part of platform validation. |
| Clients Minor 2: error priority / refresh latching | All three clients show a local update action error before `status.error` (Windows/macOS/Linux aligned). Passive refresh on Settings open / reconnect no longer records status-refresh failures as action errors (Windows call sites pass `recordError: false`; macOS `refreshUpdateStatus` passes `recordError: false`). |
| Clients Note 3: in-flight poll/fetch clearing a fresh action error | Added an action-error generation/version counter per client (macOS `updateActionErrorGeneration`, Windows `_updateActionErrorVersion`, Linux `m_updateActionErrorGeneration`); a status response clears the local action error only if no newer error was recorded while the request was in flight. |
| Clients Note 4: `ConvertTo-MsixVersion` rejecting non-X.Y.Z with `-NoMsix`/`-SkipApp` | MSIX version derivation moved after the `-NoMsix` early exit so it only runs when an MSIX is actually packed; `.PARAMETER Version` documentation updated. |
| Clients Note 5: Linux QML `installNotice` markup | Install-notice `Text` now uses `textFormat: Text.PlainText`. |
| Clients Note 6: macOS stale update status after disconnect | `handleEventStreamTerminated` clears `updateStatus`, cached check/install results, and local notice/error state so Settings shows the offline notice instead of data from the previous connection. |

Round 4 local verification (2027-01-01, macOS host, Go 1.27.0): `gofmt -l`
(clean), `go vet ./...`, `go test ./...`, `go test -race -count=1
./internal/update/... ./internal/cli/... ./internal/transport/...
./internal/platform/...`, cross-compiles for darwin/windows/linux
amd64/arm64 with `CGO_ENABLED=0` (stripped daemons 11-12 MiB, all below
18 MiB), `python3 clients/windows/scripts/static_check.py`,
`python3 clients/linux/scripts/static_check.py`, and `swift build` +
`swift test` (24 tests) passed.
