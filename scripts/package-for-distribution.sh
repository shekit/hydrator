#!/usr/bin/env bash
# Package Hydrator for distribution as a signed, notarized, stapled DMG and ZIP.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP_NAME="Hydrator"
VERSION="${HYDRATOR_VERSION:-1.0.0}"
APP_BUNDLE="dist/$APP_NAME.app"
DIST_DIR="dist"
WORK_DIR=".harness/dmg-build"
LOCAL_SIGNING_CONFIG=".env.local"

if [ -f "$LOCAL_SIGNING_CONFIG" ]; then
  set -a
  # shellcheck source=/dev/null
  source "$LOCAL_SIGNING_CONFIG"
  set +a
fi

SIGN_IDENTITY="${HYDRATOR_SIGN_IDENTITY:-}"
NOTARY_PROFILE="${HYDRATOR_NOTARY_PROFILE:-}"

usage() {
  cat <<'EOF'
Usage: ./scripts/package-for-distribution.sh [options]

Options:
  --version "<semver>"           Override version (default: 1.0.0)
  --sign-identity "<identity>"   Override Developer ID codesign identity
  --notary-profile "<profile>"   Keychain profile for xcrun notarytool
  --skip-notarize                Skip Apple notarization and stapling
  -h, --help                     Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="$2"; shift 2 ;;
    --sign-identity)
      SIGN_IDENTITY="$2"; shift 2 ;;
    --notary-profile)
      NOTARY_PROFILE="$2"; shift 2 ;;
    --skip-notarize)
      NOTARY_PROFILE=""; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

mkdir -p "$WORK_DIR" "$DIST_DIR"
export TMPDIR="$REPO_ROOT/$WORK_DIR"

echo "[1/5] Building and signing $APP_BUNDLE..."
if [ -n "$SIGN_IDENTITY" ]; then
  HYDRATOR_SIGN_IDENTITY="$SIGN_IDENTITY" ./scripts/build-app.sh
else
  ./scripts/build-app.sh
fi

echo "[2/5] Generating clean DMG installer background..."
DMG_BG="$WORK_DIR/dmg-background.png"
swift - "$DMG_BG" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outPath = CommandLine.arguments[1]
let width = 660
let height = 400
let cs = CGColorSpaceCreateDeviceRGB()
let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: info) else { exit(1) }

ctx.setAllowsAntialiasing(true)
let bgColors = [
    CGColor(red: 0.05, green: 0.10, blue: 0.17, alpha: 1.0),
    CGColor(red: 0.07, green: 0.17, blue: 0.27, alpha: 1.0)
] as CFArray
if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: CGFloat(height)), options: [])
}

// Subtle wave accent along bottom
let wave = CGMutablePath()
wave.move(to: CGPoint(x: 0, y: 0))
wave.addLine(to: CGPoint(x: 0, y: 66))
for i in 0...60 {
    let t = CGFloat(i) / 60.0
    wave.addLine(to: CGPoint(x: t * CGFloat(width), y: 66 + sin(t * .pi * 2.5) * 14))
}
wave.addLine(to: CGPoint(x: CGFloat(width), y: 0))
wave.closeSubpath()
ctx.addPath(wave)
ctx.setFillColor(CGColor(red: 0.16, green: 0.76, blue: 0.92, alpha: 0.16))
ctx.fillPath()

// Clean minimal drag arrow centered between app icon (x=175) and Applications (x=485)
let cy: CGFloat = 205
ctx.setStrokeColor(CGColor(red: 0.65, green: 0.90, blue: 1.0, alpha: 0.72))
ctx.setLineWidth(4.0)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: 285, y: cy))
ctx.addLine(to: CGPoint(x: 375, y: cy))
ctx.move(to: CGPoint(x: 356, y: cy + 16))
ctx.addLine(to: CGPoint(x: 375, y: cy))
ctx.addLine(to: CGPoint(x: 356, y: cy - 16))
ctx.strokePath()

guard
    let img = ctx.makeImage(),
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, UTType.png.identifier as CFString, 1, nil)
else { exit(1) }
CGImageDestinationAddImage(dest, img, nil)
guard CGImageDestinationFinalize(dest) else { exit(1) }
SWIFT

echo "[3/5] Creating ZIP archive..."
ZIP_FILE="$DIST_DIR/$APP_NAME-v$VERSION.zip"
rm -f "$ZIP_FILE"
ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_FILE"

echo "[4/5] Creating DMG installer..."
DMG_FINAL="$DIST_DIR/$APP_NAME-v$VERSION.dmg"
if [ -d "/Volumes/$APP_NAME" ]; then
  hdiutil detach "/Volumes/$APP_NAME" -force 2>/dev/null || true
fi
rm -f "$DMG_FINAL"

if command -v create-dmg >/dev/null 2>&1; then
  create-dmg \
    --volname "$APP_NAME" \
    --volicon "resources/AppIcon.icns" \
    --background "$DMG_BG" \
    --window-pos 180 140 \
    --window-size 660 400 \
    --icon-size 116 \
    --icon "$APP_NAME.app" 175 195 \
    --hide-extension "$APP_NAME.app" \
    --app-drop-link 485 195 \
    --no-internet-enable \
    "$DMG_FINAL" \
    "$APP_BUNDLE"
else
  STAGE_DIR="$WORK_DIR/dmg-stage"
  rm -rf "$STAGE_DIR"
  mkdir -p "$STAGE_DIR"
  cp -R "$APP_BUNDLE" "$STAGE_DIR/"
  ln -s /Applications "$STAGE_DIR/Applications"
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_FINAL"
fi

# Sign the DMG itself if a Developer ID identity is available
RESOLVED_SIGN_ID="$SIGN_IDENTITY"
if [ -z "$RESOLVED_SIGN_ID" ]; then
  RESOLVED_SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' 'NF >= 2 { print $2; exit }' || true)"
fi
if [ -n "$RESOLVED_SIGN_ID" ]; then
  codesign --force --timestamp --sign "$RESOLVED_SIGN_ID" "$DMG_FINAL" 2>&1 | sed "s|$REPO_ROOT/||g"
fi

if [ -n "$NOTARY_PROFILE" ]; then
  echo "[5/5] Submitting $DMG_FINAL for Apple notarization..."
  xcrun notarytool submit "$DMG_FINAL" --keychain-profile "$NOTARY_PROFILE" --wait
  echo "Stapling notarization ticket..."
  xcrun stapler staple "$DMG_FINAL"
  xcrun stapler validate "$DMG_FINAL"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG_FINAL" 2>&1 || true
else
  echo "[5/5] Skipping notarization (pass --notary-profile <profile> to notarize)."
fi

echo ""
echo "Distribution artifacts ready:"
ls -lh "$DMG_FINAL" "$ZIP_FILE"
