import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import ImageIO
import Vision

public struct PromptCategoryEmbedding: Codable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let isPositive: Bool
    public let embedding: [Float]
}

public struct DrinkPromptsBundle: Codable, Equatable, Sendable {
    public let model: String
    public let imageSize: Int
    public let embeddingDim: Int
    public let logitScale: Float
    public let categories: [PromptCategoryEmbedding]
}

public struct CategoryScore: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let isPositive: Bool
    public let cosineSimilarity: Double
    public let probability: Double
}

public struct CLIPDrinkClassification: Equatable, Sendable {
    public let drinkingProbability: Double
    public let scores: [CategoryScore]
    /// Vision normalized crop rectangle (origin bottom-left, 0...1) fed into MobileCLIP2.
    public let cropRect: CGRect
    public let faceDetected: Bool
    public let inferenceMs: Double
    public let topCategoryID: String

    public init(
        drinkingProbability: Double,
        scores: [CategoryScore],
        cropRect: CGRect,
        faceDetected: Bool,
        inferenceMs: Double,
        topCategoryID: String
    ) {
        self.drinkingProbability = drinkingProbability
        self.scores = scores
        self.cropRect = cropRect
        self.faceDetected = faceDetected
        self.inferenceMs = inferenceMs
        self.topCategoryID = topCategoryID
    }

    public func isDrinking(threshold: Double = 0.55) -> Bool {
        drinkingProbability >= threshold && topCategoryID == "drinking"
    }
}

public enum MobileCLIPClassifierError: Error, CustomStringConvertible {
    case modelNotFound
    case promptsNotFound
    case invalidModel(String)
    case missingOutputEmbedding

    public var description: String {
        switch self {
        case .modelNotFound:
            return "mobileclip2_s2_image.mlmodelc not found"
        case .promptsNotFound:
            return "drink_prompts.json not found"
        case .invalidModel(let msg):
            return "MobileCLIP2 load error: \(msg)"
        case .missingOutputEmbedding:
            return "MobileCLIP2 returned no feature vector"
        }
    }
}

public final class MobileCLIPDrinkClassifier {
    public let visionModel: VNCoreMLModel
    public let prompts: DrinkPromptsBundle
    public let temperatureScale: Float

    private var lastFaceCrop: CGRect?
    private var lastFaceTimestamp: Double = 0
    private let faceCropMemorySeconds: Double = 3.0

    public init(
        modelURL: URL? = nil,
        promptsURL: URL? = nil,
        temperatureScale: Float? = nil
    ) throws {
        guard let resolvedModel = modelURL ?? Self.defaultResourceURL(name: "mobileclip2_s2_image", ext: "mlmodelc") else {
            throw MobileCLIPClassifierError.modelNotFound
        }
        guard let resolvedPrompts = promptsURL ?? Self.defaultResourceURL(name: "drink_prompts", ext: "json") else {
            throw MobileCLIPClassifierError.promptsNotFound
        }

        let promptData = try Data(contentsOf: resolvedPrompts)
        let decodedPrompts = try JSONDecoder().decode(DrinkPromptsBundle.self, from: promptData)

        let config = MLModelConfiguration()
        config.computeUnits = .all
        do {
            let mlModel = try MLModel(contentsOf: resolvedModel, configuration: config)
            self.visionModel = try VNCoreMLModel(for: mlModel)
        } catch {
            throw MobileCLIPClassifierError.invalidModel(error.localizedDescription)
        }
        self.prompts = decodedPrompts
        // Calibrated softmax temperature (MobileCLIP2 logitScale ~ 50-100; 30 gives smooth readable probabilities)
        self.temperatureScale = temperatureScale ?? min(max(decodedPrompts.logitScale * 0.45, 22.0), 40.0)
    }

    public static func defaultResourceURL(name: String, ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            return url
        }
        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Models") {
            return url
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let local = cwd.appendingPathComponent("resources/Models/\(name).\(ext)")
        if FileManager.default.fileExists(atPath: local.path) {
            return local
        }
        return nil
    }

    public func reset() {
        lastFaceCrop = nil
        lastFaceTimestamp = 0
    }

    public func classify(
        pixelBuffer: CVPixelBuffer,
        timestamp: Double,
        orientation: CGImagePropertyOrientation = .upMirrored
    ) throws -> CLIPDrinkClassification {
        let t0 = ProcessInfo.processInfo.systemUptime
        let width = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let height = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        return try runClassification(handler: handler, imageAspect: width / max(height, 1), timestamp: timestamp, startTime: t0)
    }

    public func classify(cgImage: CGImage, timestamp: Double) throws -> CLIPDrinkClassification {
        let t0 = ProcessInfo.processInfo.systemUptime
        let aspect = CGFloat(cgImage.width) / max(CGFloat(cgImage.height), 1)
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        return try runClassification(handler: handler, imageAspect: aspect, timestamp: timestamp, startTime: t0)
    }

    private func runClassification(
        handler: VNImageRequestHandler,
        imageAspect: CGFloat,
        timestamp: Double,
        startTime: Double
    ) throws -> CLIPDrinkClassification {
        // 1. Fast face detection to center the crop on head + upper chest
        let faceReq = VNDetectFaceRectanglesRequest()
        try? handler.perform([faceReq])

        let faceDetected: Bool
        let cropRect: CGRect
        if let primaryFace = faceReq.results?.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }) {
            faceDetected = true
            let computed = computeUpperBodySquareCrop(faceBox: primaryFace.boundingBox, imageAspect: imageAspect)
            lastFaceCrop = computed
            lastFaceTimestamp = timestamp
            cropRect = computed
        } else {
            faceDetected = false
            if let cached = lastFaceCrop, (timestamp - lastFaceTimestamp) <= faceCropMemorySeconds {
                cropRect = cached
            } else {
                cropRect = computeCenterSquareCrop(imageAspect: imageAspect)
            }
        }

        // 2. Single-pass MobileCLIP2 CoreML image encoder on cropped ROI
        let clipReq = VNCoreMLRequest(model: visionModel)
        clipReq.imageCropAndScaleOption = .scaleFill
        clipReq.regionOfInterest = cropRect
        try handler.perform([clipReq])

        guard
            let obs = clipReq.results?.first as? VNCoreMLFeatureValueObservation,
            let array = obs.featureValue.multiArrayValue
        else {
            throw MobileCLIPClassifierError.missingOutputEmbedding
        }

        let imageVec = extractNormalizedVector(from: array)
        let scores = scoreCategories(imageEmbedding: imageVec)
        let drinkingProb = scores.first(where: { $0.isPositive })?.probability ?? 0.0
        let topID = scores.max(by: { $0.probability < $1.probability })?.id ?? "idle_desk"
        let elapsedMs = (ProcessInfo.processInfo.systemUptime - startTime) * 1000.0

        return CLIPDrinkClassification(
            drinkingProbability: drinkingProb,
            scores: scores,
            cropRect: cropRect,
            faceDetected: faceDetected,
            inferenceMs: elapsedMs,
            topCategoryID: topID
        )
    }

    private func computeUpperBodySquareCrop(faceBox: CGRect, imageAspect: CGFloat) -> CGRect {
        // Make a square crop in pixel space centered slightly below the face so bottle + mouth + hand are framed
        let cropH = min(max(faceBox.height * 2.65, 0.58), 0.96)
        let cropW = min(cropH / max(imageAspect, 0.5), 0.98)
        let centerX = faceBox.midX
        let centerY = faceBox.midY - faceBox.height * 0.28

        let x = min(max(centerX - cropW * 0.5, 0.0), max(0.0, 1.0 - cropW))
        let y = min(max(centerY - cropH * 0.5, 0.0), max(0.0, 1.0 - cropH))
        return CGRect(x: x, y: y, width: cropW, height: cropH)
    }

    private func computeCenterSquareCrop(imageAspect: CGFloat) -> CGRect {
        if imageAspect >= 1.0 {
            let w = min(1.0 / imageAspect, 1.0)
            return CGRect(x: (1.0 - w) * 0.5, y: 0.0, width: w, height: 1.0)
        } else {
            let h = min(imageAspect, 1.0)
            return CGRect(x: 0.0, y: (1.0 - h) * 0.5, width: 1.0, height: h)
        }
    }

    private func extractNormalizedVector(from multiArray: MLMultiArray) -> [Float] {
        let count = multiArray.count
        var vec = [Float](repeating: 0, count: count)
        if multiArray.dataType == .float32 {
            let ptr = multiArray.dataPointer.bindMemory(to: Float.self, capacity: count)
            for i in 0..<count { vec[i] = ptr[i] }
        } else {
            for i in 0..<count { vec[i] = multiArray[i].floatValue }
        }
        var normSq: Float = 0
        for v in vec { normSq += v * v }
        let invNorm = normSq > 1e-12 ? (1.0 / sqrtf(normSq)) : 1.0
        for i in 0..<count { vec[i] *= invNorm }
        return vec
    }

    private func scoreCategories(imageEmbedding: [Float]) -> [CategoryScore] {
        let sims: [Float] = prompts.categories.map { cat in
            let n = min(cat.embedding.count, imageEmbedding.count)
            var dot: Float = 0
            for i in 0..<n { dot += cat.embedding[i] * imageEmbedding[i] }
            return dot
        }

        let logits = sims.map { $0 * temperatureScale }
        let maxLogit = logits.max() ?? 0
        let exps = logits.map { expf($0 - maxLogit) }
        let sumExp = max(exps.reduce(0, +), 1e-9)

        return zip(prompts.categories, zip(sims, exps)).map { cat, pair in
            CategoryScore(
                id: cat.id,
                label: cat.label,
                isPositive: cat.isPositive,
                cosineSimilarity: Double(pair.0),
                probability: Double(pair.1 / sumExp)
            )
        }
    }
}
