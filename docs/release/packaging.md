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
`publish` enabled to create/update the GitHub Release, or disable it for a
dry-run that only uploads workflow artifacts. A manual run never invents a tag;
create and push the tag first.

### Queueing and concurrency

Each release uses a concurrency group keyed by the release tag with
`cancel-in-progress: false`. A newer push for the same tag queues behind the
running build instead of cancelling it. Build jobs use `fail-fast: false`, so a
failure on one platform does not cancel the other five builds.

### Permissions and release publishing

The workflow uses the built-in `GITHUB_TOKEN` with `contents: write` and does
not require repository secrets. The `release` job runs only when `prepare`,
`linux`, `windows`, and `macos` all succeed. It downloads all artifacts,
generates and verifies `SHA256SUMS.txt`, then creates the GitHub Release (or
uploads with `--clobber` when the Release already exists).

Rollback: delete the Release/tag or re-run the workflow on the same tag; the
release job updates assets in place.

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
`x64` placeholder to `x64` or `arm64`, and packs with `MakeAppx.exe`. The script
searches the installed Windows SDK as well as the NuGet
`Microsoft.Windows.SDK.BuildTools` package for `MakeAppx.exe`/`signtool.exe`.

MSIX files are currently **unsigned** (no certificate secret is configured).
Windows shows a warning when installing; sign in a later step with
`-CertThumbprint <sha1>` and the certificate available to the runner.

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
- Windows: script syntax/update reviewed statically; no Windows build or MSIX
  runtime installation was run in this turn. The workflow uses Windows runners
  for full validation.
- The workflow itself has been parsed as valid YAML; it has not yet been run on
  GitHub Actions.

## Repository

- Source: https://github.com/realweng/oneagent
- Workflow: https://github.com/realweng/oneagent/actions/workflows/release.yml
