# OneAgent Release Packaging & GitHub Actions

This document describes how OneAgent builds and publishes release artifacts for
Windows, macOS, and Linux (x86_64/amd64 and ARM64/aarch64) from GitHub Actions.

## Release artifacts

Each release publishes the following files, together with `SHA256SUMS.txt`:

| Platform | Architecture | Artifact |
|---|---|---|
| Linux | amd64 | `oneagent_<version>-1_amd64.deb`, `oneagent-<version>-1.x86_64.rpm` |
| Linux | arm64 | `oneagent_<version>-1_arm64.deb`, `oneagent-<version>-1.aarch64.rpm` |
| Windows | x64 | `OneAgent-<version>-windows-x64.msix` |
| Windows | arm64 | `OneAgent-<version>-windows-arm64.msix` |
| macOS | arm64 | `OneAgent-<version>-macos-arm64.dmg` |
| macOS | x86_64 | `OneAgent-<version>-macos-x86_64.dmg` |

Linux package versions replace `-` in pre-release tag versions with `~` so the
packages sort correctly with Debian/RPM tools (for example tag `v0.2.0-rc1`
produces Linux packages version `0.2.0~rc1`).

## Triggering the workflow

Workflow file: [`.github/workflows/release.yml`](../.github/workflows/release.yml)

### Tag push (normal release)

```bash
git tag v0.2.0
git push origin v0.2.0
```

The tag must match `v<major>.<minor>.<patch>` optionally followed by a
pre-release/build suffix (`-rc1`, `+build.1`). The `prepare` job validates the
tag and derives the release version; all platform jobs check out that exact tag.

### Manual runs

Use **Actions → Release → Run workflow** and supply an existing tag. Leave
`publish` enabled to create the GitHub Release when it does not exist yet, or
disable it for a dry-run that only uploads workflow artifacts. A manual run
never invents a tag; create and push the tag first. Publishing fails closed if
a GitHub Release for the tag already exists (see below).

### Queueing and concurrency

Each release uses a concurrency group keyed by the release tag with
`cancel-in-progress: false`. A newer push for the same tag queues behind the
running build instead of cancelling it. Build jobs use `fail-fast: false`, so a
failure on one platform does not cancel the other five builds.

### Permissions and release publishing

The workflow uses the built-in `GITHUB_TOKEN` with default `contents: read`
permissions and `contents: write` scoped only to the `release` job; it does not
require repository secrets. The `release` job runs only when `prepare`,
`linux`, `windows`, and `macos` all succeed. It downloads all artifacts,
generates and verifies `SHA256SUMS.txt`, then creates the GitHub Release.

The release job never uses `--clobber` and never uploads over an existing
Release. If `gh release view "$TAG"` finds a Release for the tag, the job fails
closed and instructs the maintainer to publish a new version tag. Published
releases are immutable so every client can trust the asset kept under a tag
alongside `SHA256SUMS.txt`.

Rollback is forward-only: fix the issue, bump the version, and push a new tag.
Do not delete, move, or reuse a published tag, and do not replace release
assets in place. A build failure before the Release exists can be retried by
re-running the workflow for the same tag. Never work around a fail-closed
publishing error by deleting or editing an existing Release.

## Update module trust model and release immutability

OneAgent clients use the shared Go `internal/update` module (design:
[`docs/designs/update-module.md`](../designs/update-module.md)) to check this
repository's GitHub Releases, download the exact asset for the running platform
and architecture, verify its checksum, and hand it to the OS installer. The
module supports the stable channel (GitHub `/releases/latest`) and an RPC
opt-in pre-release channel that selects the most recent SemVer 2.0 pre-release
from `/releases?per_page=30`; all three shipped clients currently check the
stable channel only. Asset names must match the table above exactly; the Linux
package version uses `~` in place of `-` for pre-release tags.

### Verification and accepted risk

- The module verifies the downloaded artifact against the SHA-256 entry in
  `SHA256SUMS.txt` from the same GitHub Release, after enforcing HTTPS and
  redirect allowlists (`api.github.com` for API calls; `github.com` and
  `*.githubusercontent.com` for assets and checksums), size limits, and strict
  content decoding/reading checks.
- **v1 performs checksum-only verification over HTTPS; it does not verify a
  publisher signature.** Status payloads always report `publisher_verified:
  false`. All three clients show a localized publisher/checksum notice: when
  `checksum_verified=true` it explains that the download was checksum-verified
  but its publisher could not be independently verified; when
  `checksum_verified=false` it shows a publisher-signature-not-configured
  warning without claiming checksum verification (for example after an asset
  or checksum resolution error). A future detached-signature verification step
  can populate `publisher_verified=true` without changing the RPC/status
  contract.
- Accepted risk: anyone who can modify the repository, release workflow,
  release assets, or `GITHUB_TOKEN` can replace both an artifact and its
  checksum entry. HTTPS protects transport, and removing `--clobber` together
  with tag protection and GitHub release immutability prevents accidental or
  routine asset replacement, but they cannot defeat a compromised GitHub
  account or release token. Maintainers must follow the checklist below, and
  clients must not claim publisher verification.
- Release artifacts are currently unsigned or ad-hoc/self-signed: macOS DMG
  builds are ad-hoc signed unless a Developer ID identity and notarization are
  configured; Windows MSIX files are unsigned unless a signing certificate
  thumbprint is provided; Linux deb/rpm packages are not signed by a package
  repository key. Operating systems may therefore show unknown-publisher or
  tamper warnings. Release notes and UI copy must label unsigned artifacts and
  checksum-only verification clearly. The release workflow prepends this trust
  notice to generated notes automatically.

### Required pre-release checklist

Complete every item before pushing a release tag that users can consume:

- [ ] Enable GitHub tag protection/rulesets for `v*` tags (no force-push or
      deletion) and enable immutable releases (or equivalently restrict release
      editing/deletion) in repository settings.
- [ ] Protect the default branch and `.github/workflows/release.yml`; keep
      `contents: write` scoped to the `release` job, and never add `--clobber`,
      asset replacement, or tag reuse to the workflow.
- [ ] Confirm the new version is strictly greater than the latest published
      SemVer version and that the tag will never be moved or reused.
- [ ] Verify all six platform artifacts build, asset names match the table
      exactly, and `SHA256SUMS.txt` is generated and verified by the workflow.
- [ ] Review release notes and confirm the workflow-prepended trust notice
      labels unsigned artifacts and checksum-only verification
      (`publisher_verified=false`) alongside the generated notes.
- [ ] Confirm the workflow runs only from reviewed commits and that manual
      `publish` dispatch is intentional.
- [ ] After publishing, inspect the release assets and checksum entries. If
      anything is wrong, publish a new version tag; do not overwrite assets.

## Platform build details

### Linux (`deb` + `rpm`)

The Linux matrix runs on GitHub-hosted Ubuntu 24.04 runners:

- `ubuntu-24.04` for `amd64` (Qt host `linux`, arch `linux_gcc_64`)
- `ubuntu-24.04-arm` for `arm64` (Qt host `linux_arm64`, arch `linux_gcc_arm64`)

Both jobs install the official Qt 6.8.3 Linux binaries with `aqtinstall`, build
`lxqt-build-tools` 2.4.0 and `qtermwidget` 2.4.0 from source into a temporary
prefix, then run:

```bash
bash clients/linux/scripts/build_packages.sh \
  --format deb,rpm \
  --arch amd64 \
  --version 0.2.0 \
  --build \
  --output-dir dist/linux/amd64
```

The script builds the pure-Go daemon (`CGO_ENABLED=0`, < 18 MiB), builds the
Qt 6 client natively, stages a self-contained rootfs under `/usr/lib/oneagent/`
(client, daemon, bundled dynamic Qt/QTermWidget libraries, plugins, QML modules,
QTermWidget color schemes and keyboard layouts), and invokes `dpkg-deb` and
`rpmbuild`. Key layout:

- `/usr/bin/oneagent-linux` — shell launcher setting `LD_LIBRARY_PATH`,
  `QT_PLUGIN_PATH`, `QML2_IMPORT_PATH` and `QML_IMPORT_PATH`
- `/usr/lib/oneagent/` — real client binary, daemon, `lib/`, `plugins/`, `qml/`
- `/usr/share/applications/oneagent.desktop`, hicolor icons
- `/usr/share/qtermwidget6/{color-schemes,kb-layouts}/...`
- `/usr/share/doc/oneagent/` — `NOTICE.md`, copyright and license texts

Local options:

```bash
clients/linux/scripts/build_packages.sh --format deb --arch amd64 --version 0.1.0 --build
clients/linux/scripts/build_packages.sh --format rpm --arch arm64 --version 0.1.0 --build
clients/linux/scripts/build_packages.sh --format deb,rpm --arch amd64 \
  --client /path/to/oneagent-linux --daemon /path/to/oneagent --skip-daemon
```

The script detects the minimum GLIBC symbol version from the built binaries with
`objdump -T` and records it in package dependencies. **Compatibility note:**
packages built on the Ubuntu 24.04 GitHub runners inherit glibc 2.39, so they
target Ubuntu 24.04+/Debian 13+/Fedora 40+/RHEL 10+ class systems. For older
distributions (for example Kylin/UOS with glibc 2.31), build on a matching base
image using the same script (see the devbox container validation in the Linux
README) or use the AppImage build script.

The existing AppImage script remains available for single-file distribution:

```bash
clients/linux/scripts/build_appimage.sh --arch amd64 --version 0.1.0 --build
```

### Windows (MSIX)

The Windows matrix runs on `windows-2025` and cross-publishes both RIDs:

- `x64` (`win-x64`)
- `ARM64` (`win-arm64`)

`clients/windows/scripts/build_windows.ps1` accepts `-Version`, builds the Go
daemon to the arch-specific output path, publishes the WinUI 3 client, rewrites
`ProcessorArchitecture` in the staged `AppxManifest.xml` from the checked-in
`x64` placeholder to `x64` or `arm64`, derives the four-part MSIX `Identity
Version` from `-Version`'s numeric `X.Y.Z` core as `X.Y.Z.0` (each component
0..65535; prerelease/build suffixes are stripped from package identity), names
the packed file `OneAgent.Windows_<X.Y.Z.0>_<Platform>.msix`, and packs with
`MakeAppx.exe`. The release workflow copies that file to
`OneAgent-<version>-windows-<arch>.msix`. The script searches the installed
Windows SDK as well as the NuGet `Microsoft.Windows.SDK.BuildTools` package for
`MakeAppx.exe`/`signtool.exe`. Prerelease and stable releases sharing the same
numeric core share an MSIX identity version; a prerelease-to-stable hand-off
with the same core may require removing the prerelease package first.

Unless a signing certificate is configured, MSIX files are **unsigned**
(no certificate secret is configured by default); Windows App Installer may
reject unsigned or untrusted MSIX packages rather than merely warn. Sign in a
later step with `-CertThumbprint <sha1>` and the certificate available to the
runner.

### macOS (DMG)

The macOS matrix uses native runners for each architecture:

- `macos-15` for `arm64`
- `macos-15-intel` for `x86_64`

`clients/macos/scripts/build_dmg.sh` now accepts `--arch`, `--version`, and
`--app-dir`. `bundle_app.sh` embeds the matching Go daemon, builds Swift for the
requested architecture (cross-compiling with `--triple` only when run on a
different host architecture), verifies both binaries with `lipo -archs`, and
uses the requested version in the copied `Info.plist`. DMGs are ad-hoc signed
by default. Developer ID signing and notarization remain available locally via
`--identity` and `--notarize` (secrets are never echoed); wire Apple signing
secrets into the workflow when Developer ID distribution is required.

## Local verification commands

```bash
# Go daemon / tests
make test
make test-race

# macOS (ad-hoc DMG; embeds daemon and updates bundle version)
clients/macos/scripts/build_dmg.sh --ad-hoc --arch arm64 --version 0.1.0

# Windows (on Windows with .NET 8 + Windows SDK)
pwsh clients/windows/scripts/build_windows.ps1 -Platform ARM64 -Version 0.1.0 -RequireMakeAppx

# Linux packaging (on Linux with Qt 6.5+ and QTermWidget 6 built)
clients/linux/scripts/build_packages.sh --format deb,rpm --arch amd64 --version 0.1.0 --build
dpkg-deb --info dist/linux/amd64/oneagent_0.1.0-1_amd64.deb
rpm -qip dist/linux/amd64/oneagent-0.1.0-1.x86_64.rpm
```

## Validation status (2027-01-01)

- Linux `deb`: built and installed in the devbox Ubuntu 20.04 container with
  Qt 6.6.3/QTermWidget 2.4.0; `oneagent-linux --version` reported `0.1.0`;
  clean-environment `ldd` resolved bundled Qt/QTermWidget libraries from
  `/usr/lib/oneagent/lib`; Xvfb smoke launch started the client and local
  daemon and completed IPC calls.
- Linux `rpm`: built on the same container with `rpmbuild`; `rpm -qip`/`rpm -qlp`
  verified metadata, architecture, file layout, and `glibc >= 2.30` requirement.
  Installation on an RPM-based distro was not run in this environment.
- Linux `arm64` and the GitHub Actions Qt 6.8.3 path have not been executed
  locally; the workflow's first run (preferably `workflow_dispatch`) is the
  validation step for those jobs.
- macOS `arm64`: `build_dmg.sh --ad-hoc --arch arm64 --version 0.1.0` built and
  verified a DMG with embedded daemon and matching `lipo` architecture.
- Windows: on a Windows 11 devbox (VS 2026 Enterprise + Windows SDK 10.0.26100
  + .NET 8), the standard `build_windows.ps1` built the Go daemon, WinUI 3
  publish output, and unsigned MSIX with `MakeAppx.exe` (35.34 MiB earlier;
  the final round 3 source with `-Version 0.2.0-rc.1` produced
  `OneAgent.Windows_0.2.0.0_x64.msix`, 35.11 MiB, staged
  `Identity Version="0.2.0.0"`; the default build still produced `0.1.0.0`).
  Go Windows tests, an 89-case Go/C# Windows `filepath.Clean`/`filepath.Join`/
  pipe-hash parity harness, and an unpackaged client+daemon runtime update-card
  smoke (non-canonical `ONEAGENT_DATA_DIR` override, Named Pipe connect, update
  RPCs, preserved localized error state, screenshots) passed. Signed MSIX
  installation, ARM64 Windows build, and GitHub Actions runners were not run
  locally; the workflow uses Windows runners for full validation.
- Linux Qt update UI: a clean Qt 6.8.2 + QTermWidget rebuild and Xvfb smoke in
  the `debian:trixie-slim` devbox container verified the Settings update card
  against the latest daemon (idle → checking → localized error; logs show
  `update.status`/`update.check`); the round 3 rebuild/smoke with version
  `0.2.0-rc.1` repeated the check and preserved the localized error after the
  follow-up status refresh.
- The workflow itself has been parsed as valid YAML; it has not yet been run on
  GitHub Actions.

## Repository

- Source: https://github.com/realweng/oneagent
- Workflow: https://github.com/realweng/oneagent/actions/workflows/release.yml
