import CoreGraphics
import Foundation
import HydrateVision
import XCTest

final class MobileCLIPDrinkTests: XCTestCase {
    func testMobileCLIPModelLoadsAndClassifiesTestImage() throws {
        let modelURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("resources/Models/mobileclip2_s2_image.mlmodelc")
        let promptsURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("resources/Models/drink_prompts.json")

        let classifier = try MobileCLIPDrinkClassifier(modelURL: modelURL, promptsURL: promptsURL)
        let img = makeSampleImage(width: 320, height: 240)
        let result = try classifier.classify(cgImage: img, timestamp: 1.0)

        XCTAssertEqual(result.scores.count, 5)
        let probSum = result.scores.reduce(0.0) { $0 + $1.probability }
        XCTAssertEqual(probSum, 1.0, accuracy: 1e-4)
        XCTAssertGreaterThan(result.cropRect.width, 0.2)
    }

    func testCLIPTrackerConfirmsAt55PercentThresholdAndAutoDrainsOnAbsence() {
        let tracker = CLIPDrinkSessionTracker(config: CLIPDrinkTrackerConfig(
            threshold: 0.55,
            requiredDuration: 1.2,
            absenceAutoDrainSeconds: 5.0
        ))

        let notDrinking = CLIPDrinkClassification(
            drinkingProbability: 0.40,
            scores: [],
            cropRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            faceDetected: true,
            inferenceMs: 8.0,
            topCategoryID: "idle_desk"
        )
        let drinking = CLIPDrinkClassification(
            drinkingProbability: 0.72,
            scores: [],
            cropRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            faceDetected: true,
            inferenceMs: 8.0,
            topCategoryID: "drinking"
        )

        var snap = tracker.update(with: notDrinking, timestamp: 0.0)
        for step in 1...10 {
            snap = tracker.update(with: notDrinking, timestamp: Double(step) * 0.1)
        }
        XCTAssertEqual(snap.progress, 0.0, accuracy: 1e-6)
        XCTAssertFalse(snap.shouldAutoDrainForAbsence)

        // Sustained drinking >= 1.2s confirms
        for step in 11...25 {
            snap = tracker.update(with: drinking, timestamp: Double(step) * 0.1)
        }
        XCTAssertEqual(snap.status, .confirmed)
        XCTAssertEqual(snap.progress, 1.0, accuracy: 1e-6)

        // Absence for >= 5s triggers auto-drain
        tracker.reset()
        let absent = CLIPDrinkClassification(
            drinkingProbability: 0.05,
            scores: [],
            cropRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            faceDetected: false,
            inferenceMs: 8.0,
            topCategoryID: "idle_desk"
        )
        var absentSnap = tracker.update(with: absent, timestamp: 0.0)
        for step in 1...22 {
            absentSnap = tracker.update(with: absent, timestamp: Double(step) * 0.25)
        }
        XCTAssertTrue(absentSnap.shouldAutoDrainForAbsence)
        XCTAssertNotEqual(absentSnap.status, .confirmed)
    }

    private func makeSampleImage(width: Int, height: Int) -> CGImage {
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
        ctx.setFillColor(CGColor(red: 0.15, green: 0.2, blue: 0.25, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }
}
