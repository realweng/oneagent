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

- `ubuntu-24.04` for `amd64` (official Qt 6.8.3 `linux_gcc_64` binaries via
  `aqtinstall`, `qt_source: false`)
- `ubuntu-24.04-arm` for `arm64` (Qt 6.8.3 built from source inside the
  glibc-2.28 container, `qt_source: true`)

The official Qt 6.8.3 `linux_gcc_arm64` binaries are built on Debian 11 and
require glibc 2.30+ (`GLIBC_2.33`/`2.34`/`2.38` and newer `GLIBCXX_3.4.26+`
symbols), so they cannot run in the glibc 2.28 manylinux container used for
UOS/Deepin 20.x compatibility. For arm64 the host step downloads the Qt 6.8.3
`qtbase`, `qtshadertools`, `qtdeclarative`, and `qttools` source tarballs,
CMake 3.31.6, and Ninja 1.12.1 into `$RUNNER_TEMP`, and caches the installed
`/opt/qt` tree under `$RUNNER_TEMP/oa-qt-arm64` with `actions/cache@v4`. Inside
the container Qt is configured with `-dbus-runtime -no-glib -no-icu -no-openssl
-no-cups -no-gtk -opengl desktop -xcb` (runtime DBus keeps QtDBus and the IBus
input-context plugin available without linking libdbus), built with the image's
GCC 14 toolchain (`gcc-toolset-14`), and installed to `/opt/qt`; the
`qtdeclarative` build disables unused features (QML debug/network/XmlListModel,
particles, ShaderEffect, Sprite, Quick Designer, and all Qt Quick Controls styles
except `Basic`, which the client selects explicitly) to keep build time and
package size down. Built libraries still target only `GLIBC_2.28` and
`GLIBCXX_3.4.21`/`CXXABI_1.3.11`, compatible with UOS/Deepin 20.x system
`libstdc++`.

Host steps also install minimal packaging tools, fetch the `lxqt-build-tools`
2.4.0 and `qtermwidget` 2.4.0 sources, and cross-build the pure-Go daemon
(`CGO_ENABLED=0`, < 18 MiB). The Qt 6 client build, QTermWidget build, and
deb/rpm packaging run inside the prebuilt glibc-2.28 builder image
(`ghcr.io/<owner>/oneagent-linux-builder:manylinux_2_28-{amd64,arm64}`), built
from `clients/linux/docker/Dockerfile.manylinux_2_28` and
`clients/linux/docker/install_deps.sh` by
`.github/workflows/linux-builder-image.yml`. The image is based on
`quay.io/pypa/manylinux_2_28_{x86_64,aarch64}` (AlmaLinux 8, glibc 2.28, GCC 14
toolchain, CMake 4 for amd64; downloaded CMake 3.31.6 and Ninja 1.12.1 for the
arm64 Qt source build) and preinstalls `rpm-build`, the XCB helper libraries
(`xcb-util-cursor` from EPEL 8, `xcb-util-wm`, `xcb-util-image`,
`xcb-util-keysyms`, `xcb-util-renderutil`), `libxkbcommon-x11`, and `gtk3`
(plus the Qt 6.8.3 source-build `-devel` packages on arm64). If the GHCR image
is unavailable (for example on a fork or before the first image push),
`.github/workflows/release.yml` automatically falls back to upstream
`quay.io/pypa/manylinux_2_28_*` and runs `install_deps.sh`. Inside the
container, the workflow verifies those dependencies (installing any missing
packages via `install_deps.sh`), builds `lxqt-build-tools` and QTermWidget with
`-DCMAKE_INSTALL_PREFIX=/usr/lib/oneagent` (so QTermWidget's compile-time data
paths point at the app-private prefix), then runs:

```bash
bash clients/linux/scripts/build_packages.sh \
  --format deb,rpm \
  --arch amd64 \
  --version 0.2.0 \
  --build \
  --skip-daemon \
  --daemon /runner-oneagent \
  --output-dir /src/dist/linux/amd64
```

The script stages a self-contained rootfs under `/usr/lib/oneagent/`
(client, daemon, bundled dynamic Qt/QTermWidget libraries, plugins, QML modules,
QTermWidget color schemes and keyboard layouts), copies transitive shared
library dependencies, verifies with `ldd` that no staged binary/plugin/QML
module has unresolved dependencies (and that `libqxcb.so`'s `libxcb*`/
`libxkbcommon*` libraries including `libxcb-cursor.so.0` are bundled), and
invokes `rpmbuild`; deb
packages are written with `dpkg-deb -Zxz` when available or an equivalent
portable `ar` + `tar` + `xz` writer in build containers without `dpkg-deb`.
Key layout:

- `/usr/bin/oneagent-linux` — shell launcher setting `LD_LIBRARY_PATH`,
  `QT_PLUGIN_PATH`, `QML2_IMPORT_PATH` and `QML_IMPORT_PATH`
- `/usr/lib/oneagent/` — real client binary, daemon, `lib/`, `plugins/`, `qml/`
- `/usr/lib/oneagent/share/qtermwidget6/{color-schemes,kb-layouts}/...` —
  app-private QTermWidget data, so the package does not conflict with a distro
  `qtermwidget-data` package
- `/usr/share/applications/oneagent.desktop`, hicolor icons
- `/usr/share/doc/oneagent/` — `NOTICE.md`, copyright and license texts

The deb control/data members always use xz so older dpkg releases (for example
UOS/Deepin 20.x dpkg 1.19) can install the package. `libstdc++`, `libgcc_s`, and
the GL/EGL/GLX/DRM dispatch libraries are intentionally **not** bundled: they
are resolved from the target system (`Depends: libc6 (>= MIN_GLIBC), libgcc-s1 |
libgcc1, libstdc++6, libgl1, libegl1`; RPM `Requires: glibc >= MIN_GLIBC,
libglvnd-egl, libglvnd-glx`) so host Mesa/LLVM graphics stacks keep working.
The script detects the minimum GLIBC symbol version from the staged binaries
with `objdump -T` and records it in package dependencies.

Local options:

```bash
clients/linux/scripts/build_packages.sh --format deb --arch amd64 --version 0.1.0 --build
clients/linux/scripts/build_packages.sh --format rpm --arch arm64 --version 0.1.0 --build
clients/linux/scripts/build_packages.sh --format deb,rpm --arch amd64 \
  --client /path/to/oneagent-linux --daemon /path/to/oneagent --skip-daemon
```

**Compatibility note:** because the client is built in manylinux_2_28 on both
architectures (including the source-built arm64 Qt 6.8.3), bundled libraries
require at most glibc 2.28, targeting UOS/Deepin 20.x, Debian 10+, and newer
desktop distributions with GLVND/Mesa installed. (The earlier v0.2.0 release was
built on Ubuntu 24.04 and required glibc 2.38; use v0.2.4 or newer for
Debian 12/UOS/Deepin 20.x compatibility on both amd64 and arm64.)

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

## Validation status (2027-01-02)

- GitHub Actions release run `53166209492` (tag `v0.2.4`) passed Validate,
  Linux amd64/arm64 (deb + rpm), Windows x64/arm64 (MSIX), macOS
  arm64/x86_64 (DMG), and Publish GitHub Release. The published release has all
  eight platform artifacts plus `SHA256SUMS.txt`; every entry in
  `SHA256SUMS.txt` was re-verified locally against the downloaded assets.
- GitHub Actions release run `53141952226` (tag `v0.2.0`, Ubuntu 24.04 build
  hosts) passed validate, Linux amd64/arm64, Windows x64/arm64, macOS
  arm64/x86_64, and immutable-release publish jobs.
- Linux `deb` compatibility fix validated in the devbox `manylinux_2_28`
  container with the new workflow steps: glibc requirement detected as `>= 2.28`,
  deb members use xz, QTermWidget data is app-private. The resulting
  `oneagent_0.2.0-1_amd64.deb` installed cleanly (`dpkg -i` exit 0) on both a
  Deepin 20.4/UOS-like container (glibc 2.28.21, dpkg 1.19.7) and
  `debian:trixie-slim` with distro `qtermwidget-data 2.1.0-1` installed. Under
  Xvfb with default GLX rendering, the installed `/usr/bin/oneagent-linux`
  launcher started the client and bundled daemon, opened the workbench and
  terminal panel (QTermWidget color scheme loaded, `/bin/bash` spawned), and the
  Settings update card completed `update.check` (`0.2.0` up to date).
- Linux `rpm`: built with `rpmbuild` and inspected (`rpm -qip` / `rpm -qlp`) to
  confirm metadata, file layout, app-private QTermWidget data, and the
  `libglvnd-egl`/`libglvnd-glx` requirements; installation on an RPM-based
  desktop was not run in this environment.
- Linux `arm64` Qt source build was validated locally on the devbox
  `manylinux_2_28` flow with the same configuration as the workflow: Qt 6.8.3
  built with GCC 14 produced libraries with max `GLIBC_2.28`,
  `GLIBCXX_3.4.21`, and `CXXABI_1.3.11`; the resulting deb bundled only the
  required Qt modules (Basic Quick Controls style), installed and launched under
  Xvfb with the workbench and terminal panel rendering correctly
  (`terminal.start`, `/bin/bash` child, no QML/scheme errors). The GitHub
  Actions `v0.2.3` run (`53161629039`) built and packaged the arm64 Linux
  artifacts successfully with this source-built Qt configuration. The final
  `v0.2.4` `oneagent_0.2.4-1_arm64.deb` and `oneagent-0.2.4-1.aarch64.rpm` were
  inspected: Architecture `arm64`/`aarch64`, `Depends: libc6 (>= 2.28)`, max
  `GLIBC_2.28`/`GLIBCXX_3.4.21`/`CXXABI_1.3.11`, Basic Quick Controls QML,
  QtDBus and the IBus input-context plugin, and app-private QTermWidget data.
  Execution on arm64 desktop hardware was not run locally.
- Final `v0.2.4` Linux amd64 packages: `oneagent_0.2.4-1_amd64.deb` installed
  cleanly (`dpkg -i` exit 0) in the Deepin 20.4/UOS-like container (glibc
  2.28.21, dpkg 1.19.7); under Xvfb the workbench and terminal drawer rendered,
  `terminal.start` spawned `/bin/bash`, and `update.check` completed. The amd64
  deb/rpm metadata also records `glibc >= 2.28` and max
  `GLIBC_2.28`/`GLIBCXX_3.4.21`.
- macOS `arm64`: the v0.2.0 DMG artifact was installed on the local Mac
  (`ditto`, quarantine removal, `codesign --verify --deep --strict`), launched,
  and verified in zh-CN/en-US/dark screenshots; live `update.status`/
  `update.check` reported `0.2.0` up to date, and a simulated `0.1.0` daemon
  completed download, SHA-256 verification, staging, and `update.install` handoff
  to the mounted DMG. The traffic-light buttons are vertically centered in
  the custom 44 pt title bar (`f0e2444`, included in v0.2.4). The final v0.2.4
  arm64 DMG was installed to `/Applications/OneAgent.app` (version 0.2.4),
  passed `codesign --verify --deep --strict`, launched and connected to its
  bundled daemon over UDS; a second launch exited with code 0 while the primary
  GUI/daemon stayed single-instance. The local display was locked during this
  round, so a fresh visual title-bar screenshot of v0.2.4 was not captured.
- Windows `x64`: the v0.2.0 MSIX artifact was extracted and run unpackaged on
  Windows 11 (`winbox`); the client connected to the named-pipe daemon and the
  Settings update card reported `v0.2.0` up to date. Unsigned MSIX
  `Add-AppxPackage -AllowUnsigned` fails with `0x80073D2C` as expected. Go tests
  (`internal/update`, `internal/transport`, `internal/cli`) and a 95-case
  Go/C# Windows path/pipe parity harness passed. The final `v0.2.4` x64 MSIX
  was extracted and run unpackaged on `winbox` via the interactive UI smoke:
  the workbench window opened (1360x860), the daemon connected (`online`, PID
  shown), Settings opened, and update check reported `0.2.4` is the latest
  version. Repeated second-instance launches each exited with code 0 while
  `OneAgent.Windows` process count stayed 1 and the primary stayed alive.
  Asset downloads from `github.com` are blocked in that test environment, so
  `update.download` was not exercised there.
- The updated Linux workflow has been syntax-checked as valid YAML and its
  embedded shell scripts pass `bash -n`. Workflow run `53161629039` (tag
  `v0.2.3`) validated the arm64 source-built Qt pipeline: Validate, Linux amd64,
  Linux arm64 (deb + rpm), macOS arm64, and macOS x86_64 all succeeded. Both
  Windows jobs failed in that run on a C# compile error in `App.xaml.cs`
  (`RedirectActivationToAsync` was passed an `AppInstance` instead of the
  activation arguments); commit `821fbb1` fixes it, and the `v0.2.4` run
  `53166209492` then passed all six platform jobs and published the release.
  No v0.2.1/v0.2.2/v0.2.3 release was published (v0.2.1 failed dnf
  `xcb-util-cursor` from EPEL 8; v0.2.2/v0.2.3 arm64/macOS/Linux results are
  noted above).

## Repository

- Source: https://github.com/realweng/oneagent
- Workflow: https://github.com/realweng/oneagent/actions/workflows/release.yml
