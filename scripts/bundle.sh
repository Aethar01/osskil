#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Osskil"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
FRAMEWORKS_DIR="$CONTENTS/Frameworks"
GGML_DIR="$FRAMEWORKS_DIR/ggml"
RESOURCES_DIR="$CONTENTS/Resources"

INSTALL_TO_APPLICATIONS=false
SIGN_IDENTITY=""

for arg in "$@"; do
    case "$arg" in
        --install) INSTALL_TO_APPLICATIONS=true ;;
        --adhoc) SIGN_IDENTITY="-" ;;
        --sign=*) SIGN_IDENTITY="${arg#--sign=}" ;;
        *)
            echo "Unknown argument: $arg" >&2
            echo "Usage: $0 [--install] [--adhoc] [--sign=\"Identity Name\"]" >&2
            exit 1
            ;;
    esac
done

echo "==> Building release binary..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
if [[ ! -x "$BIN_PATH" ]]; then
    echo "Release binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$GGML_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"

echo "==> Generating AppIcon.icns..."
ICONSET_TMP="$(mktemp -d)/AppIcon.iconset"
swift "$ROOT_DIR/scripts/generate-icon.swift" "$ICONSET_TMP"
iconutil -c icns "$ICONSET_TMP" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$(dirname "$ICONSET_TMP")"

echo "==> Bundling whisper.cpp, parakeet & ggml libraries..."
WHISPER_PREFIX="$(brew --prefix whisper-cpp)"
GGML_PREFIX="$(brew --prefix ggml)"

cp -L "$WHISPER_PREFIX/lib/libwhisper.1.dylib" "$FRAMEWORKS_DIR/libwhisper.1.dylib"
cp -L "$WHISPER_PREFIX/lib/libparakeet.1.dylib" "$FRAMEWORKS_DIR/libparakeet.1.dylib"
cp -L "$GGML_PREFIX/lib/libggml.1.dylib" "$FRAMEWORKS_DIR/libggml.1.dylib"
cp -L "$GGML_PREFIX/lib/libggml-base.1.dylib" "$FRAMEWORKS_DIR/libggml-base.1.dylib"
chmod u+w "$FRAMEWORKS_DIR"/*.dylib

# Bundle Metal/BLAS/CPU ggml backend plugins
for plugin in "$GGML_PREFIX"/libexec/libggml-*.so; do
    [[ -f "$plugin" ]] || continue
    base="$(basename "$plugin")"
    cp -L "$plugin" "$GGML_DIR/$base"
    chmod u+w "$GGML_DIR/$base"
done

echo "==> Rewriting dylib install names to @rpath..."
install_name_tool -id "@rpath/libwhisper.1.dylib" "$FRAMEWORKS_DIR/libwhisper.1.dylib"
install_name_tool -id "@rpath/libparakeet.1.dylib" "$FRAMEWORKS_DIR/libparakeet.1.dylib"
install_name_tool -id "@rpath/libggml.1.dylib" "$FRAMEWORKS_DIR/libggml.1.dylib"
install_name_tool -id "@rpath/libggml-base.1.dylib" "$FRAMEWORKS_DIR/libggml-base.1.dylib"

rewrite_deps() {
    local target="$1"
    for dep in $(otool -L "$target" | awk 'NR>1 {print $1}' | grep -E '/opt/homebrew/.*lib(whisper|parakeet|ggml).*\.dylib' || true); do
        local name
        name="$(basename "$dep")"
        install_name_tool -change "$dep" "@rpath/$name" "$target"
    done
}

rewrite_deps "$MACOS_DIR/$APP_NAME"
rewrite_deps "$FRAMEWORKS_DIR/libwhisper.1.dylib"
rewrite_deps "$FRAMEWORKS_DIR/libparakeet.1.dylib"
rewrite_deps "$FRAMEWORKS_DIR/libggml.1.dylib"
rewrite_deps "$FRAMEWORKS_DIR/libggml-base.1.dylib"
for plugin in "$GGML_DIR"/*.so; do
    [[ -f "$plugin" ]] || continue
    rewrite_deps "$plugin"
    install_name_tool -add_rpath "@loader_path/.." "$plugin" 2>/dev/null || true
done

# Ensure the app binary resolves @rpath from Contents/Frameworks
install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/$APP_NAME" 2>/dev/null || true

if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development:|Developer ID Application:/ {print $2; exit}' || true)"
    if [[ -z "$SIGN_IDENTITY" ]]; then
        SIGN_IDENTITY="-"
    fi
fi

echo "==> Code signing with identity: $SIGN_IDENTITY"
for lib in "$GGML_DIR"/*.so "$FRAMEWORKS_DIR"/*.dylib; do
    [[ -f "$lib" ]] || continue
    codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$lib"
done

codesign --force \
    --sign "$SIGN_IDENTITY" \
    --entitlements "$ROOT_DIR/Resources/Osskil.entitlements" \
    --options runtime \
    --timestamp=none \
    "$APP_BUNDLE"

codesign --verify --deep --strict "$APP_BUNDLE"
echo "==> Built & verified: $APP_BUNDLE"

if [[ "$INSTALL_TO_APPLICATIONS" == true ]]; then
    echo "==> Installing to /Applications/$APP_NAME.app..."
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
    echo "==> Installed: /Applications/$APP_NAME.app"
fi
