#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

BUILD_TMP=".harness/build-tester-tmp"
SCRATCH_PATH=".harness/swift-tester-build"
APP_BUNDLE="dist/DrinkCamTester.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

mkdir -p "$BUILD_TMP" "$SCRATCH_PATH"
export TMPDIR="$REPO_ROOT/$BUILD_TMP"

swift build -c release --scratch-path "$SCRATCH_PATH" --product DrinkCamTester
BIN_DIR="$(swift build -c release --scratch-path "$SCRATCH_PATH" --show-bin-path)"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$BIN_DIR/DrinkCamTester" "$MACOS_DIR/DrinkCamTester"
cp -R "resources/Models/mobileclip2_s2_image.mlmodelc" "$RES_DIR/mobileclip2_s2_image.mlmodelc"
cp "resources/Models/drink_prompts.json" "$RES_DIR/drink_prompts.json"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>DrinkCamTester</string>
    <key>CFBundleIdentifier</key>
    <string>com.hydratemac.camtester</string>
    <key>CFBundleName</key>
    <string>DrinkCamTester</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSCameraUsageDescription</key>
    <string>Live webcam test for local MobileCLIP2-S2 drinking detection.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_BUNDLE" 2>&1 | sed "s|$REPO_ROOT/||g"
codesign --verify --deep --strict "$APP_BUNDLE"
echo "Built: $APP_BUNDLE"
