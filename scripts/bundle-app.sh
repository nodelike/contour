#!/usr/bin/env bash
# Builds the release app and assembles a signed build/Contour.app.
# Set CONTOUR_SIGN_IDENTITY to a certificate hash (or "-") to choose the signature.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

readonly PRODUCT="Contour"
readonly APP_NAME="Contour"
readonly BUNDLE_ID="com.nodelike.contour"
readonly APP="build/${APP_NAME}.app"
# Remembers the chosen certificate so the signature, and with it the TCC grant, survives rebuilds.
readonly IDENTITY_FILE="build/.signing-identity"

swift build -c release --product "$PRODUCT"
BIN_DIR="$(swift build -c release --product "$PRODUCT" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$PRODUCT" "$APP/Contents/MacOS/$APP_NAME"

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
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>${APP_NAME} captures system audio to apply ultra-low-latency 10-band equalization before sending it to your output device.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

# SHA-1 hashes of the usable (not revoked or expired) Apple Development certificates.
valid_identities() {
    security find-identity -v -p codesigning 2>/dev/null |
        awk '/"Apple Development:/ && !/CSSMERR/ { print $2 }' || true
}

IDENTITY="${CONTOUR_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    AVAILABLE="$(valid_identities)"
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

if [[ -n "$IDENTITY" && "$IDENTITY" != "-" ]]; then
    # The hardened runtime needs the audio-input entitlement to capture audio.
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
    codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
    printf '%s\n' "$IDENTITY" > "$IDENTITY_FILE"
else
    echo "warning: no Apple Development identity; signing ad hoc, so macOS asks for audio permission again after each rebuild" >&2
    codesign --force --sign - "$APP"
fi

codesign --verify --deep --strict "$APP"
echo "Built $APP"
