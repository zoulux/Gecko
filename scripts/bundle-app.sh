#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

MODE="${1:-release}"
APP_NAME="Gecko"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"

OPT_FLAGS=("-O" "-whole-module-optimization")
if [[ "$MODE" == "debug" ]]; then
    OPT_FLAGS=("-Onone" "-g")
fi

mkdir -p "$DIST_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

ALL_APP_SOURCES=()
while IFS= read -r file; do
    ALL_APP_SOURCES+=("$file")
done < <(find "$ROOT_DIR/Sources/GeckoCore" -name "*.swift" | sort)

echo "==> [1/4] Compiling Gecko ($MODE)..."
mkdir -p "$ROOT_DIR/.build/$MODE"

swiftc -swift-version 5 -target arm64-apple-macosx15.0 "${OPT_FLAGS[@]}" \
    -emit-library -static -emit-module \
    -module-name GeckoCore \
    -emit-module-path "$ROOT_DIR/.build/$MODE/GeckoCore.swiftmodule" \
    -o "$ROOT_DIR/.build/$MODE/libGeckoCore.a" \
    "${ALL_APP_SOURCES[@]}"

swiftc -swift-version 5 -target arm64-apple-macosx15.0 "${OPT_FLAGS[@]}" \
    -I "$ROOT_DIR/.build/$MODE" \
    "$ROOT_DIR/.build/$MODE/libGeckoCore.a" \
    "$ROOT_DIR/Sources/GeckoApp/main.swift" \
    -framework AppKit \
    -framework SwiftUI \
    -framework ScreenCaptureKit \
    -framework Vision \
    -framework CoreImage \
    -framework Carbon \
    -framework ApplicationServices \
    -framework UserNotifications \
    -framework ServiceManagement \
    -framework AVFoundation \
    -framework AVKit \
    -framework CoreMedia \
    -framework Translation \
    -framework NaturalLanguage \
    -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "==> [2/4] Bundling Info.plist, AppIcon.icns & compiling Swift Vision OCR script helper..."
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
cp "$ROOT_DIR/scripts/vision_ocr.swift" "$APP_BUNDLE/Contents/Resources/vision_ocr.swift"
chmod +x "$APP_BUNDLE/Contents/Resources/vision_ocr.swift"

swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 \
    "$ROOT_DIR/scripts/vision_ocr.swift" \
    -framework Vision -framework AppKit -framework ImageIO \
    -o "$APP_BUNDLE/Contents/MacOS/vision_ocr"

echo "==> [3/4] Applying stable ad-hoc codesign (com.gecko.snipaste)..."
codesign --force --deep --sign - --identifier "com.gecko.snipaste" "$APP_BUNDLE"

if [[ "${GECKO_INSTALL:-0}" == "1" && "${GECKO_NO_INSTALL:-0}" != "1" ]]; then
    INSTALL_DIR="/Applications"
    if [[ ! -w "$INSTALL_DIR" ]]; then
        INSTALL_DIR="$HOME/Applications"
        mkdir -p "$INSTALL_DIR"
    fi
    DEST_BUNDLE="$INSTALL_DIR/$APP_NAME.app"
    rm -rf "$DEST_BUNDLE"
    mv "$APP_BUNDLE" "$DEST_BUNDLE"
    echo "==> [4/4] Installed $APP_NAME.app to Applications: $DEST_BUNDLE"
else
    echo "==> [4/4] Gecko.app ready at: $APP_BUNDLE"
fi
