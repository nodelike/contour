#!/usr/bin/env bash
# Packages build/ContourEQ.app into:
#   - build/ContourEQ-<version>.zip  (Sparkle archive)
#   - build/ContourEQ-<version>.dmg  (compressed UDZO disk image with Finder layout)
#
# Environment variables:
#   CONTOUREQ_APP                 Path to .app bundle (default: build/ContourEQ.app)
#   CONTOUREQ_VERSION             Version string (default: CFBundleShortVersionString in Info.plist)
#   CONTOUREQ_SIGN_MODE           developer-id to sign DMG with Developer ID (optional)
#   CONTOUREQ_SIGN_IDENTITY       Explicit codesign identity for DMG (optional)
#   CONTOUREQ_SKIP_FINDER_LAYOUT  Set to 1 to skip Finder AppleScript layout styling
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

readonly APP_NAME="ContourEQ"
readonly VOLUME_NAME="ContourEQ"
APP="${CONTOUREQ_APP:-build/${APP_NAME}.app}"

if [[ ! -d "$APP" ]]; then
    echo "error: app bundle not found at '$APP' (run ./scripts/bundle-app.sh first)" >&2
    exit 1
fi

VERSION="${CONTOUREQ_VERSION:-}"
if [[ -z "$VERSION" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist" 2>/dev/null || echo "0.1.0")"
fi

SIGN_MODE="${CONTOUREQ_SIGN_MODE:-}"
DMG_IDENTITY="${CONTOUREQ_SIGN_IDENTITY:-}"

mkdir -p build
ZIP_PATH="build/${APP_NAME}-${VERSION}.zip"
DMG_PATH="build/${APP_NAME}-${VERSION}.dmg"

# 1. Create Sparkle-compatible ZIP archive (preserves resource forks, symlinks, and bundle metadata).
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_PATH"
echo "Created $ZIP_PATH"

# 2. Stage DMG contents in an isolated temp directory.
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/contoureq-dmg.XXXXXX")"
STAGE_DIR="$WORK_DIR/stage"
RW_DMG="$WORK_DIR/${APP_NAME}-rw.dmg"
DEV_NODE=""

cleanup() {
    if [[ -n "$DEV_NODE" ]]; then
        hdiutil detach "$DEV_NODE" >/dev/null 2>&1 || hdiutil detach -force "$DEV_NODE" >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$STAGE_DIR"
ditto "$APP" "$STAGE_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGE_DIR/Applications"

BG_FILE=""
if [[ -f "brand/dmg-background.png" && -f "brand/dmg-background@2x.png" ]]; then
    mkdir -p "$STAGE_DIR/.background"
    if command -v tiffutil >/dev/null 2>&1 && tiffutil -cathidpicheck "brand/dmg-background.png" "brand/dmg-background@2x.png" -out "$STAGE_DIR/.background/background.tiff" >/dev/null 2>&1; then
        BG_FILE="background.tiff"
    else
        cp "brand/dmg-background@2x.png" "$STAGE_DIR/.background/background.png"
        BG_FILE="background.png"
    fi
elif [[ -f "brand/dmg-background@2x.png" ]]; then
    mkdir -p "$STAGE_DIR/.background"
    cp "brand/dmg-background@2x.png" "$STAGE_DIR/.background/background.png"
    BG_FILE="background.png"
elif [[ -f "brand/dmg-background.png" ]]; then
    mkdir -p "$STAGE_DIR/.background"
    cp "brand/dmg-background.png" "$STAGE_DIR/.background/background.png"
    BG_FILE="background.png"
else
    echo "warning: brand/dmg-background*.png not found; creating DMG without background image" >&2
fi

HAS_VOL_ICON=0
if [[ -f "brand/AppIcon.icns" ]]; then
    cp "brand/AppIcon.icns" "$STAGE_DIR/.VolumeIcon.icns"
    HAS_VOL_ICON=1
else
    echo "warning: brand/AppIcon.icns not found; creating DMG without custom volume icon" >&2
fi

STAGE_MB="$(du -sm "$STAGE_DIR" | awk '{ print $1 }')"
DMG_SIZE_MB=$((STAGE_MB + 32))

hdiutil create \
    -volname "$VOLUME_NAME" \
    -srcfolder "$STAGE_DIR" \
    -size "${DMG_SIZE_MB}m" \
    -ov \
    -format UDRW \
    -fs HFS+ \
    "$RW_DMG" >/dev/null

ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
DEV_NODE="$(awk '/^\/dev\// { print $1; exit }' <<<"$ATTACH_OUT")"
MOUNT_DIR="$(awk -F'\t' '/\/Volumes\// { print $NF; exit }' <<<"$ATTACH_OUT")"

if [[ -z "$DEV_NODE" || -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR" ]]; then
    echo "error: failed to mount read-write DMG '$RW_DMG'" >&2
    exit 1
fi

if [[ "$HAS_VOL_ICON" -eq 1 ]]; then
    if command -v SetFile >/dev/null 2>&1; then
        SetFile -a C "$MOUNT_DIR" || true
    elif xcrun --find SetFile >/dev/null 2>&1; then
        xcrun SetFile -a C "$MOUNT_DIR" || true
    fi
fi

# 3. Apply Finder window geometry (660x400, app at 180,210, Applications at 480,210) when GUI Finder is active.
apply_finder_layout() {
    local bg_clause=""
    if [[ -n "$BG_FILE" ]]; then
        bg_clause="set background picture of opts to file \".background:${BG_FILE}\""
    fi

    osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "${VOLUME_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {100, 100, 760, 500}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 128
        ${bg_clause}
        set position of item "${APP_NAME}.app" of container window to {180, 210}
        set position of item "Applications" of container window to {480, 210}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
}

if [[ "${CONTOUREQ_SKIP_FINDER_LAYOUT:-0}" != "1" ]] && pgrep -x Finder >/dev/null 2>&1; then
    apply_finder_layout >/dev/null 2>&1 &
    OSA_PID=$!
    WAIT_COUNT=0
    while kill -0 "$OSA_PID" 2>/dev/null; do
        if [[ "$WAIT_COUNT" -ge 40 ]]; then
            kill "$OSA_PID" 2>/dev/null || true
            echo "warning: Finder DMG layout timed out; continuing with default layout" >&2
            break
        fi
        sleep 0.5
        WAIT_COUNT=$((WAIT_COUNT + 1))
    done
    if ! wait "$OSA_PID" 2>/dev/null; then
        echo "warning: Finder DMG layout skipped (no interactive GUI session); continuing" >&2
    fi
else
    echo "info: Finder GUI unavailable or skipped; continuing without custom Finder window layout" >&2
fi

sync

DETACHED=0
for _ in 1 2 3 4 5; do
    if hdiutil detach "$DEV_NODE" >/dev/null 2>&1; then
        DETACHED=1
        break
    fi
    sleep 1
done
if [[ "$DETACHED" -ne 1 ]]; then
    hdiutil detach -force "$DEV_NODE" >/dev/null
fi
DEV_NODE=""

rm -f "$DMG_PATH"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null

# 4. Sign the final DMG when Developer ID or an explicit signing identity is requested.
if [[ -z "$DMG_IDENTITY" && "$SIGN_MODE" == "developer-id" ]]; then
    DMG_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null |
        awk '/"Developer ID Application:/ && !/CSSMERR/ { print $2; exit }' || true)"
    if [[ -z "$DMG_IDENTITY" ]]; then
        echo "error: CONTOUREQ_SIGN_MODE=developer-id requires a valid 'Developer ID Application:' certificate" >&2
        exit 1
    fi
fi

if [[ -n "$DMG_IDENTITY" && "$DMG_IDENTITY" != "-" ]]; then
    codesign --force --timestamp --sign "$DMG_IDENTITY" "$DMG_PATH"
    codesign --verify --verbose=2 "$DMG_PATH"
fi

echo "Created $DMG_PATH"
