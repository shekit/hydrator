import Foundation

public struct StereoSound: Equatable, Sendable {
    public static let sampleRate = 44_100

    public private(set) var left: [Float]
    public private(set) var right: [Float]

    public var frameCount: Int { left.count }
    public var duration: Double { Double(frameCount) / Double(Self.sampleRate) }
    public var peak: Float { max(left.lazy.map(abs).max() ?? 0, right.lazy.map(abs).max() ?? 0) }

    public init(duration: Double) {
        let count = max(1, Int(duration * Double(Self.sampleRate)))
        left = [Float](repeating: 0, count: count)
        right = [Float](repeating: 0, count: count)
    }

    mutating func add(_ index: Int, left l: Float, right r: Float) {
        left[index] += l
        right[index] += r
    }

    mutating func transform(_ body: (_ index: Int, _ left: Float, _ right: Float) -> (Float, Float)) {
        for i in 0..<frameCount {
            (left[i], right[i]) = body(i, left[i], right[i])
        }
    }

    mutating func normalize(peak target: Float) {
        let current = peak
        guard current > 1e-6 else { return }
        let gain = target / current
        transform { _, l, r in (l * gain, r * gain) }
    }

    mutating func fadeEdges(attack: Double, release: Double) {
        let attackFrames = max(1.0, attack * Double(Self.sampleRate))
        let releaseFrames = max(1.0, release * Double(Self.sampleRate))
        let last = Double(frameCount - 1)
        transform { i, l, r in
            let gain = Float(min(1.0, Double(i) / attackFrames, (last - Double(i)) / releaseFrames))
            return (l * gain, r * gain)
        }
    }

    public func wavData() -> Data {
        var data = Data(capacity: 44 + frameCount * 4)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(frameCount * 4)
        data.append(contentsOf: "RIFF".utf8)
        append(36 + byteCount)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(2))
        append(UInt32(Self.sampleRate))
        append(UInt32(Self.sampleRate * 4))
        append(UInt16(4))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(byteCount)
        for i in 0..<frameCount {
            append(Int16(min(max(left[i], -1), 1) * 32_767))
            append(Int16(min(max(right[i], -1), 1) * 32_767))
        }
        return data
    }
}

public enum WaterSoundSynth {
    public static func fill(duration: Double) -> StereoSound {
        let tail = 0.6
        var sound = StereoSound(duration: duration + tail)
        var rng = SplitMix(seed: 11)
        var wash = [StateFilter(), StateFilter()]
        var vessel = [StateFilter(), StateFilter()]
        var rumble = StateFilter()
        var flutter = StateFilter()

        sound.transform { i, _, _ in
            let t = Double(i) / Double(StereoSound.sampleRate)
            let x = min(t / duration, 1.0)
            let flow = flowRate(x)
            let submerge = smooth(0.84, 1.0, x)
            let wobble = flutter.process(rng.noise(), cutoff: 6.0, q: 0.7).low * 9.0
            let level = Float(0.10 + 0.90 * flow) * (1.0 + wobble)
            let cutoff = (420.0 + 3_400.0 * flow) * (1.0 - 0.86 * submerge)
            let resonance = 170.0 + 520.0 * x
            let low = rumble.process(rng.noise(), cutoff: 95.0, q: 0.8).low * 1.6

            func channel(_ c: Int) -> Float {
                let n = rng.noise()
                return (wash[c].process(n, cutoff: cutoff, q: 0.75).low * 0.75
                    + vessel[c].process(n, cutoff: resonance, q: 3.2).band * 0.55 + low) * level
            }
            return (channel(0), channel(1))
        }

        for _ in 0..<Int(duration * 42.0) {
            let x = pow(rng.unit(), 0.8)
            addBubble(
                to: &sound,
                at: x * duration,
                frequency: 240.0 + 1_500.0 * pow(rng.unit(), 2.0),
                gain: Float(0.05 + 0.10 * rng.unit()),
                pan: rng.unit(),
                glide: 1.4
            )
        }
        sound.fadeEdges(attack: 0.18, release: tail)
        sound.normalize(peak: 0.50)
        return sound
    }

    public static func burst() -> StereoSound {
        var sound = StereoSound(duration: 2.8)
        var rng = SplitMix(seed: 29)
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

    public static func drain(duration: Double) -> StereoSound {
        let tail = 0.9
        var sound = StereoSound(duration: duration + tail)
        var rng = SplitMix(seed: 47)
        var wash = [StateFilter(), StateFilter()]
        var throat = [StateFilter(), StateFilter()]
        var gurglePhase = 0.0
        let step = 1.0 / Double(StereoSound.sampleRate)

        sound.transform { i, _, _ in
            let t = Double(i) * step
            let x = min(t / duration, 1.0)
            let flow = 4.0 * x * (1.0 - x)
            gurglePhase += (5.0 + 10.0 * x * x) * step * 2.0 * .pi
            let pulse = pow(0.5 + 0.5 * sin(gurglePhase + 1.2 * sin(gurglePhase * 0.37)), 2.0)
            let washEnv = Float(0.85 * flow)
            let gurgleEnv = Float(pulse * smooth(0.25, 0.75, x) * (1.0 - smooth(0.90, 1.0, x)))

            func channel(_ c: Int) -> Float {
                let n = rng.noise()
                return wash[c].process(n, cutoff: 280.0 + 2_700.0 * flow * (1.0 - 0.55 * x), q: 0.8).low * washEnv
                    + throat[c].process(n, cutoff: 210.0 + 260.0 * pulse + 170.0 * x, q: 4.5).band * gurgleEnv * 0.95
            }
            return (channel(0), channel(1))
        }

        for _ in 0..<Int(duration * 22.0) {
            addBubble(
                to: &sound,
                at: duration * (0.15 + 0.85 * rng.unit()),
                frequency: 180.0 + 620.0 * rng.unit(),
                gain: Float(0.07 + 0.11 * rng.unit()),
                pan: rng.unit(),
                glide: 1.1
            )
        }
        for (offset, frequency) in [(0.06, 920.0), (0.24, 1_180.0), (0.52, 1_010.0)] {
            addBubble(to: &sound, at: duration + offset, frequency: frequency, gain: 0.17, pan: rng.unit(), glide: 3.2)
        }
        addReverb(to: &sound, mix: 0.18)
        sound.fadeEdges(attack: 0.06, release: 0.35)
        sound.normalize(peak: 0.48)
        return sound
    }

    public static func ambience() -> StereoSound {
        let length = 8.0
        let overlap = 1.0
        var bed = StereoSound(duration: length + overlap)
        var rng = SplitMix(seed: 83)
        var deep = [StateFilter(), StateFilter()]
        var body = [StateFilter(), StateFilter()]

        bed.transform { i, _, _ in
            let t = Double(i) / Double(StereoSound.sampleRate)
            let swell = Float(0.72 + 0.28 * sin(t / length * 4.0 * .pi))
            func channel(_ c: Int) -> Float {
                let n = rng.noise()
                return deep[c].process(n, cutoff: 130.0, q: 0.9).low * 1.5
                    + body[c].process(n, cutoff: 430.0, q: 0.7).low * 0.45 * swell
            }
            return (channel(0), channel(1))
        }

        var loop = StereoSound(duration: length)
        let fadeFrames = bed.frameCount - loop.frameCount
        for i in 0..<loop.frameCount {
            guard i < fadeFrames else {
                loop.add(i, left: bed.left[i], right: bed.right[i])
                continue
            }
            let angle = Float(i) / Float(fadeFrames) * .pi / 2
            let j = i + loop.frameCount
            loop.add(
                i,
                left: bed.left[i] * sin(angle) + bed.left[j] * cos(angle),
                right: bed.right[i] * sin(angle) + bed.right[j] * cos(angle)
            )
        }
        for _ in 0..<15 {
            addBubble(
                to: &loop,
                at: 0.3 + (length - 0.8) * rng.unit(),
                frequency: 300.0 + 700.0 * rng.unit(),
                gain: Float(0.03 + 0.05 * rng.unit()),
                pan: rng.unit(),
                glide: 1.5
            )
        }
        loop.normalize(peak: 0.14)
        return loop
    }

    private static func flowRate(_ x: Double) -> Double {
        let c = x < 0.5 ? x : 1.0 - x
        return min(4.0 * c * c, 1.0)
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
