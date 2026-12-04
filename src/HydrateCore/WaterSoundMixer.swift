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

    public init(left: [Float], right: [Float]) {
        precondition(left.count == right.count && !left.isEmpty)
        self.left = left
        self.right = right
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

    mutating func level(rms target: Float, peakLimit: Float) {
        let energy = zip(left, right).reduce(0.0) { $0 + Double($1.0 * $1.0 + $1.1 * $1.1) }
        let rms = Float((energy / Double(frameCount * 2)).squareRoot())
        guard rms > 1e-6 else { return }
        let gain = min(target / rms, peakLimit / peak)
        transform { _, l, r in (l * gain, r * gain) }
    }

    mutating func softLimit(knee: Float, ceiling: Float) {
        func limit(_ x: Float) -> Float {
            let excess = abs(x) - knee
            guard excess > 0 else { return x }
            let room = ceiling - knee
            return (knee + room * tanh(excess / room)) * (x < 0 ? -1 : 1)
        }
        transform { _, l, r in (limit(l), limit(r)) }
    }

    mutating func mix(_ other: StereoSound) {
        for i in 0..<min(frameCount, other.frameCount) {
            add(i, left: other.left[i], right: other.right[i])
        }
    }

    mutating func lowPass(cutoff: (_ seconds: Double) -> Double) {
        var filters = [StateFilter(), StateFilter()]
        transform { i, l, r in
            let hz = cutoff(Double(i) / Double(Self.sampleRate))
            return (filters[0].low(l, cutoff: hz), filters[1].low(r, cutoff: hz))
        }
    }

    func reversed(first seconds: Double) -> StereoSound {
        let count = min(frameCount, max(1, Int(seconds * Double(Self.sampleRate))))
        return StereoSound(left: left[..<count].reversed(), right: right[..<count].reversed())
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

public struct WaterSoundBank: Sendable {
    public let rush: [StereoSound]
    public let swell: [StereoSound]
    public let splash: [StereoSound]
    public let bubbles: [StereoSound]
    public let recede: [StereoSound]
    public let underwater: [StereoSound]
    public let slosh: [StereoSound]

    public init(
        rush: [StereoSound],
        swell: [StereoSound],
        splash: [StereoSound],
        bubbles: [StereoSound],
        recede: [StereoSound],
        underwater: [StereoSound],
        slosh: [StereoSound]
    ) {
        self.rush = rush
        self.swell = swell
        self.splash = splash
        self.bubbles = bubbles
        self.recede = recede
        self.underwater = underwater
        self.slosh = slosh
    }
}

public enum WaterSoundMixer {
    public static func fill(
        duration: Double,
        bank: WaterSoundBank,
        using rng: inout some RandomNumberGenerator
    ) -> StereoSound {
        let tail = 0.6
        let total = duration + tail
        var sound = StereoSound(duration: total)
        addTake(of: pick(bank.rush, &rng), to: &sound, rate: 0.95...1.05, using: &rng) { t in
            0.35 * ramp(0, 0.45 * duration, t) * (1 - ramp(0.85 * duration, total, t))
        }
        sound.lowPass { _ in 5_000.0 }

        var wave = StereoSound(duration: total)
        let incoming = pick(bank.swell, &rng).reversed(first: total * 0.95)
        addTake(of: incoming, to: &wave, rate: 0.95...0.95, from: 0, using: &rng) { t in
            0.75 * ramp(0, 0.25 * duration, t) * (1 - ramp(duration, total, t))
        }
        wave.lowPass { _ in 7_000.0 }
        sound.mix(wave)

        sound.fadeEdges(attack: 0.02, release: 0.02)
        sound.level(rms: 0.052, peakLimit: 0.50)
        sound.softLimit(knee: 0.24, ceiling: 0.32)
        return sound
    }

    public static func burst(bank: WaterSoundBank, using rng: inout some RandomNumberGenerator) -> StereoSound {
        var sound = WaterBurstSynth.body(seed: rng.next())
        var splash = StereoSound(duration: sound.duration)
        addTake(of: pick(bank.splash, &rng), to: &splash, rate: 0.92...1.0, wander: 0, using: &rng) { _ in 0.75 }
        splash.lowPass { 4_200.0 + 6_000.0 * exp(-3.0 * $0) }
        sound.mix(splash)

        let takes = bank.bubbles.shuffled(using: &rng)
        let rise: (Double, Double) -> Float = { t, decay in Float(smooth(0.02, 0.22, t) * exp(-decay * t)) }
        addTake(of: takes[0], to: &sound, rate: 0.94...1.04, using: &rng) { 1.25 * rise($0, 0.70) }
        addTake(of: takes[takes.count - 1], to: &sound, rate: 0.84...0.92, using: &rng) { 0.80 * rise($0, 0.9) }

        WaterBurstSynth.addReverb(to: &sound, mix: 0.16)
        sound.fadeEdges(attack: 0.004, release: 0.9)
        sound.level(rms: 0.046, peakLimit: 0.42)
        return sound
    }

    public static func drain(
        duration: Double,
        bank: WaterSoundBank,
        using rng: inout some RandomNumberGenerator
    ) -> StereoSound {
        let tail = 0.9
        let total = duration + tail
        var sound = StereoSound(duration: total)
        addTake(of: pick(bank.recede, &rng), to: &sound, rate: 0.90...1.0, wander: 0.0, using: &rng) { t in
            Float(1.0 - 0.70 * smooth(0.55, 1.5, t / duration))
        }
        sound.lowPass { t in
            let x = t / duration
            return 1_500.0 + 14_000.0 * smooth(0.0, 0.30, x) * (1.0 - 0.45 * smooth(0.7, 1.6, x))
        }
        addTake(of: pick(bank.bubbles, &rng), to: &sound, rate: 0.92...1.0, using: &rng) { t in
            0.15 * Float(1.0 - smooth(0.0, 0.40, t / duration))
        }

        sound.fadeEdges(attack: 0.35, release: tail)
        sound.level(rms: 0.058, peakLimit: 0.60)
        return sound
    }

    public static func ambience(bank: WaterSoundBank, using rng: inout some RandomNumberGenerator) -> StereoSound {
        let bed = pick(bank.underwater, &rng)
        let movement = pick(bank.slosh, &rng)
        let frames = min(bed.frameCount, movement.frameCount)
        var sound = looped(bed, frames: frames, turn: Double.random(in: 0.0...1.0, using: &rng))
        sound.transform { _, l, r in (l * 0.35, r * 0.35) }
        sound.mix(looped(movement, frames: frames, turn: Double.random(in: 0.0...1.0, using: &rng)))
        sound.level(rms: 0.020, peakLimit: 0.20)
        return sound
    }

    /// Cross-fades the clip's end into its start, then rotates it by `turn` so the seam lands anywhere in the loop.
    private static func looped(_ clip: StereoSound, frames: Int, turn: Double) -> StereoSound {
        let margin = Int(0.1 * Double(StereoSound.sampleRate))
        let usable = frames - 2 * margin
        let fadeFrames = min(2 * StereoSound.sampleRate, usable / 4)
        let count = usable - fadeFrames
        let shift = Int(turn * Double(count)) % count
        var left = [Float](repeating: 0, count: count)
        var right = left
        for i in 0..<count {
            let source = margin + i
            var l = clip.left[source]
            var r = clip.right[source]
            if i < fadeFrames {
                let angle = Float(i) / Float(fadeFrames) * .pi / 2
                l = l * sin(angle) + clip.left[source + count] * cos(angle)
                r = r * sin(angle) + clip.right[source + count] * cos(angle)
            }
            let target = (i + shift) % count
            left[target] = l
            right[target] = r
        }
        return StereoSound(left: left, right: right)
    }

    private static func pick(_ takes: [StereoSound], _ rng: inout some RandomNumberGenerator) -> StereoSound {
        takes[Int.random(in: 0..<takes.count, using: &rng)]
    }

    private static func ramp(_ start: Double, _ end: Double, _ t: Double) -> Float {
        Float(min(max((t - start) / (end - start), 0.0), 1.0))
    }

    private static func smooth(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        Double(WaveField.smoothstep(Float(edge0), Float(edge1), Float(x)))
    }

    /// Layers a recording at a random pitch, side and start point. `wander: 0` keeps the recorded attack.
    private static func addTake(
        of clip: StereoSound,
        to sound: inout StereoSound,
        rate rates: ClosedRange<Double>,
        wander: Double = 1.0,
        from start: Double? = nil,
        delay: Double = 0,
        using rng: inout some RandomNumberGenerator,
        gain: (_ seconds: Double) -> Float
    ) {
        let rate = Double.random(in: rates, using: &rng)
        let sampleRate = Double(StereoSound.sampleRate)
        let spare = max(0.0, clip.duration - (sound.duration - delay) * rate)
        let offset = start ?? Double.random(in: 0.0...1.0, using: &rng) * spare * wander
        let mirrored = Bool.random(using: &rng)
        let first = Int(delay * sampleRate)
        for i in first..<sound.frameCount {
            let t = Double(i - first) / sampleRate
            let position = offset * sampleRate + Double(i - first) * rate
            let index = Int(position)
            guard index + 1 < clip.frameCount else { return }
            let blend = Float(position - Double(index))
            let level = gain(t)
            let l = (clip.left[index] + (clip.left[index + 1] - clip.left[index]) * blend) * level
            let r = (clip.right[index] + (clip.right[index + 1] - clip.right[index]) * blend) * level
            sound.add(i, left: mirrored ? r : l, right: mirrored ? l : r)
        }
    }
}

private struct StateFilter {
    private var ic1: Float = 0
    private var ic2: Float = 0

    mutating func low(_ input: Float, cutoff: Double) -> Float {
        let g = Float(tan(.pi * min(max(cutoff, 20.0), 18_000.0) / Double(StereoSound.sampleRate)))
        let a1 = 1.0 / (1.0 + g * (g + 1.3))
        let v3 = input - ic2
        let v1 = a1 * ic1 + g * a1 * v3
        let v2 = ic2 + g * v1
        ic1 = 2.0 * v1 - ic1
        ic2 = 2.0 * v2 - ic2
        return v2
    }
}
