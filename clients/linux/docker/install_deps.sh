#!/usr/bin/env bash
# Install and/or verify AlmaLinux 8 / EPEL 8 packaging and runtime dependencies
# inside quay.io/pypa/manylinux_2_28_{x86_64,aarch64} builder containers.
# This is the single source of truth shared by Dockerfile.manylinux_2_28 and
# .github/workflows/release.yml.
set -euo pipefail

QT_SOURCE_DEPS=0
VERIFY_ONLY=0
CLEAN_CACHE=0

usage() {
    cat <<'EOF'
Usage: install_deps.sh [options]

Options:
  --qt-source-deps   Also install packages needed to compile Qt 6.8.3 from source (arm64)
  --verify-only      Verify required packages, rpmbuild, and shared libraries without dnf
  --clean            Clean dnf caches after installing (for Docker image layers)
  -h, --help         Show this help
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --qt-source-deps) QT_SOURCE_DEPS=1 ;;
        --verify-only) VERIFY_ONLY=1 ;;
        --clean) CLEAN_CACHE=1 ;;
        -h|--help) usage; exit 0 ;;
        *)
            printf '[oneagent-deps] ERROR: unknown option: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

RUNTIME_PACKAGES=(
    rpm-build
    xcb-util-cursor
    xcb-util-wm
    xcb-util-image
    xcb-util-keysyms
    xcb-util-renderutil
    libxkbcommon-x11
    gtk3
)

QT_SOURCE_PACKAGES=(
    make
    which
    perl
    pkgconf-pkg-config
    bison
    flex
    fontconfig-devel
    freetype-devel
    libX11-devel
    libXext-devel
    libXfixes-devel
    libXrandr-devel
    libXrender-devel
    libXcomposite-devel
    libXdamage-devel
    libXcursor-devel
    libXinerama-devel
    libXi-devel
    libXtst-devel
    libSM-devel
    libICE-devel
    libX11-xcb
    libxcb-devel
    xcb-util-devel
    xcb-util-image-devel
    xcb-util-keysyms-devel
    xcb-util-renderutil-devel
    xcb-util-wm-devel
    xcb-util-cursor-devel
    libxkbcommon-devel
    libxkbcommon-x11-devel
    libxshmfence-devel
    mesa-libGL-devel
    mesa-libEGL-devel
    libglvnd-devel
)

REQUIRED_LIBS=(
    libxcb-cursor.so.0
    libxcb-icccm.so.4
    libxcb-image.so.0
    libxcb-keysyms.so.1
    libxcb-render-util.so.0
    libxcb-util.so.1
    libxkbcommon-x11.so.0
    libgtk-3.so.0
)

PACKAGES=("${RUNTIME_PACKAGES[@]}")
if [ "$QT_SOURCE_DEPS" -eq 1 ]; then
    PACKAGES+=("${QT_SOURCE_PACKAGES[@]}")
fi

verify_deps() {
    local missing=0
    local pkg lib ld_cache
    for pkg in "${PACKAGES[@]}"; do
        if ! rpm -q "$pkg" >/dev/null 2>&1; then
            printf '[oneagent-deps] MISSING package: %s\n' "$pkg" >&2
            missing=1
        fi
    done
    if ! command -v rpmbuild >/dev/null 2>&1; then
        printf '[oneagent-deps] MISSING command: rpmbuild\n' >&2
        missing=1
    fi
    ld_cache="$(ldconfig -p 2>/dev/null || true)"
    for lib in "${REQUIRED_LIBS[@]}"; do
        if ! printf '%s\n' "$ld_cache" | grep -Fq "$lib"; then
            printf '[oneagent-deps] MISSING shared library: %s\n' "$lib" >&2
            missing=1
        fi
    done
    if [ "$missing" -ne 0 ]; then
        return 1
    fi
    printf '[oneagent-deps] OK: %d packages and %d required libraries verified\n' \
        "${#PACKAGES[@]}" "${#REQUIRED_LIBS[@]}"
}

if [ "$VERIFY_ONLY" -eq 1 ]; then
    verify_deps
    exit 0
fi

# Install build/runtime libraries from AlmaLinux 8 (glibc 2.28) so every bundled
# shared library remains compatible with UOS/Deepin 20.x and Debian 10+.
# xcb-util-cursor comes from EPEL 8 (enabled in quay.io/pypa/manylinux_2_28_*).
dnf install -y --setopt=install_weak_deps=False "${PACKAGES[@]}"
ldconfig

if [ "$CLEAN_CACHE" -eq 1 ]; then
    dnf clean all
    rm -rf /var/cache/dnf
fi

verify_deps
