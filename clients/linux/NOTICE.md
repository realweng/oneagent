# OneAgent Linux — Third-Party Notices and License Compliance

This directory contains the native **Qt 6 + QTermWidget** Linux client for OneAgent.
The client is intentionally linked **dynamically** against Qt 6 to comply with the
GNU Lesser General Public License v3 (LGPL-3.0). Do not build or redistribute it with
a statically linked Qt 6. `CMakeLists.txt` rejects a static `Qt6::Core` target.

## Qt 6 (LGPL v3)

- Components used at runtime: Qt 6 Core, Gui, Widgets, Quick, Quick Controls 2, Network.
- License: GNU Lesser General Public License v3 (LGPL-3.0), with the Qt Company's
  LGPL v3 licensing terms. See <https://www.qt.io/licensing/open-source-lgpl-obligations>
  and the LGPL v3 text at <https://www.gnu.org/licenses/lgpl-3.0.txt>.
- Dynamic linking: the `OneAgent` Linux executable links the system/packaged
  `libQt6*.so` shared libraries at runtime. Users are free to replace those shared
  libraries with their own compatible builds.
- License text copies are also installed by packages to the standard documentation
  directory (`/usr/share/doc/...`) or bundled under `usr/share/doc/oneagent/licenses/`
  inside the AppImage.

## QTermWidget

- Component: embedded terminal widget (`libqtermwidget6` / `qtermwidget6`).
- Upstream: <https://github.com/lxqt/qtermwidget>.
- License: GNU General Public License v2.0 or later (GPL-2.0-or-later).
- QTermWidget is linked dynamically as a separate shared library. Because it is GPL
  software, any binary distribution that includes or links QTermWidget must comply
  with GPL-2.0-or-later (including providing the corresponding source and license
  text to recipients). The AppImage build script preserves QTermWidget as a shared
  library and includes this notice and the license text under
  `usr/share/doc/oneagent/licenses/`.

## Go daemon (`oneagent`)

- The local daemon is a separate pure-Go executable built with `CGO_ENABLED=0`
  and packaged at `usr/lib/oneagent/oneagent` inside the AppImage. It is a distinct
  program communicating with the Qt client over the local Unix domain socket with
  the 4-byte big-endian length-prefixed JSON-RPC protocol.
- The daemon binary is kept below the 18 MB budget asserted by `make size-check`.

## Brand assets

- The application icon comes from `docs/designs/brand/kit/png/app-icon-256.png`
  and is distributed only as part of OneAgent's own branding under the repository's
  brand guidelines.

## No web engine / no network listener

- The Linux client uses **zero WebView** and opens **zero TCP listeners**. All daemon
  IPC goes directly to the local Unix domain socket (`oneagentd.sock`) under
  `$XDG_RUNTIME_DIR/oneagent` or `<dataDir>/run`.
