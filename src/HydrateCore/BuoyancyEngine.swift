import CoreGraphics
import Foundation

public struct FloatingWindowInput: Equatable, Sendable {
    public let id: UInt32
    /// Normalized screen-local frame with origin at bottom-left (`y = 0` bottom, `y = 1` top).
    public let normalizedFrame: CGRect

    public init(id: UInt32, normalizedFrame: CGRect) {
        self.id = id
        self.normalizedFrame = normalizedFrame
    }
}

public struct FloatingWindowPose: Equatable, Sendable {
    public let id: UInt32
    public let normalizedFrame: CGRect
    public let offsetX: Float
    public let offsetY: Float
    public let rotationRadians: Float
    public let submergedFraction: Float

    public init(
        id: UInt32,
        normalizedFrame: CGRect,
        offsetX: Float = 0,
        offsetY: Float = 0,
        rotationRadians: Float = 0,
        submergedFraction: Float = 0
    ) {
        self.id = id
        self.normalizedFrame = normalizedFrame
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.rotationRadians = rotationRadians
        self.submergedFraction = submergedFraction
    }
}

public struct BuoyancyConfig: Equatable, Sendable {
    public var maxOffsetX: Float
    public var maxOffsetY: Float
    public var maxRotationRadians: Float
    public var springStiffness: Float
    public var springDamping: Float

    public init(
        maxOffsetX: Float = 0.038,
        maxOffsetY: Float = 0.095,
        maxRotationRadians: Float = 0.13,
        springStiffness: Float = 26.0,
        springDamping: Float = 7.4
    ) {
        self.maxOffsetX = maxOffsetX
        self.maxOffsetY = maxOffsetY
        self.maxRotationRadians = maxRotationRadians
        self.springStiffness = springStiffness
        self.springDamping = springDamping
    }
}

public final class BuoyancyEngine {
    private struct BodyState {
        var offsetX: Float = 0
        var offsetY: Float = 0
        var velX: Float = 0
        var velY: Float = 0
        var angle: Float = 0
        var angularVel: Float = 0
        var submergedFraction: Float = 0
    }

    public let config: BuoyancyConfig
    private var states: [UInt32: BodyState] = [:]

    public init(config: BuoyancyConfig = BuoyancyConfig()) {
        self.config = config
    }

    public func reset() {
        states.removeAll()
    }

    @discardableResult
    public func step(
        windows: [FloatingWindowInput],
        fillLevel: Float,
        time: Float,
        dt: Float,
        turbulence: Float = 0.25
    ) -> [FloatingWindowPose] {
        let clampedDt = min(max(dt, 0.0), 0.05)
        let activeIDs = Set(windows.map(\.id))
        states = states.filter { activeIDs.contains($0.key) }

        return windows.map { window in
            var body = states[window.id] ?? BodyState()
            let seed = phaseSeed(for: window.id)
            let midX = Float(window.normalizedFrame.midX)
            let minY = Float(window.normalizedFrame.minY)
            let height = max(Float(window.normalizedFrame.height), 0.05)

            let waterY = WaveField.surfaceY(x: midX, fillLevel: fillLevel, time: time, turbulence: turbulence)
            let slope = WaveField.surfaceSlope(x: midX, fillLevel: fillLevel, time: time, turbulence: turbulence)
            let waveDelta = WaveField.waveOffset(x: midX, fillLevel: fillLevel, time: time, turbulence: turbulence)

            let rawSubmerged = (waterY - minY) / height
            let submerged = fillLevel <= 0.0001 ? 0.0 : min(max(rawSubmerged, 0.0), 1.0)
            body.submergedFraction = submerged

            let targetX: Float
            let targetY: Float
            let targetAngle: Float
            let stiffness: Float
            let damping: Float

            if submerged <= 0.001 {
                targetX = 0
                targetY = 0
                targetAngle = 0
                stiffness = config.springStiffness * 1.9
                damping = config.springDamping * 1.6
            } else {
                let floatWeight = min(max(submerged, 0.0), 1.0)
                let sizeAttenuation = min(max(1.25 - Float(window.normalizedFrame.width) * 0.55, 0.55), 1.15)
                let lift = 0.048 * powf(floatWeight, 0.75) * sizeAttenuation
                let bob = sinf(time * 2.15 + seed) * 0.015 * floatWeight
                let swell = waveDelta * 0.75 * floatWeight
                targetY = clamp(lift + bob + swell, -config.maxOffsetY * 0.35, config.maxOffsetY)

                let drift = sinf(time * 1.15 + seed * 1.9) * 0.017 * floatWeight
                    + cosf(time * 0.75 + Float(window.normalizedFrame.midY) * 4.0 + seed) * 0.008 * floatWeight
                targetX = clamp(drift * sizeAttenuation, -config.maxOffsetX, config.maxOffsetX)

                let waveTilt = atanf(slope) * 0.38 * floatWeight
                let roll = sinf(time * 1.45 + seed * 2.7) * 0.045 * floatWeight * sizeAttenuation
                targetAngle = clamp(waveTilt + roll, -config.maxRotationRadians, config.maxRotationRadians)

                stiffness = config.springStiffness
                damping = config.springDamping
            }

            if clampedDt > 0 {
                let ax = (targetX - body.offsetX) * stiffness - body.velX * damping
                let ay = (targetY - body.offsetY) * stiffness - body.velY * damping
                let aa = (targetAngle - body.angle) * stiffness - body.angularVel * damping

                body.velX += ax * clampedDt
                body.velY += ay * clampedDt
                body.angularVel += aa * clampedDt

                body.offsetX = clamp(body.offsetX + body.velX * clampedDt, -config.maxOffsetX, config.maxOffsetX)
                body.offsetY = clamp(body.offsetY + body.velY * clampedDt, -config.maxOffsetY * 0.4, config.maxOffsetY)
                body.angle = clamp(body.angle + body.angularVel * clampedDt, -config.maxRotationRadians, config.maxRotationRadians)

                if submerged <= 0.001,
                   abs(body.offsetX) < 1e-4, abs(body.velX) < 1e-3,
                   abs(body.offsetY) < 1e-4, abs(body.velY) < 1e-3,
                   abs(body.angle) < 1e-4, abs(body.angularVel) < 1e-3 {
                    body.offsetX = 0
                    body.offsetY = 0
                    body.angle = 0
                    body.velX = 0
                    body.velY = 0
                    body.angularVel = 0
                }
            }

            states[window.id] = body
            return FloatingWindowPose(
                id: window.id,
                normalizedFrame: window.normalizedFrame,
                offsetX: body.offsetX,
                offsetY: body.offsetY,
                rotationRadians: body.angle,
                submergedFraction: body.submergedFraction
            )
        }
    }

    private func phaseSeed(for id: UInt32) -> Float {
        let mixed = id &* 2_654_435_761
        return Float(mixed % 6283) / 1000.0
    }

    private func clamp(_ value: Float, _ lo: Float, _ hi: Float) -> Float {
        min(max(value, lo), hi)
    }
}
