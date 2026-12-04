import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import ImageIO
import Vision

public struct DrinkwareDetection: Equatable, Sendable {
    public let label: String
    public let confidence: Float
    /// Vision normalized bounding box (origin at bottom-left, values in 0...1).
    public let boundingBox: CGRect

    public init(label: String, confidence: Float, boundingBox: CGRect) {
        self.label = label
        self.confidence = confidence
        self.boundingBox = boundingBox
    }
}

public enum BottleDetectorError: Error, CustomStringConvertible {
    case modelNotFound
    case modelLoadFailed(String)

    public var description: String {
        switch self {
        case .modelNotFound:
            return "yolo11n.mlmodelc not found in app bundle or resources/Models"
        case .modelLoadFailed(let reason):
            return "Failed to load CoreML model: \(reason)"
        }
    }
}

public final class BottleDetector {
    public static let drinkwareLabels: Set<String> = ["bottle", "cup", "wine glass"]

    public let visionModel: VNCoreMLModel
    public let confidenceThreshold: Float

    public init(modelURL: URL? = nil, confidenceThreshold: Float = 0.25) throws {
        guard let resolvedURL = modelURL ?? Self.defaultModelURL() else {
            throw BottleDetectorError.modelNotFound
        }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        do {
            let compiledURL: URL
            if resolvedURL.pathExtension == "mlpackage" || resolvedURL.pathExtension == "mlmodel" {
                compiledURL = try MLModel.compileModel(at: resolvedURL)
            } else {
                compiledURL = resolvedURL
            }
            let mlModel = try MLModel(contentsOf: compiledURL, configuration: config)
            self.visionModel = try VNCoreMLModel(for: mlModel)
            self.confidenceThreshold = confidenceThreshold
        } catch {
            throw BottleDetectorError.modelLoadFailed(error.localizedDescription)
        }
    }

    public static func defaultModelURL() -> URL? {
        if let mainURL = Bundle.main.url(forResource: "yolo11n", withExtension: "mlmodelc") {
            return mainURL
        }
        if let mainSubURL = Bundle.main.url(forResource: "yolo11n", withExtension: "mlmodelc", subdirectory: "Models") {
            return mainSubURL
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let repoModel = cwd.appendingPathComponent("resources/Models/yolo11n.mlmodelc")
        if FileManager.default.fileExists(atPath: repoModel.path) {
            return repoModel
        }
        return nil
    }

    public func makeRequest() -> VNCoreMLRequest {
        let request = VNCoreMLRequest(model: visionModel)
        request.imageCropAndScaleOption = .scaleFill
        return request
    }

    public func detect(in cgImage: CGImage) throws -> [DrinkwareDetection] {
        let request = makeRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try handler.perform([request])
        let observations = (request.results as? [VNRecognizedObjectObservation]) ?? []
        return Self.filterDrinkwareObservations(observations, confidenceThreshold: confidenceThreshold)
    }

    public func detect(
        in pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation = .up
    ) throws -> [DrinkwareDetection] {
        let request = makeRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        try handler.perform([request])
        let observations = (request.results as? [VNRecognizedObjectObservation]) ?? []
        return Self.filterDrinkwareObservations(observations, confidenceThreshold: confidenceThreshold)
    }

    public static func filterDrinkwareObservations(
        _ observations: [VNRecognizedObjectObservation],
        confidenceThreshold: Float = 0.25
    ) -> [DrinkwareDetection] {
        observations.compactMap { obs in
            guard let match = obs.labels.first(where: {
                drinkwareLabels.contains($0.identifier.lowercased()) && $0.confidence >= confidenceThreshold
            }) else {
                return nil
            }
            return DrinkwareDetection(
                label: match.identifier.lowercased(),
                confidence: match.confidence,
                boundingBox: obs.boundingBox
            )
        }
        .sorted { $0.confidence > $1.confidence }
    }
}
