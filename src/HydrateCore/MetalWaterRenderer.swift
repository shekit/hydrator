import CoreGraphics
import Foundation
import ImageIO
import Metal
import MetalKit
import simd
import UniformTypeIdentifiers

public struct WaterUniforms {
    public var time: Float
    public var fillLevel: Float
    public var turbulence: Float
    public var aspectRatio: Float
    public var refractionStrength: Float
    public var hasBackdrop: UInt32
    public var overlayOpacity: Float
    public var rippleProgress: Float
    public var shallowTint: SIMD4<Float>
    public var deepTint: SIMD4<Float>
    public var rippleParams: SIMD4<Float>
    public var rippleScale: SIMD4<Float>

    public init(
        time: Float,
        fillLevel: Float,
        turbulence: Float = 0.3,
        aspectRatio: Float = 16.0 / 10.0,
        refractionStrength: Float = 1.0,
        hasBackdrop: Bool = true,
        overlayOpacity: Float = 1.0,
        rippleProgress: Float = 0.0,
        rippleOrigin: SIMD2<Float> = SIMD2<Float>(0.5, 0.5),
        rippleStrength: Float = 1.0,
        rippleStartRadius: Float? = nil,
        rippleScale: SIMD4<Float>? = nil,
        shallowTint: SIMD4<Float> = SIMD4<Float>(0.10, 0.62, 0.80, 1.0),
        deepTint: SIMD4<Float> = SIMD4<Float>(0.03, 0.24, 0.44, 1.0)
    ) {
        self.time = time
        self.fillLevel = fillLevel
        self.turbulence = turbulence
        self.aspectRatio = aspectRatio
        self.refractionStrength = refractionStrength
        self.hasBackdrop = hasBackdrop ? 1 : 0
        self.overlayOpacity = overlayOpacity
        self.rippleProgress = rippleProgress
        self.shallowTint = shallowTint
        self.deepTint = deepTint
        let defaultMax = hypotf(aspectRatio * 0.56, 0.56) + 0.30
        let startR = rippleStartRadius ?? (0.17 / defaultMax)
        self.rippleParams = SIMD4<Float>(rippleOrigin.x, rippleOrigin.y, rippleStrength, startR)
        self.rippleScale = rippleScale ?? SIMD4<Float>(aspectRatio / defaultMax, 1.0 / defaultMax, 1.0 / defaultMax, 0)
    }
}

public struct WindowQuadUniforms {
    public var frameOrigin: SIMD2<Float>
    public var frameSize: SIMD2<Float>
    public var offset: SIMD2<Float>
    public var sinAngle: Float
    public var cosAngle: Float
    public var aspectRatio: Float
    public var alpha: Float
    public var shadowStrength: Float
    public var padding0: Float

    public init(pose: FloatingWindowPose, aspectRatio: Float, alpha: Float = 1.0) {
        self.frameOrigin = SIMD2<Float>(Float(pose.normalizedFrame.minX), Float(pose.normalizedFrame.minY))
        self.frameSize = SIMD2<Float>(Float(pose.normalizedFrame.width), Float(pose.normalizedFrame.height))
        self.offset = SIMD2<Float>(pose.offsetX, pose.offsetY)
        self.sinAngle = sinf(pose.rotationRadians)
        self.cosAngle = cosf(pose.rotationRadians)
        self.aspectRatio = aspectRatio
        self.alpha = alpha
        self.shadowStrength = 0.25
        self.padding0 = 0
    }
}

public struct FloatingWindowRenderItem {
    public let pose: FloatingWindowPose
    public let texture: MTLTexture

    public init(pose: FloatingWindowPose, texture: MTLTexture) {
        self.pose = pose
        self.texture = texture
    }
}

public enum MetalWaterError: Error, CustomStringConvertible {
    case noMetalDevice
    case commandQueueUnavailable
    case shaderSourceMissing
    case pipelineCreationFailed(String)
    case textureCreationFailed
    case bufferCreationFailed

    public var description: String {
        switch self {
        case .noMetalDevice: return "No Metal GPU device available"
        case .commandQueueUnavailable: return "Failed to create Metal command queue"
        case .shaderSourceMissing: return "WaterShaders.metal resource missing"
        case .pipelineCreationFailed(let reason): return "Metal pipeline failed: \(reason)"
        case .textureCreationFailed: return "Failed to allocate Metal texture"
        case .bufferCreationFailed: return "Failed to allocate Metal buffer"
        }
    }
}

private struct TransientTextureKey: Hashable {
    enum Role {
        case scene
        case caustics
        case water
    }

    let role: Role
    let width: Int
    let height: Int
}

public final class MetalWaterRenderer {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    private let copyBackdropPipeline: MTLRenderPipelineState
    private let floatingWindowPipeline: MTLRenderPipelineState
    private let causticPipeline: MTLRenderPipelineState
    private let waterPipeline: MTLRenderPipelineState
    private let sprayPipeline: MTLRenderPipelineState
    private let burstPipeline: MTLRenderPipelineState
    private let causticIndexBuffer: MTLBuffer
    private let fallbackPixelTexture: MTLTexture
    private var transientTextures: [TransientTextureKey: MTLTexture] = [:]

    private static let causticGrid = SIMD2<UInt32>(288, 180)
    private static let causticWidth = 1024
    private static let sprayDropletCount = 240
    private static let burstBubbleCounts = SIMD2<UInt32>(1900, 600)

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let gpu = device else { throw MetalWaterError.noMetalDevice }
        guard let queue = gpu.makeCommandQueue() else { throw MetalWaterError.commandQueueUnavailable }
        self.device = gpu
        self.commandQueue = queue

        let library = try Self.loadLibrary(device: gpu)

        guard
            let fullscreenVS = library.makeFunction(name: "fullscreenVertex"),
            let copyFS = library.makeFunction(name: "copyBackdropFragment"),
            let winVS = library.makeFunction(name: "floatingWindowVertex"),
            let winFS = library.makeFunction(name: "floatingWindowFragment"),
            let causticVS = library.makeFunction(name: "causticVertex"),
            let causticFS = library.makeFunction(name: "causticFragment"),
            let waterFS = library.makeFunction(name: "waterFragment"),
            let sprayVS = library.makeFunction(name: "sprayVertex"),
            let sprayFS = library.makeFunction(name: "sprayFragment"),
            let burstVS = library.makeFunction(name: "burstVertex"),
            let burstFS = library.makeFunction(name: "burstFragment")
        else {
            throw MetalWaterError.pipelineCreationFailed("Missing shader entry points")
        }

        let copyDesc = MTLRenderPipelineDescriptor()
        copyDesc.vertexFunction = fullscreenVS
        copyDesc.fragmentFunction = copyFS
        copyDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.copyBackdropPipeline = try gpu.makeRenderPipelineState(descriptor: copyDesc)

        let winDesc = MTLRenderPipelineDescriptor()
        winDesc.vertexFunction = winVS
        winDesc.fragmentFunction = winFS
        winDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        winDesc.colorAttachments[0].isBlendingEnabled = true
        winDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        winDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        winDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        winDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        self.floatingWindowPipeline = try gpu.makeRenderPipelineState(descriptor: winDesc)

        let causticDesc = MTLRenderPipelineDescriptor()
        causticDesc.vertexFunction = causticVS
        causticDesc.fragmentFunction = causticFS
        causticDesc.colorAttachments[0].pixelFormat = .rg11b10Float
        causticDesc.colorAttachments[0].isBlendingEnabled = true
        causticDesc.colorAttachments[0].sourceRGBBlendFactor = .one
        causticDesc.colorAttachments[0].destinationRGBBlendFactor = .one
        self.causticPipeline = try gpu.makeRenderPipelineState(descriptor: causticDesc)

        let waterDesc = MTLRenderPipelineDescriptor()
        waterDesc.vertexFunction = fullscreenVS
        waterDesc.fragmentFunction = waterFS
        waterDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.waterPipeline = try gpu.makeRenderPipelineState(descriptor: waterDesc)

        self.sprayPipeline = try Self.makeParticlePipeline(device: gpu, vertex: sprayVS, fragment: sprayFS)
        self.burstPipeline = try Self.makeParticlePipeline(device: gpu, vertex: burstVS, fragment: burstFS)

        let indices = Self.causticIndices()
        guard let indexBuffer = gpu.makeBuffer(
            bytes: indices,
            length: indices.count * MemoryLayout<UInt16>.stride,
            options: .storageModeShared
        ) else {
            throw MetalWaterError.bufferCreationFailed
        }
        self.causticIndexBuffer = indexBuffer

        let fallbackDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        fallbackDesc.usage = [.shaderRead]
        guard let fallbackTex = gpu.makeTexture(descriptor: fallbackDesc) else {
            throw MetalWaterError.textureCreationFailed
        }
        var pixel: [UInt8] = [0, 0, 0, 0]
        fallbackTex.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &pixel,
            bytesPerRow: 4
        )
        self.fallbackPixelTexture = fallbackTex
    }

    public func encode(
        into targetTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        uniforms: WaterUniforms,
        backdropTexture: MTLTexture?,
        floatingWindows: [FloatingWindowRenderItem] = []
    ) {
        let width = targetTexture.width
        let height = targetTexture.height
        guard width > 0, height > 0 else { return }

        guard uniforms.fillLevel > 0.0001 else {
            encodeClear(of: targetTexture, commandBuffer: commandBuffer)
            return
        }

        var effectiveUniforms = uniforms
        let hasScene = (backdropTexture != nil) && (uniforms.hasBackdrop != 0)
        effectiveUniforms.hasBackdrop = hasScene ? 1 : 0

        let sceneInput: MTLTexture
        if hasScene, let backdrop = backdropTexture {
            if floatingWindows.isEmpty {
                sceneInput = backdrop
            } else if let compositeTex = transientTexture(.scene, width: width, height: height) {
                encodeSceneComposite(
                    into: compositeTex,
                    commandBuffer: commandBuffer,
                    backdrop: backdrop,
                    windows: floatingWindows,
                    aspectRatio: uniforms.aspectRatio
                )
                sceneInput = compositeTex
            } else {
                sceneInput = backdrop
            }
        } else {
            sceneInput = fallbackPixelTexture
        }

        let causticHeight = max(1, Self.causticWidth * height / width)
        guard let causticTex = transientTexture(.caustics, width: Self.causticWidth, height: causticHeight) else { return }
        encodeCaustics(into: causticTex, commandBuffer: commandBuffer, uniforms: effectiveUniforms)

        let burstActive = uniforms.rippleProgress > 0.001 && uniforms.rippleProgress < 1.0
        let waterTex = burstActive ? transientTexture(.water, width: width, height: height) : nil

        guard let encoder = commandBuffer.makeRenderCommandEncoder(
            descriptor: Self.passDescriptor(target: waterTex ?? targetTexture)
        ) else { return }
        var pixelUV = SIMD2<Float>(1.0 / Float(width), 1.0 / Float(height))
        encoder.setRenderPipelineState(waterPipeline)
        encoder.setFragmentTexture(sceneInput, index: 0)
        encoder.setFragmentTexture(causticTex, index: 1)
        encoder.setFragmentBytes(&effectiveUniforms, length: MemoryLayout<WaterUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setRenderPipelineState(sprayPipeline)
        encoder.setVertexBytes(&effectiveUniforms, length: MemoryLayout<WaterUniforms>.stride, index: 0)
        encoder.setVertexBytes(&pixelUV, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        encoder.drawPrimitives(
            type: .triangleStrip,
            vertexStart: 0,
            vertexCount: 4,
            instanceCount: Self.sprayDropletCount
        )
        encoder.endEncoding()

        guard let waterTex, let burstEncoder = commandBuffer.makeRenderCommandEncoder(
            descriptor: Self.passDescriptor(target: targetTexture)
        ) else { return }
        burstEncoder.setRenderPipelineState(copyBackdropPipeline)
        burstEncoder.setFragmentTexture(waterTex, index: 0)
        burstEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        var counts = Self.burstBubbleCounts
        burstEncoder.setRenderPipelineState(burstPipeline)
        burstEncoder.setVertexBytes(&effectiveUniforms, length: MemoryLayout<WaterUniforms>.stride, index: 0)
        burstEncoder.setVertexBytes(&counts, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
        burstEncoder.setVertexBytes(&pixelUV, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
        burstEncoder.setFragmentBytes(&effectiveUniforms, length: MemoryLayout<WaterUniforms>.stride, index: 0)
        burstEncoder.drawPrimitives(
            type: .triangleStrip,
            vertexStart: 0,
            vertexCount: 4,
            instanceCount: Int(counts.x + counts.y)
        )
        burstEncoder.endEncoding()
    }

    public func releaseTransientTextures() {
        transientTextures.removeAll()
    }

    public func renderOffscreen(
        width: Int,
        height: Int,
        uniforms: WaterUniforms,
        backdropTexture: MTLTexture?,
        floatingWindows: [FloatingWindowRenderItem] = []
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let outputTex = device.makeTexture(descriptor: desc) else {
            throw MetalWaterError.textureCreationFailed
        }
        guard let cmd = commandQueue.makeCommandBuffer() else {
            throw MetalWaterError.commandQueueUnavailable
        }
        encode(
            into: outputTex,
            commandBuffer: cmd,
            uniforms: uniforms,
            backdropTexture: backdropTexture,
            floatingWindows: floatingWindows
        )
        cmd.commit()
        cmd.waitUntilCompleted()
        return outputTex
    }

    public func makeTexture(from cgImage: CGImage) throws -> MTLTexture {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var raw = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let ctx = CGContext(
            data: &raw,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw MetalWaterError.textureCreationFailed
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalWaterError.textureCreationFailed
        }
        tex.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: raw,
            bytesPerRow: bytesPerRow
        )
        return tex
    }

    public static func readPixelsBGRA(from texture: MTLTexture) -> [UInt8] {
        let width = texture.width
        let height = texture.height
        let bytesPerRow = width * 4
        var data = [UInt8](repeating: 0, count: height * bytesPerRow)
        texture.getBytes(
            &data,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )
        return data
    }

    public static func savePNG(texture: MTLTexture, to url: URL) throws {
        let width = texture.width
        let height = texture.height
        let bytesPerRow = width * 4
        let pixels = readPixelsBGRA(from: texture)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard
            let provider = CGDataProvider(data: Data(pixels) as CFData),
            let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        else {
            throw MetalWaterError.textureCreationFailed
        }

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw MetalWaterError.textureCreationFailed
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw MetalWaterError.textureCreationFailed
        }
    }

    private func encodeSceneComposite(
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        backdrop: MTLTexture,
        windows: [FloatingWindowRenderItem],
        aspectRatio: Float
    ) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        encoder.setRenderPipelineState(copyBackdropPipeline)
        encoder.setFragmentTexture(backdrop, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setRenderPipelineState(floatingWindowPipeline)
        for item in windows {
            var quadUniforms = WindowQuadUniforms(pose: item.pose, aspectRatio: aspectRatio)
            encoder.setVertexBytes(&quadUniforms, length: MemoryLayout<WindowQuadUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&quadUniforms, length: MemoryLayout<WindowQuadUniforms>.stride, index: 0)
            encoder.setFragmentTexture(item.texture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
        encoder.endEncoding()
    }

    private func encodeCaustics(into target: MTLTexture, commandBuffer: MTLCommandBuffer, uniforms: WaterUniforms) {
        guard let encoder = commandBuffer.makeRenderCommandEncoder(
            descriptor: Self.passDescriptor(target: target)
        ) else { return }
        var uniforms = uniforms
        var grid = Self.causticGrid
        var pixelUV = SIMD2<Float>(1.0 / Float(target.width), 1.0 / Float(target.height))
        encoder.setRenderPipelineState(causticPipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<WaterUniforms>.stride, index: 0)
        encoder.setVertexBytes(&grid, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WaterUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&pixelUV, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        encoder.drawIndexedPrimitives(
            type: .triangle,
            indexCount: causticIndexBuffer.length / MemoryLayout<UInt16>.stride,
            indexType: .uint16,
            indexBuffer: causticIndexBuffer,
            indexBufferOffset: 0,
            instanceCount: 3
        )
        encoder.endEncoding()
    }

    private func encodeClear(of target: MTLTexture, commandBuffer: MTLCommandBuffer) {
        commandBuffer.makeRenderCommandEncoder(descriptor: Self.passDescriptor(target: target))?.endEncoding()
    }

    private func transientTexture(_ role: TransientTextureKey.Role, width: Int, height: Int) -> MTLTexture? {
        let key = TransientTextureKey(role: role, width: width, height: height)
        if let existing = transientTextures[key] { return existing }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: role == .caustics ? .rg11b10Float : .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        let texture = device.makeTexture(descriptor: desc)
        transientTextures[key] = texture
        return texture
    }

    private static func passDescriptor(target: MTLTexture) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    private static func makeParticlePipeline(
        device: MTLDevice,
        vertex: MTLFunction,
        fragment: MTLFunction
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: desc)
    }

    private static func causticIndices() -> [UInt16] {
        let columns = Int(causticGrid.x)
        let rows = Int(causticGrid.y)
        let rowStride = columns + 1
        var indices: [UInt16] = []
        indices.reserveCapacity(columns * rows * 6)
        for y in 0..<rows {
            for x in 0..<columns {
                let a = y * rowStride + x
                let c = a + rowStride
                indices += [a, a + 1, c, a + 1, c + 1, c].map(UInt16.init)
            }
        }
        return indices
    }

    private static func loadLibrary(device: MTLDevice) throws -> MTLLibrary {
        if let bundled = Bundle.main.url(forResource: "default", withExtension: "metallib"),
           let lib = try? device.makeLibrary(URL: bundled) {
            return lib
        }
        if let sourceURL = Bundle.module.url(forResource: "WaterShaders", withExtension: "metal")
            ?? Bundle.main.url(forResource: "WaterShaders", withExtension: "metal") {
            let source = try String(contentsOf: sourceURL, encoding: .utf8)
            return try device.makeLibrary(source: source, options: nil)
        }
        throw MetalWaterError.shaderSourceMissing
    }
}
