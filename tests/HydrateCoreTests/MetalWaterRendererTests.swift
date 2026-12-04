import CoreGraphics
import Foundation
import HydrateCore
import Metal
import XCTest

final class MetalWaterRendererTests: XCTestCase {
    func testOffscreenRenderRefractionTintAndFloatingWindows() throws {
        let renderer = try MetalWaterRenderer()
        let width = 640
        let height = 400
        let aspect = Float(width) / Float(height)

        let backdropTex = try makeCheckerBackdropTexture(renderer: renderer, width: width, height: height)
        let win1Tex = try makeMockWindowTexture(renderer: renderer, width: 220, height: 150, accent: (230, 95, 70))
        let win2Tex = try makeMockWindowTexture(renderer: renderer, width: 200, height: 140, accent: (95, 195, 110))

        let win1Input = FloatingWindowInput(id: 1, normalizedFrame: CGRect(x: 0.12, y: 0.22, width: 0.34, height: 0.36))
        let win2Input = FloatingWindowInput(id: 2, normalizedFrame: CGRect(x: 0.54, y: 0.36, width: 0.32, height: 0.34))

        let buoyancy = BuoyancyEngine()
        var poses: [FloatingWindowPose] = []
        var simTime: Float = 0
        for _ in 0..<90 {
            poses = buoyancy.step(windows: [win1Input, win2Input], fillLevel: 0.62, time: simTime, dt: 1.0 / 60.0, turbulence: 0.5)
            simTime += 1.0 / 60.0
        }

        let floatingItems = [
            FloatingWindowRenderItem(pose: poses[0], texture: win1Tex),
            FloatingWindowRenderItem(pose: poses[1], texture: win2Tex)
        ]

        let emptyTex = try renderer.renderOffscreen(
            width: width,
            height: height,
            uniforms: WaterUniforms(time: simTime, fillLevel: 0.0, aspectRatio: aspect, hasBackdrop: true),
            backdropTexture: backdropTex,
            floatingWindows: floatingItems
        )
        let midTex = try renderer.renderOffscreen(
            width: width,
            height: height,
            uniforms: WaterUniforms(time: simTime, fillLevel: 0.5, turbulence: 0.5, aspectRatio: aspect, hasBackdrop: true),
            backdropTexture: backdropTex,
            floatingWindows: floatingItems
        )
        let fullTex = try renderer.renderOffscreen(
            width: width,
            height: height,
            uniforms: WaterUniforms(time: simTime + 0.5, fillLevel: 1.0, turbulence: 0.35, aspectRatio: aspect, hasBackdrop: true),
            backdropTexture: backdropTex,
            floatingWindows: floatingItems
        )
        let rippleTex = try renderer.renderOffscreen(
            width: width,
            height: height,
            uniforms: WaterUniforms(
                time: simTime + 0.5,
                fillLevel: 1.0,
                turbulence: 0.35,
                aspectRatio: aspect,
                hasBackdrop: true,
                rippleProgress: 0.35,
                rippleOrigin: SIMD2<Float>(0.5, 0.5),
                rippleStrength: 1.15
            ),
            backdropTexture: backdropTex,
            floatingWindows: floatingItems
        )
        let fallbackTex = try renderer.renderOffscreen(
            width: width,
            height: height,
            uniforms: WaterUniforms(time: simTime, fillLevel: 0.5, turbulence: 0.5, aspectRatio: aspect, hasBackdrop: false),
            backdropTexture: nil,
            floatingWindows: []
        )

        let emptyPixels = MetalWaterRenderer.readPixelsBGRA(from: emptyTex)
        let midPixels = MetalWaterRenderer.readPixelsBGRA(from: midTex)
        let fullPixels = MetalWaterRenderer.readPixelsBGRA(from: fullTex)
        let ripplePixels = MetalWaterRenderer.readPixelsBGRA(from: rippleTex)
        let fallbackPixels = MetalWaterRenderer.readPixelsBGRA(from: fallbackTex)

        // Pronounced ripple should visibly change underwater pixels compared to calm full water
        var diffSum = 0
        for i in stride(from: 0, to: fullPixels.count, by: 4) {
            diffSum += abs(Int(ripplePixels[i]) - Int(fullPixels[i]))
                + abs(Int(ripplePixels[i + 1]) - Int(fullPixels[i + 1]))
                + abs(Int(ripplePixels[i + 2]) - Int(fullPixels[i + 2]))
        }
        XCTAssertGreaterThan(Double(diffSum) / Double(width * height), 5.0)

        // At fill 0.0, overlay should be fully transparent
        let emptyAlphaSum = stride(from: 3, to: emptyPixels.count, by: 4).reduce(0) { $0 + Int(emptyPixels[$1]) }
        XCTAssertEqual(emptyAlphaSum, 0)

        // At fill 0.5, bottom half (submerged) should be significantly bluer than top half (dry)
        let topStats = meanBGR(pixels: midPixels, width: width, yRange: 10..<60)
        let bottomStats = meanBGR(pixels: midPixels, width: width, yRange: (height - 80)..<(height - 10))
        XCTAssertGreaterThan(bottomStats.b - bottomStats.r, topStats.b - topStats.r + 20.0)

        // At fill 1.0, even the top rows should be underwater and blue-tinted
        let fullTopStats = meanBGR(pixels: fullPixels, width: width, yRange: 10..<60)
        XCTAssertGreaterThan(fullTopStats.b, fullTopStats.r + 15.0)

        // Permissionless fallback at fill 0.5: dry top transparent (alpha 0), submerged bottom semi-transparent
        let fallbackTopAlpha = meanAlpha(pixels: fallbackPixels, width: width, yRange: 10..<50)
        let fallbackBottomAlpha = meanAlpha(pixels: fallbackPixels, width: width, yRange: (height - 80)..<(height - 10))
        XCTAssertLessThan(fallbackTopAlpha, 2.0)
        XCTAssertGreaterThan(fallbackBottomAlpha, 70.0)
        XCTAssertLessThan(fallbackBottomAlpha, 220.0)

        // Persist PNG verification renders strictly inside .harness/runs/
        let runsDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".harness/runs/p1-metal-verify")
        try MetalWaterRenderer.savePNG(texture: emptyTex, to: runsDir.appendingPathComponent("water-fill-0.0.png"))
        try MetalWaterRenderer.savePNG(texture: midTex, to: runsDir.appendingPathComponent("water-fill-0.5.png"))
        try MetalWaterRenderer.savePNG(texture: fullTex, to: runsDir.appendingPathComponent("water-fill-1.0.png"))
        try MetalWaterRenderer.savePNG(texture: rippleTex, to: runsDir.appendingPathComponent("water-ripple-confirm.png"))
        try MetalWaterRenderer.savePNG(texture: fallbackTex, to: runsDir.appendingPathComponent("water-fallback-0.5.png"))
    }

    func testBurstReachesLinkedDisplayAndFadesOutCleanly() throws {
        let renderer = try MetalWaterRenderer()
        let (width, height) = (480, 270)
        let maxRadius: Float = 2898
        func sideDisplay(ripple: Float) throws -> [UInt8] {
            let tex = try renderer.renderOffscreen(
                width: width,
                height: height,
                uniforms: WaterUniforms(
                    time: 6.0,
                    fillLevel: 1.0,
                    aspectRatio: 1920.0 / 1080.0,
                    hasBackdrop: false,
                    rippleProgress: ripple,
                    rippleOrigin: SIMD2<Float>(-756.0 / 1920.0, 1.0 - 502.0 / 1080.0),
                    rippleStrength: 1.2,
                    rippleStartRadius: 168.0 / maxRadius,
                    rippleScale: SIMD4<Float>(1920.0 / maxRadius, 1080.0 / maxRadius, 982.0 / maxRadius, 0)
                ),
                backdropTexture: nil
            )
            return MetalWaterRenderer.readPixelsBGRA(from: tex)
        }
        func meanDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
            zip(a, b).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(width * height)
        }

        let calm = try sideDisplay(ripple: 0.0)
        let burst = meanDifference(calm, try sideDisplay(ripple: 0.5))
        let residue = meanDifference(calm, try sideDisplay(ripple: 0.999))
        XCTAssertGreaterThan(burst, 4.0)
        // GPU rounding on caustic folds can shift once between frames, so the residue is bounded relative to the burst
        XCTAssertLessThan(residue, burst * 0.06)
    }

    private func meanBGR(pixels: [UInt8], width: Int, yRange: Range<Int>) -> (b: Double, g: Double, r: Double) {
        var bSum: Double = 0
        var gSum: Double = 0
        var rSum: Double = 0
        var count = 0
        for y in yRange {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                bSum += Double(pixels[idx])
                gSum += Double(pixels[idx + 1])
                rSum += Double(pixels[idx + 2])
                count += 1
            }
        }
        return (bSum / Double(count), gSum / Double(count), rSum / Double(count))
    }

    private func meanAlpha(pixels: [UInt8], width: Int, yRange: Range<Int>) -> Double {
        var sum: Double = 0
        var count = 0
        for y in yRange {
            for x in 0..<width {
                sum += Double(pixels[(y * width + x) * 4 + 3])
                count += 1
            }
        }
        return sum / Double(count)
    }

    private func makeCheckerBackdropTexture(renderer: MetalWaterRenderer, width: Int, height: Int) throws -> MTLTexture {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        let tile = 40
        for y in stride(from: 0, to: height, by: tile) {
            for x in stride(from: 0, to: width, by: tile) {
                let even = ((x / tile) + (y / tile)) % 2 == 0
                ctx.setFillColor(even ? CGColor(red: 0.88, green: 0.82, blue: 0.72, alpha: 1.0)
                                      : CGColor(red: 0.32, green: 0.30, blue: 0.34, alpha: 1.0))
                ctx.fill(CGRect(x: x, y: y, width: tile, height: tile))
            }
        }
        return try renderer.makeTexture(from: ctx.makeImage()!)
    }

    private func makeMockWindowTexture(
        renderer: MetalWaterRenderer,
        width: Int,
        height: Int,
        accent: (UInt8, UInt8, UInt8)
    ) throws -> MTLTexture {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        ctx.setFillColor(CGColor(
            red: CGFloat(accent.0) / 255.0,
            green: CGFloat(accent.1) / 255.0,
            blue: CGFloat(accent.2) / 255.0,
            alpha: 1.0
        ))
        ctx.fill(CGRect(x: 0, y: height - 28, width: width, height: 28))

        ctx.setFillColor(CGColor(red: 0.22, green: 0.24, blue: 0.28, alpha: 1.0))
        for row in 0..<4 {
            ctx.fill(CGRect(x: 16, y: 20 + row * 24, width: width - 48 - row * 12, height: 10))
        }
        return try renderer.makeTexture(from: ctx.makeImage()!)
    }
}
