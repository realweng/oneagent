#!/usr/bin/env bash
# Build self-contained Linux .deb and .rpm packages for the OneAgent Qt 6 native client
# and local Go daemon. Qt 6 / QTermWidget keep dynamic linking (LGPL v3 / GPL-2.0-or-later
# notices are installed under /usr/share/doc/oneagent/).
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LINUX_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$LINUX_DIR/../.." && pwd)"

CLIENT_BIN_NAME="oneagent-linux"
DAEMON_BIN_NAME="oneagent"
PACKAGE_NAME="oneagent"
APP_NAME="OneAgent"
BRAND_ICON_NAME="oneagent.png"
MAX_DAEMON_BYTES=$((18 * 1024 * 1024))

FORMATS="deb,rpm"
ARCH=""
VERSION=""
OUTPUT_DIR=""
DO_BUILD=0
SKIP_DAEMON=0
BUILD_DIR="${BUILD_DIR:-}"
DIST_DIR="${DIST_DIR:-$REPO_ROOT/dist}"

log() { printf '[linux-packages] %s\n' "$*"; }
die() { printf '[linux-packages] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: build_packages.sh [options]

Options:
  --format LIST        Comma-separated formats: deb,rpm (default: deb,rpm)
  --arch ARCH          Target architecture: amd64, arm64, x86_64 or aarch64
                       (default: host architecture as amd64/arm64)
  --version VERSION    Package/build version (default: env VERSION, latest v* git tag,
                       or 0.1.0)
  --build              Configure and build the Qt 6 client with CMake before packaging
  --skip-daemon        Reuse an existing daemon binary instead of rebuilding with Go
  --daemon PATH        Use this prebuilt Linux Go daemon binary
  --client PATH        Use this prebuilt Qt client binary
  --output-dir DIR     Output directory (default: <DIST_DIR>/linux/<debarch>)
  -h, --help           Show this help

Environment overrides:
  BUILD_DIR            CMake build directory (default: clients/linux/build/<arch>)
  DIST_DIR             Base output directory (default: <repo>/dist)
  QT_PLUGINS_DIR       Qt 6 plugins directory (auto-detected via qtpaths6/qmake6)
  QT_QML_DIR           Qt 6 QML import directory (auto-detected via qtpaths6/qmake6)
  QTERMWIDGET_SCHEMES_DIR  QTermWidget color-schemes directory
  CLIENT_BIN / DAEMON_BIN  Prebuilt binaries (same as --client / --daemon)
  VERSION              Default package version

Notes:
  The Qt/C++ client must be built natively on the target architecture. The pure-Go
  daemon is cross-compiled with CGO_ENABLED=0. deb prefers dpkg-deb and falls back
  to ar+tar+xz when dpkg-deb is unavailable; rpm requires rpmbuild.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --format) [ -n "${2:-}" ] || die "--format requires a value"; FORMATS="$2"; shift 2 ;;
        --arch) [ -n "${2:-}" ] || die "--arch requires a value"; ARCH="$2"; shift 2 ;;
        --version) [ -n "${2:-}" ] || die "--version requires a value"; VERSION="$2"; shift 2 ;;
        --build) DO_BUILD=1; shift ;;
        --skip-daemon) SKIP_DAEMON=1; shift ;;
        --daemon) [ -n "${2:-}" ] || die "--daemon requires a path"; DAEMON_BIN="$2"; shift 2 ;;
        --client) [ -n "${2:-}" ] || die "--client requires a path"; CLIENT_BIN="$2"; shift 2 ;;
        --output-dir) [ -n "${2:-}" ] || die "--output-dir requires a path"; OUTPUT_DIR="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) printf '[linux-packages] ERROR: unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

case "$FORMATS" in
    all) FORMATS="deb,rpm" ;;
esac
IFS=',' read -r -a FORMAT_LIST <<< "$FORMATS"
[ "${#FORMAT_LIST[@]}" -gt 0 ] || die "no package formats selected"
for fmt in "${FORMAT_LIST[@]}"; do
    case "$fmt" in deb|rpm) ;; *) die "unsupported format: $fmt (expected deb or rpm)" ;; esac
done
unset IFS

host_arch="$(uname -m)"
if [ -z "$ARCH" ]; then
    case "$host_arch" in
        x86_64|amd64) ARCH="amd64" ;;
        aarch64|arm64) ARCH="arm64" ;;
        *) die "unsupported host architecture: $host_arch" ;;
    esac
fi
case "$ARCH" in
    amd64|x86_64)
        DEB_ARCH="amd64"; RPM_ARCH="x86_64"; GOARCH="amd64"; HOST_ARCH="x86_64"; APPIMAGE_ARCH="x86_64" ;;
    arm64|aarch64)
        DEB_ARCH="arm64"; RPM_ARCH="aarch64"; GOARCH="arm64"; HOST_ARCH="aarch64"; APPIMAGE_ARCH="aarch64" ;;
    *) die "unsupported architecture: $ARCH (expected amd64, arm64, x86_64 or aarch64)" ;;
esac
case "$host_arch" in
    x86_64|amd64) host_norm="x86_64" ;;
    aarch64|arm64) host_norm="aarch64" ;;
    *) host_norm="$host_arch" ;;
esac

if [ -z "$VERSION" ]; then
    VERSION="${VERSION:-}"
fi
if [ -z "$VERSION" ]; then
    VERSION="$(git -C "$REPO_ROOT" describe --tags --match 'v*' --abbrev=0 2>/dev/null || true)"
    VERSION="${VERSION#v}"
fi
[ -n "$VERSION" ] || VERSION="0.1.0"
case "$VERSION" in
    v*) VERSION="${VERSION#v}" ;;
esac
case "$VERSION" in
    *[!A-Za-z0-9.+~]*|"") die "invalid package version: '$VERSION' (use letters, digits, dot, plus, tilde)" ;;
esac
# deb/rpm package metadata uses '~' for pre-release ordering, while the embedded
# daemon/UI version stays SemVer 2.0 ('-') so update.check can parse it.
SEMVER="${VERSION//\~/-}"

if [ -z "$BUILD_DIR" ]; then
    BUILD_DIR="$LINUX_DIR/build/$DEB_ARCH"
fi
if [ -z "$OUTPUT_DIR" ]; then
    OUTPUT_DIR="${DIST_DIR}/linux/${DEB_ARCH}"
fi
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oneagent-packages.XXXXXX")"
cleanup() { rm -rf "$WORK_DIR"; }
trap cleanup EXIT
ROOTFS="$WORK_DIR/rootfs"

file_size() {
    local file="$1"
    if stat -c '%s' "$file" >/dev/null 2>&1; then stat -c '%s' "$file"
    elif stat -f '%z' "$file" >/dev/null 2>&1; then stat -f '%z' "$file"
    else wc -c < "$file" | tr -d '[:space:]'; fi
}
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
    else shasum -a 256 "$1" | awk '{print $1}'; fi
}

# --- 1. Build or locate the Qt 6 client binary --------------------------------------------
CLIENT_BIN="${CLIENT_BIN:-$BUILD_DIR/$CLIENT_BIN_NAME}"
if [ "$DO_BUILD" -eq 1 ]; then
    [ "$host_norm" = "$HOST_ARCH" ] || die "Qt client must be built on a native $ARCH host (current host: $host_norm); pass a prebuilt --client to package cross-arch"
    command -v cmake >/dev/null 2>&1 || die "cmake not found; install CMake and the Qt 6 / QTermWidget dev packages"
    log "Configuring Qt 6 client ($ARCH) in $BUILD_DIR"
    cmake_args=(-S "$LINUX_DIR" -B "$BUILD_DIR" -DCMAKE_BUILD_TYPE=Release "-DONEAGENT_VERSION=$SEMVER")
    if command -v ninja >/dev/null 2>&1; then cmake_args+=(-G Ninja); fi
    cmake "${cmake_args[@]}"
    log "Building Qt 6 client"
    cmake --build "$BUILD_DIR" -j"$(nproc 2>/dev/null || echo 2)"
    CLIENT_BIN="$BUILD_DIR/$CLIENT_BIN_NAME"
fi
[ -f "$CLIENT_BIN" ] && [ -x "$CLIENT_BIN" ] || die "Qt client binary not found or not executable: $CLIENT_BIN (build with --build or pass --client)"
CLIENT_BIN="$(cd "$(dirname "$CLIENT_BIN")" && pwd)/$(basename "$CLIENT_BIN")"

# --- 2. Build or locate the pure-Go Linux daemon ------------------------------------------
if [ -z "${DAEMON_BIN:-}" ]; then
    DAEMON_BIN="$REPO_ROOT/bin/linux/$GOARCH/$DAEMON_BIN_NAME"
    if [ ! -f "$DAEMON_BIN" ] && [ -f "$REPO_ROOT/bin/linux/$DAEMON_BIN_NAME" ]; then
        DAEMON_BIN="$REPO_ROOT/bin/linux/$DAEMON_BIN_NAME"
    fi
fi
if [ "$SKIP_DAEMON" -eq 0 ]; then
    command -v go >/dev/null 2>&1 || die "go toolchain not found; install Go or pass --skip-daemon / --daemon PATH"
    log "Building pure-Go Linux daemon (CGO_ENABLED=0 GOOS=linux GOARCH=$GOARCH version=$SEMVER; package version=$VERSION)"
    mkdir -p "$REPO_ROOT/bin/linux/$GOARCH"
    DAEMON_OUT="$REPO_ROOT/bin/linux/$GOARCH/$DAEMON_BIN_NAME"
    (
        cd "$REPO_ROOT"
        CGO_ENABLED=0 GOOS=linux GOARCH="$GOARCH" go build -trimpath \
            -ldflags="-s -w -X oneagent/internal/cli.Version=$SEMVER" \
            -o "$DAEMON_OUT" ./cmd/oneagent
    )
    DAEMON_BIN="$DAEMON_OUT"
fi
[ -f "$DAEMON_BIN" ] || die "daemon binary missing: $DAEMON_BIN"
DAEMON_BIN="$(cd "$(dirname "$DAEMON_BIN")" && pwd)/$(basename "$DAEMON_BIN")"
DAEMON_SIZE="$(file_size "$DAEMON_BIN")"
[ "$DAEMON_SIZE" -lt "$MAX_DAEMON_BYTES" ] || die "daemon binary is $DAEMON_SIZE bytes; exceeds the 18 MB budget ($MAX_DAEMON_BYTES bytes)"
log "Go daemon: $DAEMON_BIN ($DAEMON_SIZE bytes < 18 MB)"

# --- 3. Verify dynamic Qt 6 linkage -------------------------------------------------------
if command -v ldd >/dev/null 2>&1; then
    LDD_OUTPUT="$(ldd "$CLIENT_BIN")"
    if printf '%s\n' "$LDD_OUTPUT" | grep -q 'not found'; then
        printf '%s\n' "$LDD_OUTPUT" >&2
        die "client binary has unresolved shared library dependencies"
    fi
    printf '%s\n' "$LDD_OUTPUT" | grep -q 'libQt6Core\.so' || die "client binary does not dynamically link libQt6Core.so (static Qt 6 is forbidden by LGPL v3 packaging)"
    log "Dynamic Qt 6 linkage verified"
else
    log "WARNING: ldd unavailable; skipping dynamic Qt linkage verification"
fi

# --- 4. Stage the relocatable /usr tree ---------------------------------------------------
APP_ROOT="$ROOTFS/usr/lib/$PACKAGE_NAME"
mkdir -p \
    "$ROOTFS/usr/bin" \
    "$APP_ROOT/lib" \
    "$APP_ROOT/plugins" \
    "$APP_ROOT/qml" \
    "$ROOTFS/usr/share/applications" \
    "$ROOTFS/usr/share/doc/$PACKAGE_NAME/licenses" \
    "$APP_ROOT/share/qtermwidget6/color-schemes" \
    "$APP_ROOT/share/qtermwidget6/kb-layouts"

install -m 0755 "$CLIENT_BIN" "$APP_ROOT/$CLIENT_BIN_NAME"
install -m 0755 "$DAEMON_BIN" "$APP_ROOT/$DAEMON_BIN_NAME"
install -m 0644 "$LINUX_DIR/packaging/oneagent.desktop" "$ROOTFS/usr/share/applications/oneagent.desktop"

ICON_SOURCE="$REPO_ROOT/docs/designs/brand/kit/png/app-icon-256.png"
[ -f "$ICON_SOURCE" ] || die "brand icon not found at $ICON_SOURCE"
for size in 16 24 32 48 64 128 256 512; do
    icon_png="$REPO_ROOT/docs/designs/brand/kit/png/app-icon-$size.png"
    if [ -f "$icon_png" ]; then
        install -D -m 0644 "$icon_png" "$ROOTFS/usr/share/icons/hicolor/${size}x${size}/apps/$BRAND_ICON_NAME"
    fi
done

install -m 0644 "$LINUX_DIR/NOTICE.md" "$ROOTFS/usr/share/doc/$PACKAGE_NAME/NOTICE.md"
for notice in "$LINUX_DIR/licenses/"*.txt; do
    [ -f "$notice" ] && install -m 0644 "$notice" "$ROOTFS/usr/share/doc/$PACKAGE_NAME/licenses/$(basename "$notice")"
done
for syslic in /usr/share/common-licenses/LGPL-3 /usr/share/common-licenses/GPL-3 /usr/share/common-licenses/GPL-2; do
    if [ -f "$syslic" ]; then cp "$syslic" "$ROOTFS/usr/share/doc/$PACKAGE_NAME/licenses/"; fi
done

# Bundle Qt 6 + QTermWidget shared libraries, plugins and QML modules.
copy_shared_libs() {
    local binary="$1"
    command -v ldd >/dev/null 2>&1 || return 0
    LD_LIBRARY_PATH="$APP_ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        ldd "$binary" 2>/dev/null | awk '/=> \// {print $3} /^[[:space:]]*\// {print $1}' | while IFS= read -r lib; do
        [ -n "$lib" ] && [ -f "$lib" ] || continue
        local base
        base="$(basename "$lib")"
        case "$base" in
            ld-linux*|libc.so*|libm.so*|libpthread.so*|libdl.so*|librt.so*|libresolv.so*|libnsl.so*|libutil.so*|linux-vdso*)
                continue ;;
            libGL.so*|libEGL.so*|libGLX.so*|libGLdispatch.so*|libOpenGL.so*|libGLESv2.so*|libGLESv1_CM.so*|libdrm.so*|libgbm.so*)
                # GL/EGL/DRM dispatch libraries are tightly coupled to the host's graphics
                # driver stack (Mesa/glvnd). Always resolve them from the target system.
                continue ;;
            libstdc++.so*|libgcc_s.so*)
                # The C++ runtime must match the host's graphics/LLVM stack (Mesa and
                # libLLVM load system libraries built against a newer libstdc++). The
                # package declares libstdc++6/libgcc-s1 dependencies instead of bundling.
                continue ;;
        esac
        [ -e "$APP_ROOT/lib/$base" ] || cp -L "$lib" "$APP_ROOT/lib/$base" 2>/dev/null || true
    done
}
log "Bundling shared libraries"
copy_shared_libs "$CLIENT_BIN"

QT_PLUGINS_DIR="${QT_PLUGINS_DIR:-}"
QT_QML_DIR="${QT_QML_DIR:-}"
if command -v qtpaths6 >/dev/null 2>&1; then
    [ -n "$QT_PLUGINS_DIR" ] || QT_PLUGINS_DIR="$(qtpaths6 --query QT_INSTALL_PLUGINS 2>/dev/null || true)"
    [ -n "$QT_QML_DIR" ] || QT_QML_DIR="$(qtpaths6 --query QT_INSTALL_QML 2>/dev/null || true)"
fi
if [ -z "$QT_PLUGINS_DIR" ] && command -v qmake6 >/dev/null 2>&1; then QT_PLUGINS_DIR="$(qmake6 -query QT_INSTALL_PLUGINS 2>/dev/null || true)"; fi
if [ -z "$QT_QML_DIR" ] && command -v qmake6 >/dev/null 2>&1; then QT_QML_DIR="$(qmake6 -query QT_INSTALL_QML 2>/dev/null || true)"; fi
[ -n "$QT_PLUGINS_DIR" ] && [ -d "$QT_PLUGINS_DIR" ] || die "Qt plugins directory not found; set QT_PLUGINS_DIR or run on a host with qtpaths6/qmake6"
[ -n "$QT_QML_DIR" ] && [ -d "$QT_QML_DIR" ] || die "Qt QML import directory not found; set QT_QML_DIR or run on a host with qtpaths6/qmake6"
log "Bundling Qt plugins from $QT_PLUGINS_DIR"
for plugin_dir in platforms platforminputcontexts platformthemes imageformats \
    xcbglintegrations wayland-shell-integration wayland-decoration-client \
    wayland-graphics-integration-client wayland-graphics-integration-server; do
    if [ -d "$QT_PLUGINS_DIR/$plugin_dir" ]; then
        mkdir -p "$APP_ROOT/plugins/$plugin_dir"
        cp -L "$QT_PLUGINS_DIR/$plugin_dir/"*.so "$APP_ROOT/plugins/$plugin_dir/" 2>/dev/null || true
    fi
done
log "Bundling QML modules from $QT_QML_DIR"
for qml_module in QtQuick QtQml; do
    if [ -d "$QT_QML_DIR/$qml_module" ]; then
        cp -R "$QT_QML_DIR/$qml_module" "$APP_ROOT/qml/" 2>/dev/null || true
    fi
done
if command -v find >/dev/null 2>&1 && command -v ldd >/dev/null 2>&1; then
    find "$APP_ROOT/plugins" "$APP_ROOT/qml" -type f -name '*.so*' 2>/dev/null | while IFS= read -r extra; do
        copy_shared_libs "$extra"
    done
    # Bundle transitive dependencies of copied libraries until convergence.
    for _pass in 1 2 3 4 5; do
        _libs_before="$(find "$APP_ROOT/lib" -maxdepth 1 -type f | wc -l | tr -d '[:space:]')"
        find "$APP_ROOT/lib" -maxdepth 1 -type f -name '*.so*' 2>/dev/null | while IFS= read -r extra; do
            copy_shared_libs "$extra"
        done
        _libs_after="$(find "$APP_ROOT/lib" -maxdepth 1 -type f | wc -l | tr -d '[:space:]')"
        if [ "$_libs_after" = "$_libs_before" ]; then
            break
        fi
    done
fi

verify_staged_shared_libs() {
    command -v ldd >/dev/null 2>&1 || return 0
    local missing=0 target ldd_out line soname
    local -a targets=("$APP_ROOT/$CLIENT_BIN_NAME")
    while IFS= read -r -d '' target; do
        targets+=("$target")
    done < <(find "$APP_ROOT/plugins" "$APP_ROOT/qml" "$APP_ROOT/lib" -type f -name '*.so*' -print0 2>/dev/null)
    for target in "${targets[@]}"; do
        ldd_out="$(LD_LIBRARY_PATH="$APP_ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd "$target" 2>/dev/null || true)"
        if printf '%s\n' "$ldd_out" | grep -q 'not found'; then
            printf '[linux-packages] ERROR: unresolved dependency in %s:\n' "$target" >&2
            printf '%s\n' "$ldd_out" | grep 'not found' >&2
            missing=1
        fi
    done
    if [ -f "$APP_ROOT/plugins/platforms/libqxcb.so" ]; then
        ldd_out="$(LD_LIBRARY_PATH="$APP_ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd "$APP_ROOT/plugins/platforms/libqxcb.so" 2>/dev/null || true)"
        while IFS= read -r line; do
            soname="$(printf '%s\n' "$line" | awk '{print $1}')"
            case "$soname" in
                libxcb.so*|libxcb-*.so*|libxkbcommon.so*|libxkbcommon-*.so*)
                    if [ ! -e "$APP_ROOT/lib/$soname" ]; then
                        printf '[linux-packages] ERROR: libqxcb.so dependency %s was not bundled into %s/lib\n' "$soname" "$APP_ROOT" >&2
                        missing=1
                    fi
                    ;;
            esac
        done <<< "$ldd_out"
    fi
    if [ "$missing" -ne 0 ]; then
        die "staged package has missing runtime shared libraries (ensure builder image deps such as xcb-util-cursor are installed)"
    fi
    log "Verified staged runtime dependencies (${#targets[@]} binaries/libraries)"
}
verify_staged_shared_libs

QTERMWIDGET_SCHEMES_DIR="${QTERMWIDGET_SCHEMES_DIR:-}"
if [ -z "$QTERMWIDGET_SCHEMES_DIR" ] && command -v pkg-config >/dev/null 2>&1; then
    QTERMWIDGET_SCHEMES_DIR="$(pkg-config --variable=prefix qtermwidget6 2>/dev/null || true)/share/qtermwidget6/color-schemes"
fi
schemes_found=0
for candidate in "$QTERMWIDGET_SCHEMES_DIR" \
    /usr/local/share/qtermwidget6/color-schemes \
    /usr/share/qtermwidget6/color-schemes; do
    if [ -n "$candidate" ] && [ -d "$candidate" ] && ls "$candidate"/*.colorscheme >/dev/null 2>&1; then
        cp -L "$candidate/"*.colorscheme "$APP_ROOT/share/qtermwidget6/color-schemes/" 2>/dev/null || true
        schemes_found=1
        log "Bundled QTermWidget color schemes from $candidate"
        parent="$(dirname "$candidate")"
        if [ -d "$parent/kb-layouts" ]; then
            cp -L "$parent/kb-layouts/"* "$APP_ROOT/share/qtermwidget6/kb-layouts/" 2>/dev/null || true
        fi
        break
    fi
done
[ "$schemes_found" -eq 1 ] || log "WARNING: QTermWidget color-schemes not found; set QTERMWIDGET_SCHEMES_DIR"

# Launcher: sets the bundled library/plugin/QML paths and execs the real binary.
cat > "$ROOTFS/usr/bin/oneagent-linux" <<EOF
#!/bin/sh
set -e
APP_ROOT="/usr/lib/$PACKAGE_NAME"
export LD_LIBRARY_PATH="\$APP_ROOT/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
export QT_PLUGIN_PATH="\$APP_ROOT/plugins\${QT_PLUGIN_PATH:+:\$QT_PLUGIN_PATH}"
export QML2_IMPORT_PATH="\$APP_ROOT/qml\${QML2_IMPORT_PATH:+:\$QML2_IMPORT_PATH}"
export QML_IMPORT_PATH="\$QML2_IMPORT_PATH"
exec "\$APP_ROOT/$CLIENT_BIN_NAME" "\$@"
EOF
chmod 0755 "$ROOTFS/usr/bin/oneagent-linux"

# Basic staging sanity checks.
[ -x "$ROOTFS/usr/bin/oneagent-linux" ] || die "launcher missing"
[ -x "$APP_ROOT/$CLIENT_BIN_NAME" ] || die "staged client missing"
[ -x "$APP_ROOT/$DAEMON_BIN_NAME" ] || die "staged daemon missing"
[ -f "$ROOTFS/usr/share/applications/oneagent.desktop" ] || die "desktop entry missing"

detect_min_glibc() {
    local max=""
    if command -v objdump >/dev/null 2>&1; then
        max="$(find "$ROOTFS" -type f \( -name '*.so*' -o -perm -u+x \) -print0 2>/dev/null | xargs -0 objdump -T 2>/dev/null | grep -oE 'GLIBC_[0-9]+\.[0-9]+' | sed 's/^GLIBC_//' | sort -Vu | tail -1 || true)"
    fi
    [ -n "$max" ] || max="2.31"
    printf '%s\n' "$max"
}
MIN_GLIBC="$(detect_min_glibc)"
log "Bundled files require glibc >= $MIN_GLIBC (external dependency)"
INSTALLED_SIZE_KB="$(du -sk "$ROOTFS" | awk '{print $1}')"

# --- 5. Build Debian package --------------------------------------------------------------
# Portable .deb writer used when dpkg-deb is not installed in the build container
# (for example glibc-2.28 manylinux/AlmaLinux images). Produces a standard ar archive
# with debian-binary, control.tar.xz and data.tar.xz members.
build_deb_with_ar() {
    local deb_root="$1" out="$2"
    command -v ar >/dev/null 2>&1 || die "ar not found; install binutils or dpkg-deb"
    local work="$WORK_DIR/deb-ar"
    rm -rf "$work"
    mkdir -p "$work"
    printf '2.0\n' > "$work/debian-binary"
    local ctrl_tar data_tar
    if command -v xz >/dev/null 2>&1; then
        ctrl_tar="control.tar.xz"
        data_tar="data.tar.xz"
        tar --owner=0 --group=0 --numeric-owner -C "$deb_root/DEBIAN" -cJf "$work/$ctrl_tar" .
        tar --owner=0 --group=0 --numeric-owner --exclude='./DEBIAN' -C "$deb_root" -cJf "$work/$data_tar" .
    else
        ctrl_tar="control.tar.gz"
        data_tar="data.tar.gz"
        tar --owner=0 --group=0 --numeric-owner -C "$deb_root/DEBIAN" -czf "$work/$ctrl_tar" .
        tar --owner=0 --group=0 --numeric-owner --exclude='./DEBIAN' -C "$deb_root" -czf "$work/$data_tar" .
    fi
    rm -f "$out"
    (cd "$work" && ar rcD "$out" debian-binary "$ctrl_tar" "$data_tar") || die "ar failed to create $out"
    [ -s "$out" ] || die "portable deb builder produced no output"
}

build_deb() {
    local deb_root="$WORK_DIR/debroot"
    cp -a "$ROOTFS" "$deb_root"
    mkdir -p "$deb_root/DEBIAN"
    cat > "$deb_root/DEBIAN/control" <<EOF
Package: $PACKAGE_NAME
Version: ${VERSION}-1
Section: utils
Priority: optional
Architecture: ${DEB_ARCH}
Maintainer: OneAgent Maintainers <noreply@github.com>
Installed-Size: ${INSTALLED_SIZE_KB}
Depends: libc6 (>= ${MIN_GLIBC}), libgcc-s1 | libgcc1, libstdc++6, libgl1, libegl1
Description: OneAgent local-first agent orchestration workbench
 OneAgent pairs a pure-Go local orchestration daemon with a native Qt 6 desktop
 workbench over local Unix-domain IPC. This package bundles the Qt 6 runtime,
 QTermWidget and required plugins dynamically (LGPL v3 / GPL-2.0-or-later notices
 are installed in /usr/share/doc/${PACKAGE_NAME}/).
EOF
    cat > "$deb_root/usr/share/doc/$PACKAGE_NAME/copyright" <<EOF
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: OneAgent
Source: https://github.com/realweng/$PACKAGE_NAME

Files: *
Copyright: OneAgent contributors
License: see installed NOTICE.md and licenses/ notices.

Bundled Qt 6 libraries are dynamically linked under LGPL-3.0-or-later.
Bundled QTermWidget is dynamically linked under GPL-2.0-or-later.
See NOTICE.md and licenses/ in this directory for details.
EOF
    (cd "$deb_root" && find . -type f ! -path './DEBIAN/*' -print0 | sort -z | xargs -0 md5sum > DEBIAN/md5sums)
    local out="$OUTPUT_DIR/${PACKAGE_NAME}_${VERSION}-1_${DEB_ARCH}.deb"
    rm -f "$out"
    log "Building Debian package: $out"
    # Use xz for the control and data members so older dpkg releases (e.g. UOS/Deepin
    # 20.x dpkg 1.19) can install the package; Ubuntu 24.04 dpkg-deb defaults to zstd.
    if command -v dpkg-deb >/dev/null 2>&1; then
        dpkg-deb --root-owner-group -Zxz --build "$deb_root" "$out" >/dev/null
    else
        log "dpkg-deb unavailable; building .deb with ar/tar fallback"
        build_deb_with_ar "$deb_root" "$out"
    fi
    if command -v dpkg-deb >/dev/null 2>&1; then
        dpkg-deb --info "$out" >/dev/null
        dpkg-deb --contents "$out" >/dev/null
    fi
    log "Created $out ($(file_size "$out") bytes, sha256 $(sha256_of "$out"))"
}

# --- 6. Build RPM package -----------------------------------------------------------------
build_rpm() {
    command -v rpmbuild >/dev/null 2>&1 || die "rpmbuild not found; install rpm-build or use --format deb"
    local rpm_top="$WORK_DIR/rpmbuild"
    mkdir -p "$rpm_top"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}
    local spec="$rpm_top/SPECS/${PACKAGE_NAME}.spec"
    local changelog_date
    changelog_date="$(LC_ALL=C date -u '+%a %b %d %Y')"
    cat > "$spec" <<EOF
%global debug_package %{nil}
%global __os_install_post %{nil}
Name:           $PACKAGE_NAME
Version:        $VERSION
Release:        1
Summary:        OneAgent local-first agent orchestration workbench
License:        OneAgent Project Notices AND LGPL-3.0-or-later AND GPL-2.0-or-later
URL:            https://github.com/realweng/$PACKAGE_NAME
BuildArch:      $RPM_ARCH
AutoReqProv:    no
Requires:       glibc >= $MIN_GLIBC
Requires:       libglvnd-egl, libglvnd-glx

%description
OneAgent pairs a pure-Go local orchestration daemon with a native Qt 6 desktop
workbench over local Unix-domain IPC. This package bundles the Qt 6 runtime,
QTermWidget and required plugins dynamically (LGPL v3 / GPL-2.0-or-later notices
are installed in /usr/share/doc/$PACKAGE_NAME/).

%install
rm -rf %{buildroot}
mkdir -p %{buildroot}
cp -a %{staged_root}/. %{buildroot}/

%files
%defattr(-,root,root,-)
/usr/bin/oneagent-linux
/usr/lib/$PACKAGE_NAME
/usr/share/applications/oneagent.desktop
/usr/share/icons/hicolor
/usr/share/doc/$PACKAGE_NAME

%changelog
* $changelog_date OneAgent Maintainers <noreply@github.com> - $VERSION-1
- Release $VERSION
EOF
    log "Building RPM package ($RPM_ARCH): $spec"
    rpmbuild -bb --quiet \
        --define "_topdir $rpm_top" \
        --define "staged_root $ROOTFS" \
        --target "$RPM_ARCH" \
        "$spec"
    local built="$rpm_top/RPMS/$RPM_ARCH/${PACKAGE_NAME}-${VERSION}-1.${RPM_ARCH}.rpm"
    [ -f "$built" ] || die "rpmbuild did not produce expected artifact: $built"
    local out="$OUTPUT_DIR/${PACKAGE_NAME}-${VERSION}-1.${RPM_ARCH}.rpm"
    rm -f "$out"
    cp "$built" "$out"
    if command -v rpm >/dev/null 2>&1; then
        rpm -qip "$out" >/dev/null
        rpm -qlp "$out" >/dev/null
    fi
    log "Created $out ($(file_size "$out") bytes, sha256 $(sha256_of "$out"))"
}

# --- 7. Build requested formats -----------------------------------------------------------
for fmt in "${FORMAT_LIST[@]}"; do
    case "$fmt" in
        deb) build_deb ;;
        rpm) build_rpm ;;
    esac
done
log "Done. Artifacts in $OUTPUT_DIR"
