#!/usr/bin/env bash
# make-dmg.sh — create a distributable DMG from the staged sumire.app.
#
# Output:
#   dist/sumire-<version>-arm64.dmg
#   dist/sumire-<version>-arm64.dmg.sha256
#
# Usage:
#   apps/sumire-mac/Scripts/make-dmg.sh [--version VERSION]
#
# Env:
#   SUMIRE_STAGED_APP=/path/to/sumire.app   # Override staged app location
#   SUMIRE_DMG_OUT_DIR=/path/to/dir         # Override output directory

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$PROJECT_DIR/../.." && pwd)"

OUTPUT_DIR="${SUMIRE_DMG_OUT_DIR:-$PROJECT_DIR/dist}"
STAGED_APP="${SUMIRE_STAGED_APP:-$PROJECT_DIR/build/Stage/sumire.app}"
VERSION="${SUMIRE_VERSION:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --version) [ "$#" -ge 2 ] || { echo 'error: --version requires a value' >&2; exit 2; }; VERSION="$2"; shift 2 ;;
        *) echo "error: unknown argument '$1'" >&2; exit 2 ;;
    esac
done

if [ -z "$VERSION" ] && [ -f "$STAGED_APP/Contents/Info.plist" ]; then
    VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$STAGED_APP/Contents/Info.plist" 2>/dev/null || echo "")
fi
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$ ]] || { echo 'error: invalid release version' >&2; exit 2; }

DMG_NAME="sumire-${VERSION}-arm64.dmg"
DMG_PATH="$OUTPUT_DIR/$DMG_NAME"
SHA_PATH="$DMG_PATH.sha256"

LIGHT_BLUE="\033[1;34m"
GREEN="\033[1;32m"
RED="\033[1;31m"
RESET="\033[0m"

log() { printf "${LIGHT_BLUE}[make-dmg.sh]${RESET} %s\n" "$*"; }
ok()  { printf "${GREEN}[make-dmg.sh]${RESET} %s\n" "$*"; }
die() { printf "${RED}[make-dmg.sh ERROR]${RESET} %s\n" "$*" >&2; exit 1; }

[ -d "$STAGED_APP" ] || die "Staged app not found at $STAGED_APP. Run build.sh first."
BUNDLE_INFO="$STAGED_APP/Contents/Info.plist"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$BUNDLE_INFO")" = app.oriyu90.sumire ] || die 'A release app is required'
BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUNDLE_INFO")"
[ "${VERSION%%-*}" = "$BUNDLE_VERSION" ] || die 'Artifact and app versions disagree'
[ -x "$STAGED_APP/Contents/Resources/Python/cpython-3.11/bin/python3.11" ] || die 'The independent Python runtime is missing'
/usr/bin/codesign --verify --strict "$STAGED_APP" || die 'Staged app failed signature verification'

log "Creating DMG: $DMG_NAME"
mkdir -p "$OUTPUT_DIR"
[ ! -e "$DMG_PATH" ] && [ ! -e "$SHA_PATH" ] || die 'Output already exists; use a new candidate directory'
STAGING_DIR="$(mktemp -d "$OUTPUT_DIR/.sumire-dmg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

log "Copying sumire.app to staging…"
ditto "$STAGED_APP" "$STAGING_DIR/sumire.app"

log "Adding /Applications link…"
ln -s /Applications "$STAGING_DIR/Applications"

log "Creating UDZO image…"
hdiutil create \
    -volname "sumire $VERSION" \
    -srcfolder "$STAGING_DIR" \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH" >/dev/null \
    || die "hdiutil create failed"

log "Verifying DMG…"
hdiutil verify "$DMG_PATH" >/dev/null || die "hdiutil verify failed"

log "Writing SHA-256 checksum…"
( cd "$OUTPUT_DIR" && shasum -a 256 "$DMG_NAME" > "$(basename "$SHA_PATH")" &&
  shasum -a 256 -c "$(basename "$SHA_PATH")" >/dev/null ) || die 'checksum verification failed'

ok "DMG created: $DMG_PATH"
ok "SHA-256:    $SHA_PATH"
echo
echo "SHA-256: $(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
echo "Size: $(du -h "$DMG_PATH" | awk '{print $1}')"
