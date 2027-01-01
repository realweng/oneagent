#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$MACOS_DIR/../.." && pwd)"

ARCH="$(uname -m)"
VERSION_OVERRIDE="${VERSION:-}"
APP_DIR="${ONEAGENT_APP_DIR:-$REPO_ROOT/dist/OneAgent.app}"

usage() {
  cat <<'EOF'
Usage: bundle_app.sh [--arch arm64|x86_64] [--version <version>] [--app-dir <path>]

Builds the self-contained OneAgent.app bundle for the requested macOS
architecture (default: host architecture) and embeds the matching Go daemon.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch)
      [[ $# -ge 2 && -n "$2" ]] || { echo "error: --arch requires a value" >&2; exit 1; }
      ARCH="$2"
      shift 2
      ;;
    --version)
      [[ $# -ge 2 && -n "$2" ]] || { echo "error: --version requires a value" >&2; exit 1; }
      VERSION_OVERRIDE="$2"
      shift 2
      ;;
    --app-dir)
      [[ $# -ge 2 && -n "$2" ]] || { echo "error: --app-dir requires a value" >&2; exit 1; }
      APP_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1 (use --help)" >&2
      exit 1
      ;;
  esac
done

case "$ARCH" in
  arm64) GOARCH="arm64" ;;
  x86_64) GOARCH="amd64" ;;
  *) echo "error: unsupported macOS architecture: $ARCH (expected arm64 or x86_64)" >&2; exit 1 ;;
esac

if [[ -n "$VERSION_OVERRIDE" && ! "$VERSION_OVERRIDE" =~ ^[A-Za-z0-9._+-]+$ ]]; then
  echo "error: invalid version string: $VERSION_OVERRIDE" >&2
  exit 1
fi

DAEMON_BIN="$REPO_ROOT/bin/darwin/$GOARCH/oneagent"
INFO_PLIST="$MACOS_DIR/Resources/Info.plist"
CORE_RES="$MACOS_DIR/Sources/OneAgentCore/Resources"

if [[ -f "$REPO_ROOT/docs/designs/brand/kit/macos/OneAgent.icns" ]]; then
  ICNS_SRC="$REPO_ROOT/docs/designs/brand/kit/macos/OneAgent.icns"
elif [[ -f "$REPO_ROOT/docs/designs/brand/kit/OneAgent.icns" ]]; then
  ICNS_SRC="$REPO_ROOT/docs/designs/brand/kit/OneAgent.icns"
else
  echo "error: OneAgent.icns not found under docs/designs/brand/kit/" >&2
  exit 1
fi

if [[ ! -x "$DAEMON_BIN" ]]; then
  echo "[bundle_app] building darwin/$GOARCH CGO_ENABLED=0 oneagent daemon..."
  (cd "$REPO_ROOT" && make build-darwin DARWIN_ARCH="$ARCH" VERSION="${VERSION_OVERRIDE:-0.1.0-dev}")
fi

echo "[bundle_app] building Swift 6 pure-native release binary (OneAgentApp, $ARCH)..."
HOST_ARCH="$(uname -m)"
SWIFT_BUILD_ARGS=(-c release --package-path "$MACOS_DIR")
if [[ "$ARCH" != "$HOST_ARCH" ]]; then
  SWIFT_BUILD_ARGS+=(--triple "${ARCH}-apple-macosx15.0")
fi
swift build "${SWIFT_BUILD_ARGS[@]}"

SWIFT_BIN_DIR="$(swift build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"
SWIFT_BIN="$SWIFT_BIN_DIR/OneAgentApp"
if [[ ! -x "$SWIFT_BIN" ]]; then
  echo "error: Swift executable not found at $SWIFT_BIN" >&2
  exit 1
fi

CONTENTS_DIR="$APP_DIR/Contents"
rm -rf "$APP_DIR"
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Helpers" "$CONTENTS_DIR/Resources"

cp "$SWIFT_BIN" "$CONTENTS_DIR/MacOS/OneAgent"
chmod 0755 "$CONTENTS_DIR/MacOS/OneAgent"

cp "$DAEMON_BIN" "$CONTENTS_DIR/Helpers/oneagent"
chmod 0755 "$CONTENTS_DIR/Helpers/oneagent"

if ! lipo -archs "$CONTENTS_DIR/MacOS/OneAgent" | grep -qw "$ARCH"; then
  echo "error: Swift client architecture mismatch (expected $ARCH)" >&2
  exit 1
fi
if ! lipo -archs "$CONTENTS_DIR/Helpers/oneagent" | grep -qw "$ARCH"; then
  echo "error: Go daemon architecture mismatch (expected $ARCH)" >&2
  exit 1
fi

cp "$ICNS_SRC" "$CONTENTS_DIR/Resources/OneAgent.icns"
cp "$CORE_RES/tray-template-16.png" "$CONTENTS_DIR/Resources/tray-template-16.png"
cp "$CORE_RES/tray-template-32.png" "$CONTENTS_DIR/Resources/tray-template-32.png"
cp -R "$CORE_RES/en.lproj" "$CONTENTS_DIR/Resources/en.lproj"
cp -R "$CORE_RES/zh-Hans.lproj" "$CONTENTS_DIR/Resources/zh-Hans.lproj"
for b in "$SWIFT_BIN_DIR"/*.bundle; do
  if [[ -d "$b" ]]; then
    cp -R "$b" "$CONTENTS_DIR/Resources/"
  fi
done
cp "$INFO_PLIST" "$CONTENTS_DIR/Info.plist"
if [[ -n "$VERSION_OVERRIDE" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION_OVERRIDE" "$CONTENTS_DIR/Info.plist"
fi
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

echo "[bundle_app] applying ad-hoc codesign for $ARCH..."
codesign --force --deep --sign - "$APP_DIR"

echo "[bundle_app] assembled pure-native bundle: $APP_DIR"
du -sh "$APP_DIR"
