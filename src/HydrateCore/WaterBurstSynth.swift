import Foundation

enum WaterBurstSynth {
    static func burst(seed: UInt64) -> StereoSound {
        var sound = StereoSound(duration: 2.8)
        var rng = SplitMix(seed: seed)
        var splash = [StateFilter(), StateFilter()]
        var swirl = [StateFilter(), StateFilter()]
        var boomPhase = 0.0
        let step = 1.0 / Double(StereoSound.sampleRate)

        sound.transform { i, _, _ in
            let t = Double(i) * step
            boomPhase += (36.0 + 105.0 * exp(-9.0 * t)) * step * 2.0 * .pi
            let boom = Float(tanh(sin(boomPhase) * exp(-3.4 * t) * 1.7) * min(t / 0.004, 1.0))
            let splashEnv = Float(exp(-4.6 * t) * min(t / 0.003, 1.0))
            let swirlEnv = Float(exp(-1.9 * t) * smooth(0.02, 0.22, t))
            let swirlCentre = 420.0 + 190.0 * sin(t * 9.0) + 500.0 * exp(-2.0 * t)

            func channel(_ c: Int) -> Float {
                let n = rng.noise()
                return splash[c].process(n, cutoff: 260.0 + 8_200.0 * exp(-5.2 * t), q: 0.8).low * splashEnv * 0.80
                    + swirl[c].process(n, cutoff: swirlCentre, q: 1.6).band * swirlEnv * 0.50
                    + boom * 0.78
            }
            return (channel(0), channel(1))
        }

        for _ in 0..<190 {
            let t = 0.05 + 1.75 * pow(rng.unit(), 1.7)
            addBubble(
                to: &sound,
                at: t,
                frequency: (320.0 + 1_900.0 * pow(rng.unit(), 1.6)) * (1.0 + 0.25 * t),
                gain: Float((0.05 + 0.13 * rng.unit()) * exp(-0.9 * t)),
                pan: rng.unit(),
                glide: 1.8
            )
        }
        addBubble(to: &sound, at: 0.20, frequency: 587.0, gain: 0.26, pan: 0.38, glide: 2.6)
        addBubble(to: &sound, at: 0.36, frequency: 880.0, gain: 0.22, pan: 0.62, glide: 2.6)

        addReverb(to: &sound, mix: 0.24)
        sound.fadeEdges(attack: 0.001, release: 0.5)
        sound.normalize(peak: 0.85)
        return sound
    }

    private static func smooth(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        Double(WaveField.smoothstep(Float(edge0), Float(edge1), Float(x)))
    }

    private static func addBubble(
        to sound: inout StereoSound,
        at start: Double,
        frequency: Double,
        gain: Float,
        pan: Double,
        glide: Double
    ) {
        let step = 1.0 / Double(StereoSound.sampleRate)
        let first = Int(start / step)
        let decay = 9.0 + frequency * 0.016
        let count = min(Int(6.0 / decay / step), sound.frameCount - first)
        guard count > 0 else { return }
        let leftGain = gain * Float(cos(pan * .pi / 2))
        let rightGain = gain * Float(sin(pan * .pi / 2))
        var phase = 0.0
        for i in 0..<count {
            let t = Double(i) * step
            phase += frequency * (1.0 + glide * t * 3.0) * step * 2.0 * .pi
            let sample = Float(sin(phase) * exp(-decay * t) * min(t / 0.003, 1.0))
            sound.add(first + i, left: sample * leftGain, right: sample * rightGain)
        }
    }

    private static func addReverb(to sound: inout StereoSound, mix: Float) {
        var combs = [[1_557, 1_617, 1_491, 1_422], [1_580, 1_640, 1_514, 1_445]].map { $0.map { DampedComb(length: $0) } }
        var diffusers = [[225, 556], [248, 579]].map { $0.map { Allpass(length: $0) } }
        sound.transform { _, l, r in
            func wet(_ c: Int, _ input: Float) -> Float {
                var sum: Float = 0
                for k in combs[c].indices { sum += combs[c][k].process(input) }
                for k in diffusers[c].indices { sum = diffusers[c][k].process(sum) }
                return sum * 0.25
            }
            return (l + wet(0, l) * mix, r + wet(1, r) * mix)
        }
    }
}

private struct SplitMix {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func unit() -> Double {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return Double((z ^ (z >> 31)) >> 11) * 0x1p-53
    }

    mutating func noise() -> Float {
        Float(unit() * 2.0 - 1.0)
    }
}

private struct StateFilter {
    private var ic1: Float = 0
    private var ic2: Float = 0

    mutating func process(_ input: Float, cutoff: Double, q: Float) -> (low: Float, band: Float) {
        let g = Float(tan(.pi * min(max(cutoff, 4.0), 18_000.0) / Double(StereoSound.sampleRate)))
        let k = 1.0 / q
        let a1 = 1.0 / (1.0 + g * (g + k))
        let v3 = input - ic2
        let v1 = a1 * ic1 + g * a1 * v3
        let v2 = ic2 + g * v1
        ic1 = 2.0 * v1 - ic1
        ic2 = 2.0 * v2 - ic2
        return (v2, v1)
    }
}

private struct DampedComb {
    private var buffer: [Float]
    private var index = 0
    private var damped: Float = 0

    init(length: Int) {
        buffer = [Float](repeating: 0, count: length)
    }

    mutating func process(_ input: Float) -> Float {
        let output = buffer[index]
        damped = output * 0.62 + damped * 0.38
        buffer[index] = input + damped * 0.80
        index = (index + 1) % buffer.count
        return output
    }
}

private struct Allpass {
    private var buffer: [Float]
    private var index = 0

    init(length: Int) {
        buffer = [Float](repeating: 0, count: length)
    }

    mutating func process(_ input: Float) -> Float {
        let delayed = buffer[index]
        buffer[index] = input + delayed * 0.5
        index = (index + 1) % buffer.count
        return delayed - input * 0.5
    }
}
