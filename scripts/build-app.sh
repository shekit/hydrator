#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

BUILD_TMP=".harness/build-app-tmp"
SCRATCH_PATH=".harness/swift-release-build"
APP_BUNDLE="dist/Hydrator.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

mkdir -p "$BUILD_TMP" "$SCRATCH_PATH"
export TMPDIR="$REPO_ROOT/$BUILD_TMP"

echo "[1/4] Building Hydrator (release)..."
swift build -c release --scratch-path "$SCRATCH_PATH" --product HydrateApp
BIN_DIR="$(swift build -c release --scratch-path "$SCRATCH_PATH" --show-bin-path)"
EXECUTABLE="$BIN_DIR/HydrateApp"
if [ ! -x "$EXECUTABLE" ]; then
  echo "Missing built executable in release output" >&2
  exit 1
fi

echo "[2/4] Compiling Metal shaders..."
xcrun -sdk macosx metal -c src/HydrateCore/Shaders/WaterShaders.metal -o "$BUILD_TMP/WaterShaders.air"
xcrun -sdk macosx metallib "$BUILD_TMP/WaterShaders.air" -o "$BUILD_TMP/default.metallib"

echo "[3/4] Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE" "dist/HydrateMac.app"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$EXECUTABLE" "$MACOS_DIR/Hydrator"
cp "resources/Info.plist" "$CONTENTS/Info.plist"
cp "resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
cp "$BUILD_TMP/default.metallib" "$RES_DIR/default.metallib"
cp "src/HydrateCore/Shaders/WaterShaders.metal" "$RES_DIR/WaterShaders.metal"
cp -R "resources/Models/yolo11n.mlmodelc" "$RES_DIR/yolo11n.mlmodelc"
cp -R "resources/Models/mobileclip2_s2_image.mlmodelc" "$RES_DIR/mobileclip2_s2_image.mlmodelc"
cp "resources/Models/drink_prompts.json" "$RES_DIR/drink_prompts.json"
cp -R "resources/Sounds" "$RES_DIR/Sounds"

for bundle in "$BIN_DIR"/*.bundle; do
  if [ -d "$bundle" ]; then
    cp -R "$bundle" "$RES_DIR/"
  fi
done

echo "[4/4] Signing and verifying..."
SIGN_ID="${HYDRATOR_SIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
  # Prefer a stable local codesigning identity so macOS Screen Recording TCC survives rebuilds
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' 'NF >= 2 { print $2; exit }' || true)"
fi
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="-"
fi

if [ "$SIGN_ID" = "-" ]; then
  codesign --force --deep --sign - "$APP_BUNDLE" 2>&1 | sed "s|$REPO_ROOT/||g"
else
  if ! codesign --force --deep --options runtime --entitlements "resources/Hydrator.entitlements" --sign "$SIGN_ID" "$APP_BUNDLE" 2>&1 | sed "s|$REPO_ROOT/||g"; then
    echo "Fallback to ad-hoc signing..."
    codesign --force --deep --sign - "$APP_BUNDLE" 2>&1 | sed "s|$REPO_ROOT/||g"
  fi
fi
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Built and verified: $APP_BUNDLE"
echo "MacOS entries:"
ls -1 "$MACOS_DIR"
echo "Resources entries:"
ls -1 "$RES_DIR"
