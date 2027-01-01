#!/usr/bin/env bash
#
# Builds dist/OneAgent-<version>-macos-<arch>.dmg for the pure-native macOS client.
#
# Signing modes:
#   (default)                  ad-hoc codesign ("-"), suitable for local testing
#   --identity "<identity>"    Developer ID Application signing with hardened runtime
#   ONEAGENT_SIGN_IDENTITY     environment alternative for --identity
#
# Notarization toggle:
#   --notarize                 submit the DMG to Apple notarytool, wait, then staple/validate
#                              requires Developer ID signing (not ad-hoc) and notary credentials.
#   --keychain-profile <name>  notarytool keychain profile created with
#                              `xcrun notarytool store-credentials <name>`
#   ONEAGENT_NOTARY_PROFILE    environment alternative for --keychain-profile
#   APPLE_ID / APPLE_TEAM_ID / APPLE_APP_SPECIFIC_PASSWORD
#                              optional fallback when no keychain profile is set;
#                              values are never echoed or logged by this script.
#
# Other options:
#   --arch <arm64|x86_64>      target macOS architecture (default: host architecture)
#   --version <version>        override CFBundleShortVersionString and output filename version
#   --app-dir <path>           override the app bundle output path
#   --skip-bundle              reuse an existing dist/OneAgent.app
#   --output <path>            override the output DMG path
#   -h, --help                 show this help
#
# Secrets policy: credentials are never printed or written to logs. Prefer the
# keychain profile flow so no secret appears in the process environment either.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$MACOS_DIR/../.." && pwd)"
INFO_PLIST="$MACOS_DIR/Resources/Info.plist"
APP_DIR="${ONEAGENT_APP_DIR:-$REPO_ROOT/dist/OneAgent.app}"
ARCH="$(uname -m)"
VERSION_OVERRIDE="${VERSION:-}"

SIGN_IDENTITY="${ONEAGENT_SIGN_IDENTITY:-}"
NOTARIZE=0
NOTARY_PROFILE="${ONEAGENT_NOTARY_PROFILE:-}"
SKIP_BUNDLE=0
OUTPUT_DMG=""

usage() {
  sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'
}

log() {
  printf '[build_dmg] %s\n' "$*"
}

die() {
  printf '[build_dmg] error: %s\n' "$*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ad-hoc)
      SIGN_IDENTITY="-"
      shift
      ;;
    --identity)
      [[ $# -ge 2 && -n "$2" ]] || die "--identity requires a value"
      SIGN_IDENTITY="$2"
      shift 2
      ;;
    --notarize)
      NOTARIZE=1
      shift
      ;;
    --keychain-profile)
      [[ $# -ge 2 && -n "$2" ]] || die "--keychain-profile requires a value"
      NOTARY_PROFILE="$2"
      shift 2
      ;;
    --arch)
      [[ $# -ge 2 && -n "$2" ]] || die "--arch requires a value"
      ARCH="$2"
      shift 2
      ;;
    --version)
      [[ $# -ge 2 && -n "$2" ]] || die "--version requires a value"
      VERSION_OVERRIDE="$2"
      shift 2
      ;;
    --app-dir)
      [[ $# -ge 2 && -n "$2" ]] || die "--app-dir requires a path"
      APP_DIR="$2"
      shift 2
      ;;
    --skip-bundle)
      SKIP_BUNDLE=1
      shift
      ;;
    --output)
      [[ $# -ge 2 && -n "$2" ]] || die "--output requires a path"
      OUTPUT_DMG="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown argument: $1 (use --help)"
      ;;
  esac
done

case "$ARCH" in
  arm64|x86_64) ;;
  *) die "unsupported macOS architecture: $ARCH (expected arm64 or x86_64)" ;;
esac

if [[ -n "$VERSION_OVERRIDE" && ! "$VERSION_OVERRIDE" =~ ^[A-Za-z0-9._+-]+$ ]]; then
  die "invalid version string: $VERSION_OVERRIDE"
fi

if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="-"
fi

if [[ "$NOTARIZE" == "1" ]]; then
  [[ "$SIGN_IDENTITY" != "-" ]] || die "--notarize requires --identity or ONEAGENT_SIGN_IDENTITY (Developer ID Application), not ad-hoc"
  if [[ -z "$NOTARY_PROFILE" ]]; then
    if [[ -z "${APPLE_ID:-}" || -z "${APPLE_TEAM_ID:-}" || -z "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
      die "--notarize requires --keychain-profile / ONEAGENT_NOTARY_PROFILE (recommended), or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_SPECIFIC_PASSWORD"
    fi
  fi
fi

VERSION="$VERSION_OVERRIDE"
if [[ -z "$VERSION" ]]; then
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST" 2>/dev/null || true)"
fi
if [[ -z "$VERSION" ]]; then
  VERSION="0.0.0"
fi

if [[ -z "$OUTPUT_DMG" ]]; then
  OUTPUT_DMG="$REPO_ROOT/dist/OneAgent-${VERSION}-macos-${ARCH}.dmg"
fi
mkdir -p "$(dirname "$OUTPUT_DMG")"

if [[ "$SKIP_BUNDLE" == "1" ]]; then
  [[ -d "$APP_DIR" ]] || die "--skip-bundle set but $APP_DIR does not exist"
  log "reusing existing app bundle: $APP_DIR"
else
  log "assembling app bundle for $ARCH..."
  bash "$SCRIPT_DIR/bundle_app.sh" --arch "$ARCH" --app-dir "$APP_DIR" --version "$VERSION"
fi

if ! lipo -archs "$APP_DIR/Contents/MacOS/OneAgent" | grep -qw "$ARCH"; then
  die "app bundle architecture mismatch (expected $ARCH): $APP_DIR"
fi

# Signing: ad-hoc by default, or Developer ID Application with hardened runtime.
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  log "signing app with ad-hoc identity (-)"
  codesign --force --deep --sign - "$APP_DIR"
else
  log "signing embedded daemon and app with Developer ID identity"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" \
    "$APP_DIR/Contents/Helpers/oneagent"
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" \
    "$APP_DIR"
fi

log "verifying app code signature..."
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

STAGE_DIR="$(mktemp -d /tmp/oa-dmg.XXXXXX)"
cleanup() {
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

log "staging DMG contents..."
ditto "$APP_DIR" "$STAGE_DIR/OneAgent.app"
ln -s /Applications "$STAGE_DIR/Applications"

rm -f "$OUTPUT_DMG"
log "creating DMG: $OUTPUT_DMG"
hdiutil create -volname "OneAgent ${VERSION}" -srcfolder "$STAGE_DIR" -ov -format UDZO "$OUTPUT_DMG" >/dev/null
hdiutil verify "$OUTPUT_DMG" >/dev/null

if [[ "$SIGN_IDENTITY" != "-" ]]; then
  log "signing DMG image..."
  codesign --force --sign "$SIGN_IDENTITY" --timestamp "$OUTPUT_DMG"
  codesign --verify --strict --verbose=2 "$OUTPUT_DMG"
fi

if [[ "$NOTARIZE" == "1" ]]; then
  log "submitting DMG to Apple notary service (may take several minutes)..."
  if [[ -n "$NOTARY_PROFILE" ]]; then
    xcrun notarytool submit "$OUTPUT_DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  else
    # Fallback credentials are passed directly to notarytool and never echoed/logged.
    xcrun notarytool submit "$OUTPUT_DMG" \
      --apple-id "$APPLE_ID" \
      --team-id "$APPLE_TEAM_ID" \
      --password "$APPLE_APP_SPECIFIC_PASSWORD" \
      --wait
  fi
  log "stapling notarization ticket..."
  xcrun stapler staple "$OUTPUT_DMG"
  xcrun stapler validate "$OUTPUT_DMG"
fi

SHA256="$(shasum -a 256 "$OUTPUT_DMG" | awk '{print $1}')"
SIZE_BYTES="$(wc -c < "$OUTPUT_DMG" | tr -d ' ')"
log "DMG: $OUTPUT_DMG"
log "size_bytes: $SIZE_BYTES"
log "sha256: $SHA256"
log "signing: $([[ "$SIGN_IDENTITY" == "-" ]] && echo ad-hoc || echo 'Developer ID')"
log "notarized: $([[ "$NOTARIZE" == "1" ]] && echo yes || echo no)"
