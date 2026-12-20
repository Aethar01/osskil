#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Osskil"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
DMG_PATH="$BUILD_DIR/$APP_NAME.dmg"
NOTARIZE=false
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
BUNDLE_ARGS=()

for arg in "$@"; do
    case "$arg" in
        --notarize)
            NOTARIZE=true
            ;;
        --notary-profile=*)
            NOTARIZE=true
            NOTARY_PROFILE="${arg#--notary-profile=}"
            ;;
        *)
            BUNDLE_ARGS+=("$arg")
            ;;
    esac
done

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

if [[ "$NOTARIZE" == true ]]; then
    BUNDLE_ARGS+=("--timestamp")
fi

"$ROOT_DIR/scripts/bundle.sh" "${BUNDLE_ARGS[@]}"

submit_notarization() {
    local target="$1"
    if [[ -n "$NOTARY_PROFILE" ]]; then
        xcrun notarytool submit "$target" --keychain-profile "$NOTARY_PROFILE" --wait
    elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
        xcrun notarytool submit "$target" \
            --apple-id "$APPLE_ID" \
            --password "$APPLE_APP_PASSWORD" \
            --team-id "$APPLE_TEAM_ID" \
            --wait
    else
        echo "Notarization requested, but neither --notary-profile nor APPLE_ID/APPLE_APP_PASSWORD/APPLE_TEAM_ID is set." >&2
        exit 1
    fi
}

if [[ "$NOTARIZE" == true ]]; then
    echo "==> Notarizing and stapling $APP_BUNDLE..."
    APP_ZIP="$STAGE_DIR/$APP_NAME.zip"
    ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$APP_ZIP"
    submit_notarization "$APP_ZIP"
    xcrun stapler staple "$APP_BUNDLE"
    rm -f "$APP_ZIP"
fi

echo "==> Creating DMG at $DMG_PATH..."
cp -R "$APP_BUNDLE" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"

rm -f "$DMG_PATH"
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

if [[ "$NOTARIZE" == true ]]; then
    echo "==> Notarizing and stapling $DMG_PATH..."
    submit_notarization "$DMG_PATH"
    xcrun stapler staple "$DMG_PATH"
fi

echo "==> Created: $DMG_PATH"
