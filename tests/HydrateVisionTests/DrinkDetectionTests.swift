import CoreGraphics
import Foundation
import HydrateVision
import XCTest

final class DrinkDetectionTests: XCTestCase {
    func testBottleDetectorLoadsCoreMLModelAndRunsInference() throws {
        let modelURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("resources/Models/yolo11n.mlmodelc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: modelURL.path), "Expected compiled CoreML model at \(modelURL.path)")

        let detector = try BottleDetector(modelURL: modelURL, confidenceThreshold: 0.25)
        let syntheticImage = makeTestImage(width: 640, height: 640)
        let detections = try detector.detect(in: syntheticImage)
        XCTAssertTrue(detections.allSatisfy { BottleDetector.drinkwareLabels.contains($0.label) })
        XCTAssertTrue(detections.allSatisfy { $0.confidence >= 0.25 })

        let visionDetector = VisionDrinkDetector(bottleDetector: detector)
        let snapshot = try visionDetector.process(cgImage: syntheticImage, timestamp: 1.0)
        XCTAssertNotEqual(snapshot.status, .confirmed)
        XCTAssertEqual(snapshot.progress, 0.0, accuracy: 1e-6)
    }

    func testHoldingBottleAwayFromFaceDoesNotAccumulateProgress() {
        let tracker = DrinkDetectionTracker(config: DrinkTrackerConfig(requiredDuration: 1.5))
        let bottle = DrinkwareDetection(
            label: "bottle",
            confidence: 0.91,
            boundingBox: CGRect(x: 0.16, y: 0.18, width: 0.12, height: 0.24)
        )
        let handAtBottle = CGPoint(x: 0.22, y: 0.28)
        let mouth = CGPoint(x: 0.54, y: 0.72)

        var lastSnapshot: DrinkTrackingSnapshot?
        for step in 0...45 {
            let t = Double(step) * (1.0 / 15.0)
            lastSnapshot = tracker.update(with: DrinkFrameObservation(
                timestamp: t,
                drinkware: [bottle],
                mouthAnchor: mouth,
                faceScale: 0.15,
                handPoints: [handAtBottle]
            ))
        }

        XCTAssertEqual(lastSnapshot?.status, .bottleVisible)
        XCTAssertEqual(lastSnapshot?.isHeld, true)
        XCTAssertEqual(lastSnapshot?.isAtMouth, false)
        XCTAssertEqual(lastSnapshot?.progress ?? -1, 0.0, accuracy: 1e-6)
    }

    func testSustainedDrinkingConfirmsAfterRequiredDuration() {
        let tracker = DrinkDetectionTracker(config: DrinkTrackerConfig(requiredDuration: 1.5))
        let bottleAtMouth = DrinkwareDetection(
            label: "bottle",
            confidence: 0.88,
            boundingBox: CGRect(x: 0.46, y: 0.50, width: 0.12, height: 0.24)
        )
        let hand = CGPoint(x: 0.52, y: 0.56)
        let mouth = CGPoint(x: 0.52, y: 0.72)

        var confirmedAt: Double?
        var midProgress: Double = 0
        for step in 0...30 {
            let t = Double(step) * 0.1
            let snap = tracker.update(with: DrinkFrameObservation(
                timestamp: t,
                drinkware: [bottleAtMouth],
                mouthAnchor: mouth,
                faceScale: 0.16,
                handPoints: [hand]
            ))
            if abs(t - 0.8) < 0.05 {
                midProgress = snap.progress
                XCTAssertEqual(snap.status, .drinking)
            }
            if snap.status == .confirmed && confirmedAt == nil {
                confirmedAt = t
            }
        }

        XCTAssertGreaterThan(midProgress, 0.45)
        XCTAssertLessThan(midProgress, 0.75)
        XCTAssertNotNil(confirmedAt)
        XCTAssertGreaterThanOrEqual(confirmedAt ?? 0, 1.49)
        XCTAssertLessThanOrEqual(confirmedAt ?? 99, 1.7)
    }

    func testBriefFaceOcclusionAndFrameDropPreservesProgressAndConfirms() {
        let tracker = DrinkDetectionTracker(config: DrinkTrackerConfig(
            requiredDuration: 1.5,
            occlusionGraceSeconds: 0.45,
            mouthMemorySeconds: 3.0
        ))
        let bottleAtMouth = DrinkwareDetection(
            label: "cup",
            confidence: 0.82,
            boundingBox: CGRect(x: 0.45, y: 0.52, width: 0.14, height: 0.20)
        )
        let hand = CGPoint(x: 0.51, y: 0.58)
        let mouth = CGPoint(x: 0.51, y: 0.70)

        var lastSnap: DrinkTrackingSnapshot?
        for step in 0...25 {
            let t = Double(step) * 0.1
            // 0.8s..1.1s: opaque bottle blocks face landmarks AND drops detection for 0.2s
            let faceOccluded = (t >= 0.75 && t <= 1.25)
            let briefDrop = (t >= 0.85 && t <= 1.05)

            let snap = tracker.update(with: DrinkFrameObservation(
                timestamp: t,
                drinkware: briefDrop ? [] : [bottleAtMouth],
                mouthAnchor: faceOccluded ? nil : mouth,
                faceScale: faceOccluded ? nil : 0.16,
                handPoints: briefDrop ? [] : [hand]
            ))
            lastSnap = snap
            if briefDrop {
                XCTAssertGreaterThan(snap.progress, 0.4, "Brief occlusion should not reset progress")
            }
        }

        XCTAssertEqual(lastSnap?.status, .confirmed)
        XCTAssertEqual(lastSnap?.progress ?? 0, 1.0, accuracy: 1e-6)
    }

    func testLoweringBottleEarlyDecaysProgressAndDoesNotConfirm() {
        let tracker = DrinkDetectionTracker(config: DrinkTrackerConfig(requiredDuration: 1.5))
        let bottleAtMouth = DrinkwareDetection(
            label: "bottle",
            confidence: 0.9,
            boundingBox: CGRect(x: 0.46, y: 0.50, width: 0.12, height: 0.24)
        )
        let bottleLowered = DrinkwareDetection(
            label: "bottle",
            confidence: 0.9,
            boundingBox: CGRect(x: 0.20, y: 0.10, width: 0.12, height: 0.24)
        )
        let mouth = CGPoint(x: 0.52, y: 0.72)

        for step in 0...7 {
            let t = Double(step) * 0.1
            _ = tracker.update(with: DrinkFrameObservation(
                timestamp: t,
                drinkware: [bottleAtMouth],
                mouthAnchor: mouth,
                faceScale: 0.16,
                handPoints: [CGPoint(x: 0.52, y: 0.56)]
            ))
        }

        var finalSnap: DrinkTrackingSnapshot?
        for step in 8...35 {
            let t = Double(step) * 0.1
            finalSnap = tracker.update(with: DrinkFrameObservation(
                timestamp: t,
                drinkware: [bottleLowered],
                mouthAnchor: mouth,
                faceScale: 0.16,
                handPoints: [CGPoint(x: 0.25, y: 0.18)]
            ))
        }

        XCTAssertEqual(finalSnap?.status, .bottleVisible)
        XCTAssertEqual(finalSnap?.progress ?? 1.0, 0.0, accuracy: 1e-6)
    }

    private func makeTestImage(width: Int, height: Int) -> CGImage {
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
        ctx.setFillColor(CGColor(red: 0.18, green: 0.22, blue: 0.28, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.25, green: 0.65, blue: 0.85, alpha: 1.0))
        ctx.fill(CGRect(x: width / 3, y: height / 4, width: width / 5, height: height / 2))
        return ctx.makeImage()!
    }
}
