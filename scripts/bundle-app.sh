#!/usr/bin/env bash
# Builds ContourEQ, embeds Sparkle.framework (and app icon if present), writes Info.plist,
# and signs build/ContourEQ.app inside-out.
#
# Environment variables:
#   CONTOUREQ_VERSION        CFBundleShortVersionString (default: 0.1.0)
#   CONTOUREQ_BUILD          CFBundleVersion (default: 1)
#   CONTOUREQ_SIGN_MODE      dev (default) | developer-id | adhoc
#   CONTOUREQ_SIGN_IDENTITY  Explicit signing identity SHA-1 or name override (or "-" for adhoc)
#   CONTOUREQ_ARCHS          native (default) | universal
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

readonly PRODUCT="ContourEQ"
readonly APP_NAME="ContourEQ"
readonly BUNDLE_ID="com.nodelike.contoureq"
readonly APP="build/${APP_NAME}.app"
# Remembers the chosen dev certificate so the signature, and with it the TCC grant, survives rebuilds.
readonly IDENTITY_FILE="build/.signing-identity"
readonly SPARKLE_FEED_URL="https://github.com/nodelike/contoureq/releases/latest/download/appcast.xml"
readonly SPARKLE_PUBLIC_ED_KEY="vBf9PadCQq1N6+nJBqCWK7mHISGNz3e7y6KxAykS9wk="

VERSION="${CONTOUREQ_VERSION:-0.1.0}"
BUILD_NUMBER="${CONTOUREQ_BUILD:-1}"
SIGN_MODE="${CONTOUREQ_SIGN_MODE:-dev}"
ARCHS="${CONTOUREQ_ARCHS:-native}"

case "$SIGN_MODE" in
    dev|developer-id|adhoc) ;;
    *)
        echo "error: invalid CONTOUREQ_SIGN_MODE '$SIGN_MODE' (expected dev, developer-id, or adhoc)" >&2
        exit 1
        ;;
esac

case "$ARCHS" in
    native)
        BUILD_ARGS=(-c release --product "$PRODUCT")
        ;;
    universal)
        BUILD_ARGS=(-c release --arch arm64 --arch x86_64 --product "$PRODUCT")
        ;;
    *)
        echo "error: invalid CONTOUREQ_ARCHS '$ARCHS' (expected native or universal)" >&2
        exit 1
        ;;
esac

swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

locate_sparkle_framework() {
    if [[ -d "$BIN_DIR/Sparkle.framework" ]]; then
        printf '%s\n' "$BIN_DIR/Sparkle.framework"
        return 0
    fi

    local found
    found="$(find .build/artifacts -type d -name "Sparkle.framework" -path "*/macos-*" 2>/dev/null | head -n 1 || true)"
    if [[ -n "$found" ]]; then
        printf '%s\n' "$found"
        return 0
    fi

    found="$(find .build/artifacts -type d -name "Sparkle.framework" 2>/dev/null | head -n 1 || true)"
    if [[ -n "$found" ]]; then
        printf '%s\n' "$found"
        return 0
    fi

    return 1
}

SPARKLE_SRC="$(locate_sparkle_framework || true)"
if [[ -z "$SPARKLE_SRC" || ! -d "$SPARKLE_SRC" ]]; then
    echo "error: could not locate Sparkle.framework in '$BIN_DIR' or '.build/artifacts'" >&2
    exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/$PRODUCT" "$APP/Contents/MacOS/$APP_NAME"
ditto "$SPARKLE_SRC" "$APP/Contents/Frameworks/Sparkle.framework"

# Ensure the executable resolves @rpath/Sparkle.framework from Contents/Frameworks.
if ! otool -l "$APP/Contents/MacOS/$APP_NAME" | grep -A2 "cmd LC_RPATH" | grep -Fq "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/$APP_NAME"
fi

ICON_PLIST_ENTRY=""
if [[ -f "brand/AppIcon.icns" ]]; then
    cp "brand/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
    ICON_PLIST_ENTRY=$'    <key>CFBundleIconFile</key>\n    <string>AppIcon</string>'
else
    echo "warning: brand/AppIcon.icns not found; building without custom app icon" >&2
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
${ICON_PLIST_ENTRY}
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>${APP_NAME} captures system audio to apply ultra-low-latency 10-band equalization before sending it to your output device.</string>
    <key>SUFeedURL</key>
    <string>${SPARKLE_FEED_URL}</string>
    <key>SUPublicEDKey</key>
    <string>${SPARKLE_PUBLIC_ED_KEY}</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

# SHA-1 hashes of usable (not revoked or expired) codesigning certificates matching a prefix.
valid_identities() {
    local prefix="$1"
    security find-identity -v -p codesigning 2>/dev/null |
        awk -v pat="\"${prefix}" 'index($0, pat) && !/CSSMERR/ { print $2 }' || true
}

IDENTITY="${CONTOUREQ_SIGN_IDENTITY:-}"
case "$SIGN_MODE" in
    adhoc)
        IDENTITY="-"
        ;;
    dev)
        if [[ -z "$IDENTITY" ]]; then
            AVAILABLE="$(valid_identities "Apple Development:")"
            if [[ -s "$IDENTITY_FILE" ]]; then
                SAVED_IDENTITY="$(tr -d '[:space:]' < "$IDENTITY_FILE")"
                if [[ -n "$SAVED_IDENTITY" ]] && grep -qxF "$SAVED_IDENTITY" <<<"$AVAILABLE"; then
                    IDENTITY="$SAVED_IDENTITY"
                fi
            fi
            if [[ -z "$IDENTITY" ]]; then
                IDENTITY="${AVAILABLE%%$'\n'*}"
            fi
        fi
        if [[ -z "$IDENTITY" ]]; then
            echo "warning: no Apple Development identity; signing ad hoc, so macOS asks for audio permission again after each rebuild" >&2
            IDENTITY="-"
        fi
        ;;
    developer-id)
        if [[ -z "$IDENTITY" ]]; then
            AVAILABLE="$(valid_identities "Developer ID Application:")"
            IDENTITY="${AVAILABLE%%$'\n'*}"
        fi
        if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
            echo "error: CONTOUREQ_SIGN_MODE=developer-id requires a valid 'Developer ID Application:' certificate" >&2
            exit 1
        fi
        ;;
esac

ENTITLEMENTS="build/${APP_NAME}.entitlements"
cat > "$ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key>
    <true/>
</dict>
</plist>
PLIST
plutil -lint "$ENTITLEMENTS"

SPARKLE_DIR="$APP/Contents/Frameworks/Sparkle.framework"
SPARKLE_VER="$SPARKLE_DIR/Versions/B"

if [[ "$IDENTITY" != "-" ]]; then
    SIGN_FLAGS=(--force --options runtime --sign "$IDENTITY")
    if [[ "$SIGN_MODE" == "developer-id" ]]; then
        SIGN_FLAGS+=(--timestamp)
    fi

    # Strict inside-out signing order required for Sparkle 2 + Apple notarization.
    if [[ -e "$SPARKLE_VER/XPCServices/Installer.xpc" ]]; then
        codesign "${SIGN_FLAGS[@]}" "$SPARKLE_VER/XPCServices/Installer.xpc"
    fi
    if [[ -e "$SPARKLE_VER/XPCServices/Downloader.xpc" ]]; then
        codesign "${SIGN_FLAGS[@]}" --preserve-metadata=entitlements "$SPARKLE_VER/XPCServices/Downloader.xpc"
    fi
    if [[ -e "$SPARKLE_VER/Autoupdate" ]]; then
        codesign "${SIGN_FLAGS[@]}" "$SPARKLE_VER/Autoupdate"
    fi
    if [[ -e "$SPARKLE_VER/Updater.app" ]]; then
        codesign "${SIGN_FLAGS[@]}" "$SPARKLE_VER/Updater.app"
    fi
    codesign "${SIGN_FLAGS[@]}" "$SPARKLE_DIR"
    codesign "${SIGN_FLAGS[@]}" --entitlements "$ENTITLEMENTS" "$APP"

    if [[ "$SIGN_MODE" == "dev" ]]; then
        printf '%s\n' "$IDENTITY" > "$IDENTITY_FILE"
    fi
else
    # Ad-hoc inside-out signing for unsigned local/CI smoke checks.
    if [[ -e "$SPARKLE_VER/XPCServices/Installer.xpc" ]]; then
        codesign --force --sign - "$SPARKLE_VER/XPCServices/Installer.xpc"
    fi
    if [[ -e "$SPARKLE_VER/XPCServices/Downloader.xpc" ]]; then
        codesign --force --sign - --preserve-metadata=entitlements "$SPARKLE_VER/XPCServices/Downloader.xpc"
    fi
    if [[ -e "$SPARKLE_VER/Autoupdate" ]]; then
        codesign --force --sign - "$SPARKLE_VER/Autoupdate"
    fi
    if [[ -e "$SPARKLE_VER/Updater.app" ]]; then
        codesign --force --sign - "$SPARKLE_VER/Updater.app"
    fi
    codesign --force --sign - "$SPARKLE_DIR"
    codesign --force --sign - "$APP"
fi

codesign --verify --deep --strict --verbose=2 "$APP"
echo "Built $APP (version ${VERSION}, build ${BUILD_NUMBER}, sign=${SIGN_MODE}, archs=${ARCHS})"
