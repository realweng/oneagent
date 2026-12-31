#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$MACOS_DIR/../.." && pwd)"

DAEMON_BIN="$REPO_ROOT/bin/darwin/oneagent"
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
  echo "[bundle_app] building darwin/arm64 CGO_ENABLED=0 oneagent daemon..."
  (cd "$REPO_ROOT" && make build-darwin)
fi

echo "[bundle_app] building Swift 6 pure-native release binary (OneAgentApp)..."
swift build -c release --package-path "$MACOS_DIR"

SWIFT_BIN_DIR="$(swift build -c release --show-bin-path --package-path "$MACOS_DIR")"
SWIFT_BIN="$SWIFT_BIN_DIR/OneAgentApp"
if [[ ! -x "$SWIFT_BIN" ]]; then
  echo "error: Swift executable not found at $SWIFT_BIN" >&2
  exit 1
fi

APP_DIR="$REPO_ROOT/dist/OneAgent.app"
CONTENTS_DIR="$APP_DIR/Contents"
rm -rf "$APP_DIR"
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Helpers" "$CONTENTS_DIR/Resources"

cp "$SWIFT_BIN" "$CONTENTS_DIR/MacOS/OneAgent"
chmod 0755 "$CONTENTS_DIR/MacOS/OneAgent"

cp "$DAEMON_BIN" "$CONTENTS_DIR/Helpers/oneagent"
chmod 0755 "$CONTENTS_DIR/Helpers/oneagent"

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
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

echo "[bundle_app] applying ad-hoc codesign for Apple Silicon..."
codesign --force --deep --sign - "$APP_DIR"

echo "[bundle_app] assembled pure-native bundle: $APP_DIR"
du -sh "$APP_DIR"
