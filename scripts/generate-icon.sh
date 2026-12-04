#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$REPO_ROOT/.harness/icon-build"
ICONSET="$WORK_DIR/AppIcon.iconset"
OUT_ICNS="$REPO_ROOT/resources/AppIcon.icns"

rm -rf "$WORK_DIR"
mkdir -p "$ICONSET"

swift - "$WORK_DIR/icon_1024.png" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outPath = CommandLine.arguments[1]
let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: size * 4,
    space: colorSpace,
    bitmapInfo: bitmapInfo
) else { exit(1) }

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.interpolationQuality = .high

// Apple HIG macOS squircle geometry: 824x824 centered in 1024x1024 canvas
let pad: CGFloat = 100
let rect = CGRect(x: pad, y: pad, width: CGFloat(size) - pad * 2, height: CGFloat(size) - pad * 2)
let cornerRadius: CGFloat = rect.width * 0.225

func continuousSquirclePath(in r: CGRect, radius: CGFloat) -> CGPath {
    NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).cgPath
}

let squircle = continuousSquirclePath(in: rect, radius: cornerRadius)

// Soft HIG drop shadow underneath tile
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -22),
    blur: 40,
    color: CGColor(red: 0.0, green: 0.08, blue: 0.18, alpha: 0.34)
)
ctx.setFillColor(CGColor(red: 0.05, green: 0.35, blue: 0.62, alpha: 1.0))
ctx.addPath(squircle)
ctx.fillPath()
ctx.restoreGState()

// Clip to squircle for all interior layers
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()

// 1. Clean luminous aqua-to-deep-ocean vertical gradient
let bgColors = [
    CGColor(red: 0.04, green: 0.22, blue: 0.44, alpha: 1.0),
    CGColor(red: 0.06, green: 0.48, blue: 0.72, alpha: 1.0),
    CGColor(red: 0.22, green: 0.80, blue: 0.94, alpha: 1.0)
] as CFArray
if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.54, 1.0]) {
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: rect.midX, y: rect.minY),
        end: CGPoint(x: rect.midX, y: rect.maxY),
        options: []
    )
}

// 2. Subtle top-left glass radial sheen
let sheenColors = [
    CGColor(red: 0.82, green: 0.98, blue: 1.0, alpha: 0.42),
    CGColor(red: 0.30, green: 0.86, blue: 0.98, alpha: 0.0)
] as CFArray
if let sheen = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        sheen,
        startCenter: CGPoint(x: rect.minX + rect.width * 0.34, y: rect.maxY - rect.height * 0.14),
        startRadius: 0,
        endCenter: CGPoint(x: rect.minX + rect.width * 0.34, y: rect.maxY - rect.height * 0.14),
        endRadius: rect.width * 0.72,
        options: []
    )
}

// 3. Layered translucent liquid waves in lower third
func drawWave(yBase: CGFloat, amp: CGFloat, phase: CGFloat, topColor: CGColor, bottomColor: CGColor) {
    ctx.saveGState()
    let wavePath = CGMutablePath()
    wavePath.move(to: CGPoint(x: rect.minX - 20, y: rect.minY - 20))
    wavePath.addLine(to: CGPoint(x: rect.minX - 20, y: yBase))
    let steps = 80
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps)
        let x = rect.minX - 20 + t * (rect.width + 40)
        let y = yBase + sin(t * .pi * 2.0 + phase) * amp
        wavePath.addLine(to: CGPoint(x: x, y: y))
    }
    wavePath.addLine(to: CGPoint(x: rect.maxX + 20, y: rect.minY - 20))
    wavePath.closeSubpath()
    ctx.addPath(wavePath)
    ctx.clip()

    if let grad = CGGradient(colorsSpace: colorSpace, colors: [bottomColor, topColor] as CFArray, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.midX, y: rect.minY),
            end: CGPoint(x: rect.midX, y: yBase + amp),
            options: []
        )
    }
    ctx.restoreGState()
}

drawWave(
    yBase: rect.minY + rect.height * 0.36,
    amp: 26,
    phase: 0.6,
    topColor: CGColor(red: 0.56, green: 0.93, blue: 1.0, alpha: 0.28),
    bottomColor: CGColor(red: 0.04, green: 0.28, blue: 0.52, alpha: 0.22)
)
drawWave(
    yBase: rect.minY + rect.height * 0.29,
    amp: 22,
    phase: 2.8,
    topColor: CGColor(red: 0.72, green: 0.96, blue: 1.0, alpha: 0.38),
    bottomColor: CGColor(red: 0.03, green: 0.20, blue: 0.42, alpha: 0.45)
)

// 4. Minimalist centered pure-white glass water droplet
let dropCX = rect.midX
let dropBottomY = rect.minY + rect.height * 0.26
let dropHeight = rect.height * 0.50
let dropHalfW = rect.width * 0.19

let dropPath = CGMutablePath()
let tip = CGPoint(x: dropCX, y: dropBottomY + dropHeight)
dropPath.move(to: tip)
dropPath.addCurve(
    to: CGPoint(x: dropCX + dropHalfW, y: dropBottomY + dropHeight * 0.34),
    control1: CGPoint(x: dropCX + dropHalfW * 0.30, y: dropBottomY + dropHeight * 0.78),
    control2: CGPoint(x: dropCX + dropHalfW, y: dropBottomY + dropHeight * 0.56)
)
dropPath.addCurve(
    to: CGPoint(x: dropCX, y: dropBottomY),
    control1: CGPoint(x: dropCX + dropHalfW, y: dropBottomY + dropHeight * 0.12),
    control2: CGPoint(x: dropCX + dropHalfW * 0.56, y: dropBottomY)
)
dropPath.addCurve(
    to: CGPoint(x: dropCX - dropHalfW, y: dropBottomY + dropHeight * 0.34),
    control1: CGPoint(x: dropCX - dropHalfW * 0.56, y: dropBottomY),
    control2: CGPoint(x: dropCX - dropHalfW, y: dropBottomY + dropHeight * 0.12)
)
dropPath.addCurve(
    to: tip,
    control1: CGPoint(x: dropCX - dropHalfW, y: dropBottomY + dropHeight * 0.56),
    control2: CGPoint(x: dropCX - dropHalfW * 0.30, y: dropBottomY + dropHeight * 0.78)
)
dropPath.closeSubpath()

// Soft drop shadow behind droplet
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -14),
    blur: 28,
    color: CGColor(red: 0.01, green: 0.10, blue: 0.22, alpha: 0.36)
)
ctx.addPath(dropPath)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

// Subtle pearlescent fill inside droplet
ctx.saveGState()
ctx.addPath(dropPath)
ctx.clip()
let dropColors = [
    CGColor(red: 0.84, green: 0.97, blue: 1.0, alpha: 1.0),
    CGColor(red: 0.98, green: 0.995, blue: 1.0, alpha: 1.0)
] as CFArray
if let dropGrad = CGGradient(colorsSpace: colorSpace, colors: dropColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        dropGrad,
        start: CGPoint(x: dropCX, y: dropBottomY),
        end: CGPoint(x: dropCX, y: dropBottomY + dropHeight),
        options: []
    )
}
ctx.restoreGState()

// Crisp aqua inner highlight crescent inside droplet
ctx.saveGState()
let highlight = CGMutablePath()
highlight.move(to: CGPoint(x: dropCX - dropHalfW * 0.56, y: dropBottomY + dropHeight * 0.36))
highlight.addCurve(
    to: CGPoint(x: dropCX - dropHalfW * 0.18, y: dropBottomY + dropHeight * 0.14),
    control1: CGPoint(x: dropCX - dropHalfW * 0.56, y: dropBottomY + dropHeight * 0.22),
    control2: CGPoint(x: dropCX - dropHalfW * 0.40, y: dropBottomY + dropHeight * 0.14)
)
ctx.addPath(highlight)
ctx.setStrokeColor(CGColor(red: 0.18, green: 0.76, blue: 0.94, alpha: 0.48))
ctx.setLineWidth(18)
ctx.setLineCap(.round)
ctx.strokePath()
ctx.restoreGState()

// 5. Crisp Apple HIG inner specular rim around squircle edge
ctx.addPath(squircle)
ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.32))
ctx.setLineWidth(6)
ctx.strokePath()

ctx.restoreGState()

guard
    let image = ctx.makeImage(),
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, UTType.png.identifier as CFString, 1, nil)
else { exit(1) }

CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { exit(1) }
print("Rendered \(outPath)")
SWIFT

SRC="$WORK_DIR/icon_1024.png"
for s in 16 32 128 256 512; do
  s2=$((s * 2))
  sips -z "$s" "$s" "$SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z "$s2" "$s2" "$SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET" -o "$OUT_ICNS"
echo "Generated $OUT_ICNS"
ls -lh "$OUT_ICNS"
