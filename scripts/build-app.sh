#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

BUILD_TMP="$REPO_ROOT/.harness/build-app-tmp"
APP_BUNDLE="$REPO_ROOT/dist/HydrateMac.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

mkdir -p "$BUILD_TMP"
export TMPDIR="$BUILD_TMP"

echo "[1/4] Building HydrateApp (release)..."
swift build -c release --product HydrateApp
BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BIN_DIR/HydrateApp"
if [ ! -x "$EXECUTABLE" ]; then
  echo "Missing built executable: $EXECUTABLE" >&2
  exit 1
fi

echo "[2/4] Compiling Metal shaders..."
xcrun -sdk macosx metal -c src/HydrateCore/Shaders/WaterShaders.metal -o "$BUILD_TMP/WaterShaders.air"
xcrun -sdk macosx metallib "$BUILD_TMP/WaterShaders.air" -o "$BUILD_TMP/default.metallib"

echo "[3/4] Assembling dist/HydrateMac.app..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$EXECUTABLE" "$MACOS_DIR/HydrateApp"
cp "$REPO_ROOT/resources/Info.plist" "$CONTENTS/Info.plist"
cp "$BUILD_TMP/default.metallib" "$RES_DIR/default.metallib"
cp "$REPO_ROOT/src/HydrateCore/Shaders/WaterShaders.metal" "$RES_DIR/WaterShaders.metal"
cp -R "$REPO_ROOT/resources/Models/yolo11n.mlmodelc" "$RES_DIR/yolo11n.mlmodelc"

# Copy SwiftPM resource bundles if emitted alongside release binary
for bundle in "$BIN_DIR"/*.bundle; do
  if [ -d "$bundle" ]; then
    cp -R "$bundle" "$RES_DIR/"
  fi
done

echo "[4/4] Ad-hoc signing and verifying..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Built and verified: $APP_BUNDLE"
ls -la "$MACOS_DIR" "$RES_DIR"
