import Foundation

public struct WaveField: Sendable {
    public static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        guard edge1 > edge0 else { return x < edge0 ? 0.0 : 1.0 }
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    public static func baseHeight(fillLevel: Float) -> Float {
        let clamped = min(max(fillLevel, 0.0), 1.0)
        if clamped <= 0.0001 { return -0.05 }
        return -0.02 + clamped * 1.08
    }

    public static func amplitude(fillLevel: Float, turbulence: Float) -> Float {
        let clamped = min(max(fillLevel, 0.0), 1.0)
        if clamped <= 0.0001 { return 0.0 }
        let entryRamp = smoothstep(0.0, 0.08, clamped)
        let extra = min(max(turbulence, 0.0), 1.5)
        return (0.016 + 0.012 * extra) * entryRamp
    }

    public static func waveOffset(x: Float, fillLevel: Float, time: Float, turbulence: Float = 0.25) -> Float {
        let amp = amplitude(fillLevel: fillLevel, turbulence: turbulence)
        guard amp > 0 else { return 0.0 }
        let w1 = sinf(x * 7.5 + time * 2.4) * 0.50
        let w2 = sinf(x * 14.2 - time * 3.1 + 1.3) * 0.28
        let w3 = sinf(x * 24.8 + time * 4.3 + 2.7) * 0.14
        let w4 = sinf(x * 41.0 - time * 5.6 + 0.6) * 0.08
        return amp * (w1 + w2 + w3 + w4)
    }

    public static func surfaceY(x: Float, fillLevel: Float, time: Float, turbulence: Float = 0.25) -> Float {
        baseHeight(fillLevel: fillLevel) + waveOffset(x: x, fillLevel: fillLevel, time: time, turbulence: turbulence)
    }

    public static func surfaceSlope(x: Float, fillLevel: Float, time: Float, turbulence: Float = 0.25) -> Float {
        let amp = amplitude(fillLevel: fillLevel, turbulence: turbulence)
        guard amp > 0 else { return 0.0 }
        let dw1 = cosf(x * 7.5 + time * 2.4) * 7.5 * 0.50
        let dw2 = cosf(x * 14.2 - time * 3.1 + 1.3) * 14.2 * 0.28
        let dw3 = cosf(x * 24.8 + time * 4.3 + 2.7) * 24.8 * 0.14
        let dw4 = cosf(x * 41.0 - time * 5.6 + 0.6) * 41.0 * 0.08
        return amp * (dw1 + dw2 + dw3 + dw4)
    }
}
