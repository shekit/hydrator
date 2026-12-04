import CoreGraphics
import HydrateCore
import XCTest

final class BuoyancyTests: XCTestCase {
    func testWindowsStayStationaryUntilWaterReachesThem() {
        let engine = BuoyancyEngine()
        let highWindow = FloatingWindowInput(
            id: 101,
            normalizedFrame: CGRect(x: 0.2, y: 0.65, width: 0.4, height: 0.25)
        )

        var lastPose = FloatingWindowPose(id: 101, normalizedFrame: highWindow.normalizedFrame)
        for i in 0..<60 {
            let t = Float(i) / 60.0
            lastPose = engine.step(windows: [highWindow], fillLevel: 0.25, time: t, dt: 1.0 / 60.0)[0]
        }

        XCTAssertEqual(lastPose.submergedFraction, 0.0, accuracy: 1e-5)
        XCTAssertEqual(lastPose.offsetX, 0.0, accuracy: 1e-5)
        XCTAssertEqual(lastPose.offsetY, 0.0, accuracy: 1e-5)
        XCTAssertEqual(lastPose.rotationRadians, 0.0, accuracy: 1e-5)
    }

    func testSubmergedWindowsFloatTiltWithinBoundsAndSettleOnDrain() {
        let config = BuoyancyConfig()
        let engine = BuoyancyEngine(config: config)
        let windows = [
            FloatingWindowInput(id: 1, normalizedFrame: CGRect(x: 0.1, y: 0.2, width: 0.35, height: 0.3)),
            FloatingWindowInput(id: 2, normalizedFrame: CGRect(x: 0.55, y: 0.4, width: 0.35, height: 0.35))
        ]

        var maxObservedLift: Float = 0
        var maxObservedTilt: Float = 0
        var t: Float = 0
        let dt: Float = 1.0 / 60.0

        for _ in 0..<180 {
            let poses = engine.step(windows: windows, fillLevel: 0.85, time: t, dt: dt, turbulence: 0.6)
            for pose in poses {
                XCTAssertLessThanOrEqual(abs(pose.offsetX), config.maxOffsetX + 1e-5)
                XCTAssertLessThanOrEqual(pose.offsetY, config.maxOffsetY + 1e-5)
                XCTAssertLessThanOrEqual(abs(pose.rotationRadians), config.maxRotationRadians + 1e-5)
                maxObservedLift = max(maxObservedLift, pose.offsetY)
                maxObservedTilt = max(maxObservedTilt, abs(pose.rotationRadians))
            }
            t += dt
        }

        XCTAssertGreaterThan(maxObservedLift, 0.02, "Expected visible upward buoyant float")
        XCTAssertGreaterThan(maxObservedTilt, 0.015, "Expected visible rotational wave tilt")

        var settledPoses: [FloatingWindowPose] = []
        for _ in 0..<180 {
            settledPoses = engine.step(windows: windows, fillLevel: 0.0, time: t, dt: dt, turbulence: 0.0)
            t += dt
        }

        for pose in settledPoses {
            XCTAssertEqual(pose.submergedFraction, 0.0, accuracy: 1e-5)
            XCTAssertEqual(pose.offsetX, 0.0, accuracy: 1e-4)
            XCTAssertEqual(pose.offsetY, 0.0, accuracy: 1e-4)
            XCTAssertEqual(pose.rotationRadians, 0.0, accuracy: 1e-4)
        }
    }

    func testWaveFieldHeightMatchesMonotonicFillAndHasNonZeroSlope() {
        let low = WaveField.surfaceY(x: 0.5, fillLevel: 0.2, time: 1.0)
        let mid = WaveField.surfaceY(x: 0.5, fillLevel: 0.5, time: 1.0)
        let high = WaveField.surfaceY(x: 0.5, fillLevel: 1.0, time: 1.0)

        XCTAssertLessThan(low, mid)
        XCTAssertLessThan(mid, high)
        XCTAssertGreaterThan(high, 1.0, "At full fill, water should cover the entire screen")

        let slopes = stride(from: Float(0.0), through: 1.0, by: 0.05).map {
            abs(WaveField.surfaceSlope(x: $0, fillLevel: 0.5, time: 1.2))
        }
        XCTAssertGreaterThan(slopes.max() ?? 0, 0.05)
    }
}
