#!/usr/bin/env bash
# build.sh — produce a runnable sumire.app via SwiftPM.
#
# Pipeline:
#   1. swift build (release by default) — the Xcode project is not used.
#   2. Stage build/Stage/sumire.app/Contents/{MacOS,Resources,Python}.
#   3. Write Info.plist + entitlements, ad-hoc sign from the inside out.
#
# Usage:
#   apps/sumire-mac/Scripts/build.sh              # Release build
#   apps/sumire-mac/Scripts/build.sh release      # Release build
#   apps/sumire-mac/Scripts/build.sh debug        # Debug build (dev bundle id)
#   apps/sumire-mac/Scripts/build.sh release --bare   # Skip Python embed
#
# Env overrides:
#   SUMIRE_BUILD_SKIP_PYTHON=1   # Debug only: build without the worker runtime
#   SUMIRE_NEXT_OUT=/path/out    # Final stage location
#   SUMIRE_PYTHON_EXPORT=/path   # Independent export from packaging/build-runtime.sh

set -euo pipefail

CONFIG=Release
BARE=0

for arg in "$@"; do
    case "$(echo "$arg" | tr '[:upper:]' '[:lower:]')" in
        release) CONFIG=Release ;;
        debug)   CONFIG=Debug ;;
        --bare)  BARE=1 ;;
        *) echo "error: unknown argument '$arg' (expected release|debug|--bare)" >&2; exit 2 ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$PROJECT_DIR/../.." && pwd)"
OUTPUT_DIR="${SUMIRE_NEXT_OUT:-$PROJECT_DIR/build/Stage}"
BUILD_DIR="$PROJECT_DIR/build"
SWIFT_BUILD_DIR="${SUMIRE_SPM_SCRATCH:-$PROJECT_DIR/.build}"

LIGHT_BLUE="\033[1;34m"
GREEN="\033[1;32m"
YELLOW="\033[1;33m"
RED="\033[1;31m"
RESET="\033[0m"

log()  { printf "${LIGHT_BLUE}[build.sh]${RESET} %s\n" "$*"; }
ok()   { printf "${GREEN}[build.sh]${RESET} %s\n" "$*"; }
warn() { printf "${YELLOW}[build.sh]${RESET} %s\n" "$*"; }
die()  { printf "${RED}[build.sh ERROR]${RESET} %s\n" "$*" >&2; exit 1; }

# --- Identity ---------------------------------------------------------------

if [ "$CONFIG" = "Debug" ]; then
    BUNDLE_ID="app.oriyu90.sumire.dev"
    DATA_ROOT_NAME="sumire-dev"
    SWIFT_CONFIG="debug"
else
    BUNDLE_ID="app.oriyu90.sumire"
    DATA_ROOT_NAME="sumire"
    SWIFT_CONFIG="release"
fi
APP_VERSION="0.1.0"
BUILD_NUMBER="12"
MINIMUM_MACOS="15.0"

# --- Swift build ------------------------------------------------------------

log "Building sumire ($CONFIG) with SwiftPM…"
mkdir -p "$BUILD_DIR"
swift build --package-path "$PROJECT_DIR" --scratch-path "$SWIFT_BUILD_DIR" -c "$SWIFT_CONFIG" >"$BUILD_DIR/swift-build.log" 2>&1 \
    || { tail -40 "$BUILD_DIR/swift-build.log" >&2; die "swift build failed; full log: $BUILD_DIR/swift-build.log"; }

BIN_PATH="$SWIFT_BUILD_DIR/$SWIFT_CONFIG/sumire"
[ -x "$BIN_PATH" ] || die "Expected executable at $BIN_PATH — check $BUILD_DIR/swift-build.log."
ok "Built $BIN_PATH"

# --- Stage ------------------------------------------------------------------
# The workspace may live on an SMB volume, where codesign rejects AppleDouble
# resource forks. Stage and sign on local storage, then copy the signed bundle
# to the output directory.

STAGED_APP="$OUTPUT_DIR/sumire.app"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sumire-stage.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
WORK_APP="$WORK_DIR/sumire.app"
CONTENTS="$WORK_APP/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"
PYTHON_DIR="$RESOURCES_DIR/Python"

log "Staging bundle in $WORK_APP"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$PYTHON_DIR"

cp "$BIN_PATH" "$MACOS_DIR/sumire"
chmod +x "$MACOS_DIR/sumire"
xattr -cr "$MACOS_DIR/sumire" 2>/dev/null || true
ok "  + Contents/MacOS/sumire"

# --- Info.plist -------------------------------------------------------------

INFO_PLIST="$CONTENTS/Info.plist"
cat >"$INFO_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>sumire</string>
	<key>CFBundleExecutable</key>
	<string>sumire</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>sumire</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$APP_VERSION</string>
	<key>CFBundleVersion</key>
	<string>$BUILD_NUMBER</string>
	<key>LSMinimumSystemVersion</key>
	<string>$MINIMUM_MACOS</string>
	<key>CFBundleIconName</key>
	<string>AppIcon</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSAppTransportSecurity</key>
	<dict>
		<key>NSAllowsArbitraryLoads</key>
		<true/>
	</dict>
	<key>NSHumanReadableCopyright</key>
	<string>Copyright © 2026 oriyu90. All rights reserved.</string>
	<key>NSSupportsAutomaticTermination</key>
	<false/>
	<key>NSSupportsSuddenTermination</key>
	<false/>
	<key>CFBundleURLTypes</key>
	<array>
		<dict>
			<key>CFBundleURLName</key>
			<string>$BUNDLE_ID.url</string>
			<key>CFBundleURLSchemes</key>
			<array>
				<string>sumireapp</string>
			</array>
		</dict>
	</array>
</dict>
</plist>
PLIST
ok "  + Contents/Info.plist ($BUNDLE_ID $APP_VERSION/$BUILD_NUMBER)"

# --- App icon ----------------------------------------------------------------

# macOS 26+ resolves the system light/dark appearance in Assets.car. The
# generated .icns provides the default icon on legacy OS and icon surfaces.
ICON_SOURCE="$PROJECT_DIR/Resources/AppIcon.icon"
ICON_LOG="$BUILD_DIR/actool.log"
log "Compiling the macOS app icon…"
/usr/bin/xcrun actool "$ICON_SOURCE" --compile "$RESOURCES_DIR" \
    --platform macosx --minimum-deployment-target "$MINIMUM_MACOS" \
    --app-icon AppIcon --output-partial-info-plist "$WORK_DIR/icon-info.plist" \
    --output-format human-readable-text --errors --warnings >"$ICON_LOG" 2>&1 \
    || die "Icon compilation failed. Select Xcode 26 or later with DEVELOPER_DIR. See $ICON_LOG."
[ -s "$RESOURCES_DIR/Assets.car" ] && [ -s "$RESOURCES_DIR/AppIcon.icns" ] \
    || die "actool did not produce the app icon assets. See $ICON_LOG."
ok "  + light/dark app icon and legacy fallback"

# --- Entitlements -----------------------------------------------------------

ENTITLEMENTS="$BUILD_DIR/sumire.entitlements"
cat >"$ENTITLEMENTS" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.app-sandbox</key>
	<false/>
</dict>
</plist>
PLIST
ok "  + entitlements"

# --- Python donor -----------------------------------------------------------

SKIP_PYTHON=0
if [ "$BARE" -eq 1 ] || [ -n "${SUMIRE_BUILD_SKIP_PYTHON:-}" ]; then
    SKIP_PYTHON=1
fi

if [ "$SKIP_PYTHON" -eq 1 ]; then
    [ "$CONFIG" = Debug ] || die 'A release build must embed Python'
    warn "Python embed skipped (SUMIRE_BUILD_SKIP_PYTHON or --bare). The worker cannot spawn."
else
    DONOR_APP="${SUMIRE_DONOR_APP:-}"
    if [ -n "$DONOR_APP" ] && [ "$CONFIG" != Debug ]; then
        die 'A release build cannot use an application donor'
    fi
    EXPORT_PYTHON="${SUMIRE_PYTHON_EXPORT:-$REPO_ROOT/packaging/_export}"
    if [ -n "$DONOR_APP" ]; then
        [ -d "$DONOR_APP/Contents/Resources/Python/cpython-3.11" ] || die "Python donor not found: $DONOR_APP"
        DONOR_PYTHON="$DONOR_APP/Contents/Resources/Python"
    elif [ -d "$EXPORT_PYTHON/cpython-3.11" ] || [ -d "$EXPORT_PYTHON/cpython@3.11.10" ]; then
        DONOR_PYTHON="$EXPORT_PYTHON"
    else
        die "No sumire-owned Python layer at $EXPORT_PYTHON and no SUMIRE_DONOR_APP. Run packaging/build-runtime.sh with a new export directory first."
    fi

    runtime_dir="$(find "$DONOR_PYTHON" -maxdepth 1 -type d \( -name 'cpython-3.11' -o -name 'cpython@3.11.10' \) | head -1)"
    [ -n "$runtime_dir" ] || die "No CPython 3.11 runtime under $DONOR_PYTHON"
    log "Embedding Python layers from $DONOR_PYTHON…"
    rm -rf "$PYTHON_DIR/cpython-3.11" "$PYTHON_DIR/framework-mlx-base"
    cp -R "$runtime_dir" "$PYTHON_DIR/cpython-3.11"
    ok "  + cpython-3.11"
    cp -R "$DONOR_PYTHON/framework-mlx-base" "$PYTHON_DIR/framework-mlx-base"
    ok "  + framework-mlx-base"
fi

# --- sumire Python package --------------------------------------------------
# Runs even for a bare build so the bundle layout stays identical.

log "Embedding sumire package, contracts and profiles…"
rm -rf "$RESOURCES_DIR/sumire" "$RESOURCES_DIR/contracts" "$RESOURCES_DIR/profiles"
mkdir -p "$RESOURCES_DIR/sumire"
while IFS= read -r -d '' rel; do
    rel="${rel#./}"
    case "$rel" in
        __pycache__/*|*/__pycache__/*|*.pyc|admin/*|eval/*|cluster/*|mcp/*|server.py|cli.py|__main__.py|oq.py) continue ;;
    esac
    mkdir -p "$RESOURCES_DIR/sumire/$(dirname "$rel")"
    cp "$REPO_ROOT/sumire/$rel" "$RESOURCES_DIR/sumire/$rel"
done < <(cd "$REPO_ROOT/sumire" && find . -name '*.py' -print0)
cp -R "$REPO_ROOT/contracts" "$RESOURCES_DIR/contracts"
cp -R "$REPO_ROOT/profiles" "$RESOURCES_DIR/profiles"
cp "$REPO_ROOT/LICENSE" "$REPO_ROOT/THIRD_PARTY_NOTICES.md" "$RESOURCES_DIR/"
ok "  + sumire, contracts, profiles"

# --- Localized resources ------------------------------------------------------
# Each Resources/<locale>.lproj folder is staged into Contents/Resources so
# AppLanguage.bundle can resolve Localizable.strings for the selected language.

log "Copying localized resources…"
lproj_count=0
for lproj_dir in "$PROJECT_DIR"/Resources/*.lproj; do
    [ -d "$lproj_dir" ] || continue
    cp -R "$lproj_dir" "$RESOURCES_DIR/"
    ok "  + $(basename "$lproj_dir")"
    lproj_count=$((lproj_count + 1))
done
if [ "$lproj_count" -eq 0 ]; then
    warn "No .lproj directories under $PROJECT_DIR/Resources — strings fall back to defaults."
fi

# --- Sign -------------------------------------------------------------------

log "Clearing extended attributes before signing…"
xattr -cr "$WORK_APP" 2>/dev/null || true

# Bytecode and console-script shims are regenerated at runtime and carry no
# signed code; dropping them keeps the bundle small and its file list stable.
rm -rf "$PYTHON_DIR/framework-mlx-base/bin"
find "$PYTHON_DIR" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true

# venv consoles point their pythonX.Y symlink at the uv-managed host runtime.
# Point it at the embedded runtime so the bundle has no external symlink.
FRAMEWORK_BIN="$PYTHON_DIR/framework-mlx-base/bin"
if [ -d "$FRAMEWORK_BIN" ]; then
    for link in "$FRAMEWORK_BIN"/python*; do
        [ -L "$link" ] || continue
        if [ "$(readlink "$link")" != "../../../cpython-3.11/bin/python3.11" ]; then
            rm -f "$link"
            ln -s ../../../cpython-3.11/bin/python3.11 "$link"
        fi
    done
    ok "  + framework python links point at the embedded runtime"
fi

# Sign every non-system Mach-O file inside the bundle. Skip symlinks and
# anything whose install name lives in /usr/lib or /System: those are OS
# copies that codesign refuses to sign and that the bundle should not ship.
signed=0
while IFS= read -r path; do
    [ -L "$path" ] && continue
    case "$(file -b "$path" 2>/dev/null || true)" in
        *Mach-O*) ;;
        *) continue ;;
    esac
    install_names="$(otool -D "$path" 2>/dev/null | tail -n +2; otool -L "$path" 2>/dev/null | tail -n +2 | awk '{print $1}')"
    if printf '%s\n' "$install_names" | grep -qE '^(/usr/lib/|/System/)'; then
        continue
    fi
    codesign --force --sign - "$path" >/dev/null 2>&1 || die "codesign failed for $path"
    signed=$((signed + 1))
done < <(find "$WORK_APP/Contents/Resources/Python" -type f \( -name '*.so' -o -name '*.dylib' -o -name '*.bundle' \) -print 2>/dev/null)
ok "  + signed $signed Mach-O files around the Python payload"

log "Signing app bundle (inside out)…"
codesign --force --sign - --entitlements "$ENTITLEMENTS" "$WORK_APP"
if ! verify_log="$(codesign --verify --strict --verbose=4 "$WORK_APP" 2>&1)"; then
    printf '%s\n' "$verify_log" > "$BUILD_DIR/codesign-verify.log"
    die "codesign --verify failed for $WORK_APP (see $BUILD_DIR/codesign-verify.log)"
fi
ok "  + signed and verified"

log "Copying signed bundle to $STAGED_APP…"
mkdir -p "$(dirname "$STAGED_APP")"
# Replace via rename so a locked or running old bundle on network storage
# does not break the staging step.
if [ -e "$STAGED_APP" ]; then
    OLD_APP="$STAGED_APP.old.$$"
    mv "$STAGED_APP" "$OLD_APP" 2>/dev/null || rm -rf "$STAGED_APP" || true
    rm -rf "$OLD_APP" 2>/dev/null || true
fi
ditto "$WORK_APP" "$STAGED_APP"
xattr -cr "$STAGED_APP" 2>/dev/null || true

# --- Done -------------------------------------------------------------------

ok "Done."
echo
echo "Bundle ready: $STAGED_APP"
echo "Bundle id:    $BUNDLE_ID"
echo "Data root:    ~/Library/Application Support/$DATA_ROOT_NAME"
echo
echo "To launch:"
echo "  open '$STAGED_APP'"
