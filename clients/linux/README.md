# OneAgent Linux Client (Qt 6 + QTermWidget)

The Linux desktop client is a pure-native **Qt 6 Widgets + Qt Quick/QML** workbench
embedding **QTermWidget** for the integrated shell. It uses no WebView, opens no TCP
listener, and talks directly to the Go daemon over the local Unix-domain socket
(`oneagentd.sock`) using the 4-byte big-endian length-prefixed JSON-RPC protocol.

## Features

- Direct UDS IPC client (`UdsIpcClient`) with `auth.hello`, 16 MiB frame cap,
  full-duplex `events.push` handling and queued pre-auth requests.
- Automatic local daemon discovery/launch (`DaemonLauncher`), matching Go's Linux paths:
  - data: `$ONEAGENT_DATA_DIR` or `$XDG_DATA_HOME/oneagent` or `~/.local/share/oneagent`
  - run: `$XDG_RUNTIME_DIR/oneagent` or `<dataDir>/run`
  - socket: `<runDir>/oneagentd.sock`, token: `<runDir>/ipc_boot_token` (validated 0600)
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

## AppImage packaging

```bash
# Builds/validates the Linux Go daemon, stages an AppDir, bundles Qt libs/plugins,
# then invokes appimagetool if available.
clients/linux/scripts/build_appimage.sh

# Optional flags:
clients/linux/scripts/build_appimage.sh --build            # run CMake build first
clients/linux/scripts/build_appimage.sh --skip-daemon      # reuse bin/linux/oneagent
clients/linux/scripts/build_appimage.sh --require-appimagetool
```

Environment overrides: `BUILD_DIR`, `DIST_DIR`, `QT_PLUGINS_DIR`, `QT_QML_DIR`,
`APPIMAGETOOL`. If `appimagetool` is not installed, the script leaves the staged
`OneAgent.AppDir` in `dist/` and prints the exact command to finish the image. The
AppDir bundles:

- `usr/bin/oneagent-linux`
- `usr/lib/oneagent/oneagent` (Go daemon)
- Qt 6 + QTermWidget shared libraries and required Qt platform plugins
- `usr/share/applications/oneagent.desktop`, brand icon, `NOTICE.md`, license notices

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

This workspace is developed on macOS without a local Linux Qt 6 / QTermWidget
toolchain, so `cmake` configure and native compilation are **pending validation on a
Linux host or CI runner**. Source, CMake wiring, translations, desktop metadata,
license notices and the AppImage script are complete and statically checked. Validate
on Linux with:

1. `cmake -S clients/linux -B build -G Ninja && cmake --build build`
2. Launch `oneagent-linux` with `ONEAGENT_BIN=bin/linux/oneagent` and verify Light/Dark,
   zh_CN/en_US switching, UDS streaming, approvals, git diff, and terminal drawer.
3. Run `clients/linux/scripts/build_appimage.sh --build` and verify dynamic Qt
   dependencies (`ldd`) and LGPL notices inside the AppImage.
