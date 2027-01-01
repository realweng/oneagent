#!/usr/bin/env bash
# Build a Linux AppImage for the OneAgent Qt 6 native client + local Go daemon.
# Qt 6 and QTermWidget are bundled as shared libraries (LGPL v3 / GPL-2.0-or-later
# notices are installed under usr/share/doc/oneagent/).
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LINUX_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$LINUX_DIR/../.." && pwd)"
BUILD_DIR="${BUILD_DIR:-}"
DIST_DIR="${DIST_DIR:-}"

CLIENT_BIN_NAME="oneagent-linux"
DAEMON_BIN_NAME="oneagent"
APP_NAME="OneAgent"
MAX_DAEMON_BYTES=$((18 * 1024 * 1024))

DO_BUILD=0
SKIP_DAEMON=0
REQUIRE_APPIMAGETOOL=0
TARGET_ARCH=""
VERSION="${VERSION:-}"

log() {
    printf '[linux-appimage] %s\n' "$*"
}

die() {
    printf '[linux-appimage] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: build_appimage.sh [options]

Options:
  --build                  Configure and build the Qt 6 client with CMake before packaging
  --skip-daemon            Reuse bin/linux/oneagent instead of rebuilding it with Go
  --require-appimagetool   Fail if appimagetool is unavailable
  --arch ARCH              Target architecture: amd64, arm64, x86_64 or aarch64
                           (default: host architecture as amd64/arm64)
  --version VERSION        Version embedded in the daemon/client (default: env VERSION,
                           latest v* git tag, or 0.1.0)
  -h, --help               Show this help

Environment overrides:
  BUILD_DIR                CMake build directory (default: clients/linux/build/<arch>)
  DIST_DIR                 Output directory for OneAgent.AppDir / .AppImage (default: <repo>/dist/linux/<arch>)
  QT_PLUGINS_DIR           Qt 6 plugins directory (auto-detected via qtpaths6/qmake6)
  QT_QML_DIR               Qt 6 QML import directory (auto-detected via qtpaths6/qmake6)
  APPIMAGETOOL             Path to appimagetool binary
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --build)
            DO_BUILD=1
            ;;
        --skip-daemon)
            SKIP_DAEMON=1
            ;;
        --require-appimagetool)
            REQUIRE_APPIMAGETOOL=1
            ;;
        --arch)
            [ -n "${2:-}" ] || { printf '[linux-appimage] ERROR: --arch requires a value\n' >&2; exit 2; }
            TARGET_ARCH="$2"
            shift
            ;;
        --version)
            [ -n "${2:-}" ] || { printf '[linux-appimage] ERROR: --version requires a value\n' >&2; exit 2; }
            VERSION="$2"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            printf '[linux-appimage] ERROR: unknown option: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

if [ -z "$TARGET_ARCH" ]; then
    case "$(uname -m)" in
        x86_64|amd64) TARGET_ARCH="amd64" ;;
        aarch64|arm64) TARGET_ARCH="arm64" ;;
        *) die "unsupported host architecture: $(uname -m)" ;;
    esac
fi
case "$TARGET_ARCH" in
    amd64|x86_64) DEB_ARCH="amd64"; GOARCH="amd64"; APPIMAGE_ARCH="x86_64" ;;
    arm64|aarch64) DEB_ARCH="arm64"; GOARCH="arm64"; APPIMAGE_ARCH="aarch64" ;;
    *) die "unsupported architecture: $TARGET_ARCH (expected amd64, arm64, x86_64 or aarch64)" ;;
esac
BUILD_DIR="${BUILD_DIR:-$LINUX_DIR/build/$DEB_ARCH}"
DIST_DIR="${DIST_DIR:-$REPO_ROOT/dist/linux/$DEB_ARCH}"
if [ -z "$VERSION" ]; then
    VERSION="$(git -C "$REPO_ROOT" describe --tags --match 'v*' --abbrev=0 2>/dev/null || true)"
    VERSION="${VERSION#v}"
fi
[ -n "$VERSION" ] || VERSION="0.1.0"
VERSION="${VERSION#v}"
case "$VERSION" in
    *[!A-Za-z0-9.+~]*|"") die "invalid version: '$VERSION'" ;;
esac

file_size() {
    local file="$1"
    if stat -c '%s' "$file" >/dev/null 2>&1; then
        stat -c '%s' "$file"
    elif stat -f '%z' "$file" >/dev/null 2>&1; then
        stat -f '%z' "$file"
    else
        wc -c < "$file" | tr -d '[:space:]'
    fi
}

# --- 1. Build/find the Qt 6 client binary -------------------------------------------------
if [ "$DO_BUILD" -eq 1 ]; then
    command -v cmake >/dev/null 2>&1 || die "cmake not found; install CMake and the Qt 6 / QTermWidget dev packages"
    log "Configuring Qt 6 client in $BUILD_DIR"
    cmake -S "$LINUX_DIR" -B "$BUILD_DIR" -DCMAKE_BUILD_TYPE=Release "-DONEAGENT_VERSION=$VERSION"
    log "Building Qt 6 client"
    cmake --build "$BUILD_DIR" -j"$(nproc 2>/dev/null || echo 2)"
fi

CLIENT_BIN="$BUILD_DIR/$CLIENT_BIN_NAME"
if [ ! -x "$CLIENT_BIN" ]; then
    die "Qt client binary not found or not executable: $CLIENT_BIN (build it with --build or cmake --build first)"
fi

# --- 2. Build/validate the pure-Go Linux daemon -------------------------------------------
DAEMON_BIN="${DAEMON_BIN:-$REPO_ROOT/bin/linux/$GOARCH/$DAEMON_BIN_NAME}"
if [ "$SKIP_DAEMON" -eq 0 ]; then
    command -v go >/dev/null 2>&1 || die "go toolchain not found; install Go or pass --skip-daemon"
    log "Building pure-Go Linux daemon (CGO_ENABLED=0 GOOS=linux GOARCH=$GOARCH version=$VERSION)"
    mkdir -p "$REPO_ROOT/bin/linux/$GOARCH"
    DAEMON_BIN="$REPO_ROOT/bin/linux/$GOARCH/$DAEMON_BIN_NAME"
    (
        cd "$REPO_ROOT"
        CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" go build -trimpath \
            -ldflags="-s -w -X oneagent/internal/cli.Version=$VERSION" \
            -o "$DAEMON_BIN" ./cmd/oneagent
    )
fi
if [ ! -f "$DAEMON_BIN" ] && [ -f "$REPO_ROOT/bin/linux/$DAEMON_BIN_NAME" ]; then
    DAEMON_BIN="$REPO_ROOT/bin/linux/$DAEMON_BIN_NAME"
fi

[ -f "$DAEMON_BIN" ] || die "daemon binary missing: $DAEMON_BIN"
DAEMON_SIZE="$(file_size "$DAEMON_BIN")"
if [ "$DAEMON_SIZE" -ge "$MAX_DAEMON_BYTES" ]; then
    die "daemon binary is $DAEMON_SIZE bytes; exceeds the 18 MB budget ($MAX_DAEMON_BYTES bytes)"
fi
log "Go daemon: $DAEMON_BIN ($DAEMON_SIZE bytes < 18 MB)"

# --- 3. Verify Qt 6 is dynamically linked -------------------------------------------------
if command -v ldd >/dev/null 2>&1; then
    LDD_OUTPUT="$(ldd "$CLIENT_BIN")"
    if printf '%s\n' "$LDD_OUTPUT" | grep -q 'not found'; then
        printf '%s\n' "$LDD_OUTPUT" >&2
        die "client binary has unresolved shared library dependencies"
    fi
    if ! printf '%s\n' "$LDD_OUTPUT" | grep -q 'libQt6Core\.so'; then
        die "client binary does not dynamically link libQt6Core.so (static Qt 6 is forbidden by LGPL v3 packaging)"
    fi
    log "Dynamic Qt 6 linkage verified (libQt6Core.so present in ldd output)"
else
    log "WARNING: ldd is unavailable; skipping dynamic Qt 6 linkage verification on this host"
fi

# --- 4. Stage the AppDir ------------------------------------------------------------------
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oneagent-appimage.XXXXXX")"
cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

APPDIR="$WORK_DIR/$APP_NAME.AppDir"
mkdir -p \
    "$APPDIR/usr/bin" \
    "$APPDIR/usr/lib" \
    "$APPDIR/usr/lib/oneagent" \
    "$APPDIR/usr/share/applications" \
    "$APPDIR/usr/share/icons/hicolor/256x256/apps" \
    "$APPDIR/usr/share/doc/oneagent/licenses" \
    "$APPDIR/usr/plugins" \
    "$APPDIR/usr/qml"

install -m 0755 "$CLIENT_BIN" "$APPDIR/usr/bin/$CLIENT_BIN_NAME"
install -m 0755 "$DAEMON_BIN" "$APPDIR/usr/lib/oneagent/$DAEMON_BIN_NAME"
install -m 0644 "$LINUX_DIR/packaging/oneagent.desktop" "$APPDIR/usr/share/applications/oneagent.desktop"
cp "$APPDIR/usr/share/applications/oneagent.desktop" "$APPDIR/oneagent.desktop"

ICON_SOURCE="$REPO_ROOT/docs/designs/brand/kit/png/app-icon-256.png"
if [ -f "$ICON_SOURCE" ]; then
    install -m 0644 "$ICON_SOURCE" "$APPDIR/usr/share/icons/hicolor/256x256/apps/oneagent.png"
    install -m 0644 "$ICON_SOURCE" "$APPDIR/oneagent.png"
    ln -sf oneagent.png "$APPDIR/.DirIcon"
else
    log "WARNING: brand icon not found at $ICON_SOURCE"
fi

install -m 0644 "$LINUX_DIR/NOTICE.md" "$APPDIR/usr/share/doc/oneagent/NOTICE.md"
for notice in "$LINUX_DIR/licenses/"*.txt; do
    if [ -f "$notice" ]; then
        install -m 0644 "$notice" "$APPDIR/usr/share/doc/oneagent/licenses/$(basename "$notice")"
    fi
done
for syslic in /usr/share/common-licenses/LGPL-3 /usr/share/common-licenses/GPL-3 /usr/share/common-licenses/GPL-2; do
    if [ -f "$syslic" ]; then
        cp "$syslic" "$APPDIR/usr/share/doc/oneagent/licenses/"
    fi
done

# --- 5. Bundle dynamic libraries (Qt 6, QTermWidget, xcb/wayland deps) --------------------
copy_shared_libs() {
    local binary="$1"
    if ! command -v ldd >/dev/null 2>&1; then
        return 0
    fi
    ldd "$binary" 2>/dev/null | awk '/=> \// {print $3} /^[[:space:]]*\// {print $1}' | while IFS= read -r lib; do
        [ -n "$lib" ] || continue
        [ -f "$lib" ] || continue
        local base
        base="$(basename "$lib")"
        case "$base" in
            ld-linux*|libc.so*|libm.so*|libpthread.so*|libdl.so*|librt.so*|libresolv.so*|libnsl.so*|libutil.so*|linux-vdso*)
                continue
                ;;
        esac
        if [ ! -e "$APPDIR/usr/lib/$base" ]; then
            cp -L "$lib" "$APPDIR/usr/lib/$base" 2>/dev/null || true
        fi
    done
}

log "Bundling shared libraries for $CLIENT_BIN_NAME"
copy_shared_libs "$CLIENT_BIN"

QT_PLUGINS_DIR="${QT_PLUGINS_DIR:-}"
QT_QML_DIR="${QT_QML_DIR:-}"
if command -v qtpaths6 >/dev/null 2>&1; then
    if [ -z "$QT_PLUGINS_DIR" ]; then
        QT_PLUGINS_DIR="$(qtpaths6 --query QT_INSTALL_PLUGINS 2>/dev/null || true)"
    fi
    if [ -z "$QT_QML_DIR" ]; then
        QT_QML_DIR="$(qtpaths6 --query QT_INSTALL_QML 2>/dev/null || true)"
    fi
fi
if [ -z "$QT_PLUGINS_DIR" ] && command -v qmake6 >/dev/null 2>&1; then
    QT_PLUGINS_DIR="$(qmake6 -query QT_INSTALL_PLUGINS 2>/dev/null || true)"
fi
if [ -z "$QT_QML_DIR" ] && command -v qmake6 >/dev/null 2>&1; then
    QT_QML_DIR="$(qmake6 -query QT_INSTALL_QML 2>/dev/null || true)"
fi

if [ -n "$QT_PLUGINS_DIR" ] && [ -d "$QT_PLUGINS_DIR" ]; then
    log "Bundling Qt plugins from $QT_PLUGINS_DIR"
    for plugin_dir in platforms platforminputcontexts platformthemes imageformats \
        xcbglintegrations wayland-shell-integration wayland-decoration-client \
        wayland-graphics-integration-client wayland-graphics-integration-server; do
        if [ -d "$QT_PLUGINS_DIR/$plugin_dir" ]; then
            mkdir -p "$APPDIR/usr/plugins/$plugin_dir"
            cp -L "$QT_PLUGINS_DIR/$plugin_dir/"*.so "$APPDIR/usr/plugins/$plugin_dir/" 2>/dev/null || true
        fi
    done
else
    log "WARNING: Qt plugins directory not detected; set QT_PLUGINS_DIR or run on a host with qtpaths6/qmake6"
fi

if [ -n "$QT_QML_DIR" ] && [ -d "$QT_QML_DIR" ]; then
    log "Bundling QML modules from $QT_QML_DIR"
    for qml_module in QtQuick QtQml; do
        if [ -d "$QT_QML_DIR/$qml_module" ]; then
            cp -R "$QT_QML_DIR/$qml_module" "$APPDIR/usr/qml/" 2>/dev/null || true
        fi
    done
else
    log "WARNING: Qt QML import directory not detected; set QT_QML_DIR or run on a host with qtpaths6/qmake6"
fi

# Bundle shared-library dependencies of plugins and QML modules too.
if command -v find >/dev/null 2>&1 && command -v ldd >/dev/null 2>&1; then
    find "$APPDIR/usr/plugins" "$APPDIR/usr/qml" -type f -name '*.so*' 2>/dev/null | while IFS= read -r extra; do
        copy_shared_libs "$extra"
    done
fi

# Bundle QTermWidget color schemes (the client registers this directory at runtime).
QTERMWIDGET_SCHEMES_DIR="${QTERMWIDGET_SCHEMES_DIR:-}"
if [ -z "$QTERMWIDGET_SCHEMES_DIR" ] && command -v pkg-config >/dev/null 2>&1; then
    QTERMWIDGET_SCHEMES_DIR="$(pkg-config --variable=prefix qtermwidget6 2>/dev/null || true)/share/qtermwidget6/color-schemes"
fi
for scheme_candidate in "$QTERMWIDGET_SCHEMES_DIR" \
    /usr/local/share/qtermwidget6/color-schemes \
    /usr/share/qtermwidget6/color-schemes; do
    if [ -n "$scheme_candidate" ] && [ -d "$scheme_candidate" ]; then
        mkdir -p "$APPDIR/usr/share/qtermwidget6/color-schemes"
        cp -L "$scheme_candidate/"*.colorscheme "$APPDIR/usr/share/qtermwidget6/color-schemes/" 2>/dev/null || true
        log "Bundled QTermWidget color schemes from $scheme_candidate"
        break
    fi
done

# --- 6. AppRun launcher -------------------------------------------------------------------
cat > "$APPDIR/AppRun" <<'EOF'
#!/bin/sh
set -e
HERE="$(dirname "$(readlink -f "$0")")"
export APPDIR="${APPDIR:-$HERE}"
export PATH="$HERE/usr/bin:$PATH"
export LD_LIBRARY_PATH="$HERE/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export XDG_DATA_DIRS="$HERE/usr/share${XDG_DATA_DIRS:+:$XDG_DATA_DIRS}"
if [ -d "$HERE/usr/plugins" ]; then
    export QT_PLUGIN_PATH="$HERE/usr/plugins${QT_PLUGIN_PATH:+:$QT_PLUGIN_PATH}"
fi
if [ -d "$HERE/usr/qml" ]; then
    export QML2_IMPORT_PATH="$HERE/usr/qml${QML2_IMPORT_PATH:+:$QML2_IMPORT_PATH}"
    export QML_IMPORT_PATH="$QML2_IMPORT_PATH"
fi
exec "$HERE/usr/bin/oneagent-linux" "$@"
EOF
chmod 0755 "$APPDIR/AppRun"

# Basic AppDir sanity checks.
[ -x "$APPDIR/usr/bin/$CLIENT_BIN_NAME" ] || die "staged client binary missing"
[ -x "$APPDIR/usr/lib/oneagent/$DAEMON_BIN_NAME" ] || die "staged daemon binary missing"
[ -x "$APPDIR/AppRun" ] || die "AppRun missing"
[ -f "$APPDIR/oneagent.desktop" ] || die "desktop entry missing"

# --- 7. Publish staged AppDir and build the AppImage if tooling is available --------------
[ -n "$DIST_DIR" ] && [ "$DIST_DIR" != "/" ] || die "refusing unsafe DIST_DIR: '$DIST_DIR'"
mkdir -p "$DIST_DIR"
OUTPUT_APPDIR="$DIST_DIR/$APP_NAME.AppDir"
rm -rf "$OUTPUT_APPDIR"
cp -R "$APPDIR" "$OUTPUT_APPDIR"
log "Staged AppDir: $OUTPUT_APPDIR"

OUTPUT_APPIMAGE="$DIST_DIR/$APP_NAME-$APPIMAGE_ARCH.AppImage"
APPIMAGETOOL_BIN="${APPIMAGETOOL:-}"
if [ -z "$APPIMAGETOOL_BIN" ] && command -v appimagetool >/dev/null 2>&1; then
    APPIMAGETOOL_BIN="$(command -v appimagetool)"
fi

if [ -n "$APPIMAGETOOL_BIN" ] && [ -x "$APPIMAGETOOL_BIN" ]; then
    log "Building AppImage with $APPIMAGETOOL_BIN"
    ARCH="$APPIMAGE_ARCH" "$APPIMAGETOOL_BIN" --no-appstream "$OUTPUT_APPDIR" "$OUTPUT_APPIMAGE"
    APPIMAGE_SIZE="$(file_size "$OUTPUT_APPIMAGE")"
    log "AppImage created: $OUTPUT_APPIMAGE ($APPIMAGE_SIZE bytes)"
else
    if [ "$REQUIRE_APPIMAGETOOL" -eq 1 ]; then
        die "appimagetool not found (set APPIMAGETOOL or install appimagetool)"
    fi
    log "appimagetool not found; AppDir is ready at $OUTPUT_APPDIR"
    log "Finish with: ARCH=$APPIMAGE_ARCH appimagetool --no-appstream \"$OUTPUT_APPDIR\" \"$OUTPUT_APPIMAGE\""
fi

log "Done."
