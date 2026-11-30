#!/usr/bin/env bash
# Notarizes and staples build/ContourEQ.app, rebuilds the Sparkle .zip from the stapled app,
# packages a signed .dmg, notarizes and staples the .dmg, and verifies Gatekeeper acceptance.
#
# Authentication (provide either option):
#   1. Stored notarytool keychain profile:
#        NOTARY_KEYCHAIN_PROFILE=<profile-name>
#   2. App Store Connect API key:
#        APPLE_NOTARY_KEY_PATH=/path/to/AuthKey_XXXX.p8
#        APPLE_NOTARY_KEY_ID=<key-id>
#        APPLE_NOTARY_ISSUER_ID=<issuer-uuid>
#
# Optional:
#   CONTOUREQ_APP            Path to .app bundle (default: build/ContourEQ.app)
#   CONTOUREQ_VERSION        Version string (default: CFBundleShortVersionString in Info.plist)
#   CONTOUREQ_SIGN_MODE      Passed to package-dmg.sh (default: developer-id)
#   CONTOUREQ_SIGN_IDENTITY  Passed to package-dmg.sh (optional)
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

readonly APP_NAME="ContourEQ"
APP="${CONTOUREQ_APP:-build/${APP_NAME}.app}"

if [[ ! -d "$APP" ]]; then
    echo "error: app bundle not found at '$APP'" >&2
    exit 1
fi

VERSION="${CONTOUREQ_VERSION:-}"
if [[ -z "$VERSION" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist" 2>/dev/null || echo "0.1.0")"
fi

AUTH_ARGS=()
if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
    AUTH_ARGS=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
elif [[ -n "${APPLE_NOTARY_KEY_PATH:-}" && -n "${APPLE_NOTARY_KEY_ID:-}" && -n "${APPLE_NOTARY_ISSUER_ID:-}" ]]; then
    if [[ ! -f "$APPLE_NOTARY_KEY_PATH" ]]; then
        echo "error: APPLE_NOTARY_KEY_PATH does not exist: '$APPLE_NOTARY_KEY_PATH'" >&2
        exit 1
    fi
    AUTH_ARGS=(
        --key "$APPLE_NOTARY_KEY_PATH"
        --key-id "$APPLE_NOTARY_KEY_ID"
        --issuer "$APPLE_NOTARY_ISSUER_ID"
    )
else
    echo "error: configure NOTARY_KEYCHAIN_PROFILE or APPLE_NOTARY_KEY_PATH + APPLE_NOTARY_KEY_ID + APPLE_NOTARY_ISSUER_ID" >&2
    exit 1
fi

ZIP_PATH="build/${APP_NAME}-${VERSION}.zip"
DMG_PATH="build/${APP_NAME}-${VERSION}.dmg"

echo "==> Verifying codesign on $APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> Archiving $APP for app notarization"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_PATH"

echo "==> Submitting $ZIP_PATH to Apple notary service"
xcrun notarytool submit "$ZIP_PATH" "${AUTH_ARGS[@]}" --wait

echo "==> Stapling notarization ticket to $APP"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

echo "==> Packaging signed DMG and re-creating Sparkle ZIP from stapled $APP"
CONTOUREQ_APP="$APP" \
CONTOUREQ_VERSION="$VERSION" \
CONTOUREQ_SIGN_MODE="${CONTOUREQ_SIGN_MODE:-developer-id}" \
CONTOUREQ_SIGN_IDENTITY="${CONTOUREQ_SIGN_IDENTITY:-}" \
    ./scripts/package-dmg.sh

echo "==> Submitting $DMG_PATH to Apple notary service"
xcrun notarytool submit "$DMG_PATH" "${AUTH_ARGS[@]}" --wait

echo "==> Stapling notarization ticket to $DMG_PATH"
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"

echo "==> Verifying Gatekeeper assessments"
spctl --assess --type execute -vvv "$APP"
spctl --assess --type open --context context:primary-signature -vvv "$DMG_PATH"

echo "Notarized and verified:"
echo "  App: $APP"
echo "  ZIP: $ZIP_PATH"
echo "  DMG: $DMG_PATH"
