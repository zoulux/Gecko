#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

mkdir -p "$ROOT_DIR/.build/tests"

CORE_SOURCES=()
while IFS= read -r file; do
    CORE_SOURCES+=("$file")
done < <(find "$ROOT_DIR/Sources/GeckoCore" -name "*.swift" | sort)

echo "==> Compiling GeckoCore (-enable-testing) & test runner..."
swiftc -swift-version 5 -target arm64-apple-macosx15.0 -Onone -enable-testing \
    -emit-library -static -emit-module \
    -module-name GeckoCore \
    -emit-module-path "$ROOT_DIR/.build/tests/GeckoCore.swiftmodule" \
    -o "$ROOT_DIR/.build/tests/libGeckoCore.a" \
    "${CORE_SOURCES[@]}"

swiftc -swift-version 5 -target arm64-apple-macosx15.0 -Onone \
    -I "$ROOT_DIR/.build/tests" \
    "$ROOT_DIR/.build/tests/libGeckoCore.a" \
    "$ROOT_DIR/Tests/StandaloneTestMain.swift" \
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
    -o "$ROOT_DIR/.build/tests/GeckoTestRunner"

echo "==> Compiling vision_ocr.swift CLI helper for script integration test..."
swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 \
    "$ROOT_DIR/scripts/vision_ocr.swift" \
    -framework Vision -framework AppKit -framework ImageIO \
    -o "$ROOT_DIR/.build/tests/vision_ocr"

echo "==> Running Gecko automated test suite..."
GECKO_VISION_BIN="$ROOT_DIR/.build/tests/vision_ocr" "$ROOT_DIR/.build/tests/GeckoTestRunner"
