import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Vision

public final class VisionDrinkDetector {
    public let bottleDetector: BottleDetector
    public let tracker: DrinkDetectionTracker

    public init(bottleDetector: BottleDetector, tracker: DrinkDetectionTracker = DrinkDetectionTracker()) {
        self.bottleDetector = bottleDetector
        self.tracker = tracker
    }

    public convenience init(
        modelURL: URL? = nil,
        confidenceThreshold: Float = 0.25,
        trackerConfig: DrinkTrackerConfig = DrinkTrackerConfig()
    ) throws {
        let detector = try BottleDetector(modelURL: modelURL, confidenceThreshold: confidenceThreshold)
        self.init(bottleDetector: detector, tracker: DrinkDetectionTracker(config: trackerConfig))
    }

    public func reset() {
        tracker.reset()
    }

    public func process(
        pixelBuffer: CVPixelBuffer,
        timestamp: Double,
        orientation: CGImagePropertyOrientation = .up
    ) throws -> DrinkTrackingSnapshot {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        return try runRequests(handler: handler, timestamp: timestamp)
    }

    public func process(cgImage: CGImage, timestamp: Double) throws -> DrinkTrackingSnapshot {
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        return try runRequests(handler: handler, timestamp: timestamp)
    }

    private func runRequests(handler: VNImageRequestHandler, timestamp: Double) throws -> DrinkTrackingSnapshot {
        let coreMLReq = bottleDetector.makeRequest()
        let bodyPoseReq = VNDetectHumanBodyPoseRequest()
        let handPoseReq = VNDetectHumanHandPoseRequest()
        handPoseReq.maximumHandCount = 2

        try handler.perform([coreMLReq, bodyPoseReq, handPoseReq])

        let objectObs = (coreMLReq.results as? [VNRecognizedObjectObservation]) ?? []
        let drinkware = BottleDetector.filterDrinkwareObservations(
            objectObs,
            confidenceThreshold: bottleDetector.confidenceThreshold
        )

        var handPoints: [CGPoint] = []
        var mouthAnchor: CGPoint?
        var faceScale: CGFloat?

        if let body = bodyPoseReq.results?.first {
            let (mouth, scale, wrists) = extractBodyAnchors(from: body)
            mouthAnchor = mouth
            faceScale = scale
            handPoints.append(contentsOf: wrists)
        }

        if let hands = handPoseReq.results {
            for hand in hands {
                handPoints.append(contentsOf: extractHandPoints(from: hand))
            }
        }

        let observation = DrinkFrameObservation(
            timestamp: timestamp,
            drinkware: drinkware,
            mouthAnchor: mouthAnchor,
            faceScale: faceScale,
            handPoints: handPoints
        )
        return tracker.update(with: observation)
    }

    private func extractBodyAnchors(
        from observation: VNHumanBodyPoseObservation
    ) -> (mouth: CGPoint?, faceScale: CGFloat?, wrists: [CGPoint]) {
        func point(_ joint: VNHumanBodyPoseObservation.JointName, minConf: Float = 0.25) -> CGPoint? {
            guard let p = try? observation.recognizedPoint(joint), p.confidence >= minConf else {
                return nil
            }
            return CGPoint(x: p.location.x, y: p.location.y)
        }

        let nose = point(.nose)
        let neck = point(.neck)
        let leftEye = point(.leftEye)
        let rightEye = point(.rightEye)
        let leftShoulder = point(.leftShoulder)
        let rightShoulder = point(.rightShoulder)

        var wrists: [CGPoint] = []
        if let lw = point(.leftWrist, minConf: 0.2) { wrists.append(lw) }
        if let rw = point(.rightWrist, minConf: 0.2) { wrists.append(rw) }

        var faceScale: CGFloat?
        if let ls = leftShoulder, let rs = rightShoulder {
            let shoulderSpan = hypot(ls.x - rs.x, ls.y - rs.y)
            faceScale = shoulderSpan * 0.42
        } else if let le = leftEye, let re = rightEye {
            faceScale = hypot(le.x - re.x, le.y - re.y) * 2.4
        }

        let mouth: CGPoint?
        if let nose, let neck {
            let dy = max(nose.y - neck.y, 0.04)
            mouth = CGPoint(x: nose.x, y: nose.y - dy * 0.28)
        } else if let nose {
            let offset = (faceScale ?? 0.16) * 0.22
            mouth = CGPoint(x: nose.x, y: max(0.0, nose.y - offset))
        } else if let le = leftEye, let re = rightEye {
            let midX = (le.x + re.x) * 0.5
            let midY = (le.y + re.y) * 0.5
            let offset = (faceScale ?? 0.16) * 0.42
            mouth = CGPoint(x: midX, y: max(0.0, midY - offset))
        } else if let ls = leftShoulder, let rs = rightShoulder {
            // Shoulders remain visible even when a bottle fully covers the face
            let midX = (ls.x + rs.x) * 0.5
            let midY = (ls.y + rs.y) * 0.5
            let span = hypot(ls.x - rs.x, ls.y - rs.y)
            mouth = CGPoint(x: midX, y: min(1.0, midY + span * 0.34))
        } else {
            mouth = nil
        }

        return (mouth, faceScale, wrists)
    }

    private func extractHandPoints(from observation: VNHumanHandPoseObservation) -> [CGPoint] {
        let joints: [VNHumanHandPoseObservation.JointName] = [
            .wrist, .middleMCP, .thumbTip, .indexTip
        ]
        return joints.compactMap { joint in
            guard let p = try? observation.recognizedPoint(joint), p.confidence >= 0.2 else {
                return nil
            }
            return CGPoint(x: p.location.x, y: p.location.y)
        }
    }
}
