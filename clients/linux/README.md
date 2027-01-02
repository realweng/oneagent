# OneAgent Linux Client (Qt 6 + QTermWidget)

The Linux desktop client is a pure-native **Qt 6 Widgets + Qt Quick/QML** workbench
embedding **QTermWidget** for the integrated shell. It uses no WebView, opens no TCP
listener, and talks directly to the Go daemon over the local Unix-domain socket
(`oneagentd.sock`) using the 4-byte big-endian length-prefixed JSON-RPC protocol.

## Features

- Direct UDS IPC client (`UdsIpcClient`) with `auth.hello`, 16 MiB frame cap,
  full-duplex `events.push` handling and queued pre-auth requests.
- Automatic local daemon discovery/launch (`DaemonLauncher`), matching Go's Linux paths:
  - default data: `$XDG_DATA_HOME/oneagent/sessions/<session_scope>` or `~/.local/share/oneagent/sessions/<session_scope>`
  - default run: `$XDG_RUNTIME_DIR/oneagent/sessions/<session_scope>` (when set) or `<dataDir>/run`
  - `ONEAGENT_DATA_DIR` stays self-contained: data `<override>`, run `<override>/run`
  - `session_scope`: `ONEAGENT_SESSION_ID` override, else `/proc/self/sessionid` (`audit-*`), else `XDG_SESSION_ID` (`xdg-*`); empty falls back to legacy per-user paths
  - socket: `<runDir>/oneagentd.sock`, token: `<runDir>/ipc_boot_token` (validated 0600), lock: `<runDir>/oneagentd.lock`
- Shared v3.1 Light ("Daylight Slate") / Dark ("Obsidian Navy") design tokens from
  `docs/designs/native-ui-design-guide.md` (`ThemeTokens`).
- `zh_CN` / `en_US` Qt translations compiled from `translations/*.ts` and embedded
  under `qrc:/i18n/`; all QML and C++ user-facing strings are covered.
- Embedded `QTermWidget` drawer under the QML workbench inside a vertical `QSplitter`,
  lazily starting the user's shell in the active workspace directory.
- Diagnostics when `ONEAGENT_DEBUG=1` or `--debug` is passed:
  - `QLoggingCategory` categories `oneagent.app`, `oneagent.ipc`, `oneagent.terminal`,
    `oneagent.diag`
  - structured JSONL at `<dataDir>/logs/linux-debug.jsonl` with `trace_id`, `dur_ms`,
    `bytes_in`, `bytes_out`, `err_code`, plus process RSS from `/proc/self/statm`
  - zero hot-path logging/file overhead when disabled; tokens are never logged.
- Settings update card (`SettingsSheet.qml` / `AppController`) backed by the shared Go update RPCs (`update.status/check/download/cancel/install`) and `update.state` events: stable-channel update check (the daemon RPC supports an opt-in pre-release channel, not exposed in v1 UI), download progress, checksum-verified install hand-off via `xdg-open` with a manual `sudo apt install` / `sudo dnf install` hint when needed, localized error codes, and an explicit `publisher_verified=false` (checksum-only, unsigned artifacts) warning. In-app updates do not run `sudo` or invoke package managers.
- Dynamic Qt 6 linking and LGPL v3 / QTermWidget notices (see `NOTICE.md`).

## Build prerequisites (Linux)

- CMake >= 3.21, C++17 compiler, `ninja` or `make`
- Qt 6.5+ development packages: Core, Gui, Widgets, Quick, QuickControls2, Network,
  LinguistTools (`lrelease`), plus the QML runtime modules (`QtQuick`,
  `QtQuick.Controls` Basic style, `QtQuick.Layouts`)
- QTermWidget 6 development package (package names vary by distribution, for example
  `libqtermwidget6-dev` / `qtermwidget-qt6-devel`)
- Go toolchain for the local daemon (`oneagent`)

Example Ubuntu/Debian package set (names differ on Fedora/Arch):

```bash
sudo apt install cmake ninja-build g++ \
  qt6-base-dev qt6-declarative-dev qt6-tools-dev qt6-l10n-tools \
  qt6-quickcontrols2-dev qml6-module-qtquick-controls qml6-module-qtquick-layouts \
  libqtermwidget6-dev
```

## Build and run

```bash
# 1. Build the pure-Go Linux daemon (< 18 MB)
make build-linux

# 2. Configure and build the Qt 6 client
cmake -S clients/linux -B clients/linux/build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build clients/linux/build -j

# 3. Run against the local daemon (auto-launched if needed)
ONEAGENT_BIN="$PWD/bin/linux/oneagent" ./clients/linux/build/oneagent-linux
# Optional debug diagnostics:
ONEAGENT_BIN="$PWD/bin/linux/oneagent" ./clients/linux/build/oneagent-linux --debug
```

`ONEAGENT_BIN` (or `ONEAGENT_DAEMON_PATH`) points at the daemon executable; otherwise
the launcher checks the AppImage layout (`usr/lib/oneagent/oneagent`), the application
directory, `PATH`, and common install prefixes under `/usr/lib/oneagent/`.

Install system-wide with:

```bash
cmake --install clients/linux/build --prefix /usr/local
```

The CMake configure step fails if `Qt6::Core` resolves to a static library; Qt 6 must
stay dynamically linked.

## Linux packages (deb / rpm) and AppImage

Linux release packages are built inside glibc-2.28 builder containers defined
by `clients/linux/docker/Dockerfile.manylinux_2_28` and
`clients/linux/docker/install_deps.sh` (based on
`quay.io/pypa/manylinux_2_28_{x86_64,aarch64}` with `rpm-build`,
`xcb-util-cursor` from EPEL 8, the remaining `xcb-util-*` helpers,
`libxkbcommon-x11`, and `gtk3` preinstalled; arm64 adds `--qt-source-deps`).
The `.github/workflows/linux-builder-image.yml` workflow publishes these images
to `ghcr.io/<owner>/oneagent-linux-builder:manylinux_2_28-{amd64,arm64}`, and
`.github/workflows/release.yml` pulls them with automatic fallback to upstream
`quay.io/pypa/manylinux_2_28_*` plus `install_deps.sh`.

```bash
# Build/refresh the local glibc-2.28 builder image (amd64)
docker build \
  --file clients/linux/docker/Dockerfile.manylinux_2_28 \
  --tag oneagent-linux-builder:manylinux_2_28-amd64 \
  clients/linux/docker
```

`clients/linux/scripts/build_packages.sh` builds self-contained `.deb` and
`.rpm` packages for `amd64` and `arm64` (x86_64 / aarch64) with the Go daemon,
Qt 6 runtime, QTermWidget and required plugins/QML modules installed under
`/usr/lib/oneagent/`:

```bash
# Build the client and both package formats for the host architecture
clients/linux/scripts/build_packages.sh --format deb,rpm --arch amd64 --version 0.1.0 --build

# Build only one format, or package prebuilt binaries
clients/linux/scripts/build_packages.sh --format rpm --arch amd64 --version 0.1.0 --build
clients/linux/scripts/build_packages.sh --format deb,rpm --arch amd64 \
  --client clients/linux/build/amd64/oneagent-linux \
  --daemon bin/linux/amd64/oneagent --skip-daemon
```

Outputs default to `dist/linux/<deb-arch>/` (`oneagent_<version>-1_<arch>.deb`
and `oneagent-<version>-1.<rpm-arch>.rpm`). For deb the script prefers
`dpkg-deb -Zxz` and falls back to an equivalent portable `ar` + `tar` + `xz`
writer when `dpkg-deb` is unavailable (for example in glibc-2.28 manylinux
containers); xz members keep older dpkg 1.19 (UOS/Deepin 20.x) compatible. RPM
requires `rpmbuild`. The script checks the Go daemon is < 18 MiB, verifies
dynamic Qt 6 linking, detects the minimum GLIBC version with `objdump -T`,
installs desktop/icon/doc files and app-private QTermWidget data under
`/usr/lib/oneagent/share/qtermwidget6/` (avoiding conflicts with distro
`qtermwidget-data`), never bundles `libstdc++`/`libgcc_s` or GL/EGL/DRM dispatch
libraries (those come from the host; see package dependencies), and writes a
`/usr/bin/oneagent-linux` launcher that exports `LD_LIBRARY_PATH`,
`QT_PLUGIN_PATH`, `QML2_IMPORT_PATH`, and `QML_IMPORT_PATH`.

The AppImage build remains available:

```bash
clients/linux/scripts/build_appimage.sh --arch amd64 --version 0.1.0 --build
clients/linux/scripts/build_appimage.sh --skip-daemon --arch arm64 --version 0.1.0
clients/linux/scripts/build_appimage.sh --require-appimagetool
```

Environment overrides include `BUILD_DIR`, `DIST_DIR`, `QT_PLUGINS_DIR`,
`QT_QML_DIR`, `QTERMWIDGET_SCHEMES_DIR`, `APPIMAGETOOL`, `VERSION`, and
`CLIENT_BIN`/`DAEMON_BIN`. If `appimagetool` is not installed, the AppImage
script leaves the staged `OneAgent.AppDir` in `dist/linux/<arch>/` and prints
the exact command to finish the image. See
[docs/release/packaging.md](../../docs/release/packaging.md) for the GitHub
Actions release matrix and artifact layout.

## Translations

The source strings are extracted from QML `qsTr()` and C++ `tr()` calls. Both
`translations/oneagent_en_US.ts` and `translations/oneagent_zh_CN.ts` carry identical
context/message coverage. After changing UI text:

```bash
# On a machine with Qt Linguist tools:
lupdate clients/linux/qml clients/linux/src -ts \
  clients/linux/translations/oneagent_en_US.ts \
  clients/linux/translations/oneagent_zh_CN.ts
# Update translations, then Qt's qt_add_translations() compiles them at build time.
```

Run the Linux client static checks (XML/translation parity, shell syntax, QML sanity):

```bash
python3 clients/linux/scripts/static_check.py
```

## Validation status

Validated in the devbox containers with the `manylinux_2_28` glibc-2.28 build
flow (Qt 6.8.3, QTermWidget 2.4.0, amd64), 2027-01-01:

1. `clients/linux/scripts/build_packages.sh` built
   `oneagent_0.2.0-1_amd64.deb` with max required symbol `GLIBC_2.28`, xz deb
   members, and app-private QTermWidget data. `dpkg -i` succeeded on both a
   Deepin 20.4/UOS-like container (glibc 2.28.21, dpkg 1.19.7) and
   `debian:trixie-slim` with system `qtermwidget-data 2.1.0-1` installed.
2. Under Xvfb with default GLX rendering, the installed launcher
   `/usr/bin/oneagent-linux --debug` started the client and bundled daemon,
   loaded `/usr/lib/oneagent/lib/libQt6Core.so.6` and
   `libqtermwidget6.so.2`, opened the workbench, displayed the terminal drawer
   (QTermWidget color scheme resolved, `/bin/bash` started) and completed the
   Settings `update.check` RPC (`0.2.0` up to date) on both containers.
3. `--format rpm` built `oneagent-0.2.0-1.x86_64.rpm`; `rpm -qip` / `rpm -qlp`
   verified metadata, architecture, file layout, app-private QTermWidget data,
   and `libglvnd-egl`/`libglvnd-glx` requirements. Installation on an RPM-based
   desktop was not run locally.
4. `arm64` source-built Qt 6.8.3 (GCC 14 in `manylinux_2_28_aarch64`, Basic Quick
   Controls style only) was validated locally with the same configuration as the
   release workflow: staged libraries require max `GLIBC_2.28` and
   `GLIBCXX_3.4.21`, and the package launches the workbench and terminal under
   Xvfb. The GitHub Actions `v0.2.3` run (`53161629039`) built and packaged the
   arm64 Linux artifacts successfully with this configuration; `v0.2.4` is the
   published release with the same manylinux_2_28 pipeline for amd64 and arm64.
5. Static checks (`python3 clients/linux/scripts/static_check.py`) pass, with
   zh_CN/en_US translation parity across 300 messages.

Remaining functional validation on a real Linux desktop session: Light/Dark
theme switching, `zh_CN`/`en_US` switching, UDS streaming, approvals, git diff,
and multi-thread/workspace workflows.
