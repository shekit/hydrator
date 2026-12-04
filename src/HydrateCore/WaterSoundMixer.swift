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
    public let boom: [StereoSound]
    public let splash: [StereoSound]
    public let bubbles: [StereoSound]
    public let drain: [StereoSound]
    public let underwater: [StereoSound]
    public let slosh: [StereoSound]

    public init(
        rush: [StereoSound],
        boom: [StereoSound],
        splash: [StereoSound],
        bubbles: [StereoSound],
        drain: [StereoSound],
        underwater: [StereoSound],
        slosh: [StereoSound]
    ) {
        self.rush = rush
        self.boom = boom
        self.splash = splash
        self.bubbles = bubbles
        self.drain = drain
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
        let rushes = bank.rush.shuffled(using: &rng)
        let flow: (Double) -> Float = { t in Float(0.14 + 0.86 * flowRate(min(t / duration, 1.0)).squareRoot()) }

        addTake(of: rushes[0], to: &sound, rate: 0.95...1.05, using: &rng) { flow($0) }
        addTake(of: rushes[rushes.count - 1], to: &sound, rate: 0.95...1.05, using: &rng) { 0.55 * flow($0) }
        sound.lowPass { t in
            let x = min(t / duration, 1.0)
            return (5_000.0 + 11_000.0 * flowRate(x)) * (1.0 - 0.65 * smooth(0.84, 1.0, x))
        }
        addTake(of: pick(bank.bubbles, &rng), to: &sound, rate: 0.94...1.04, using: &rng) { t in
            0.16 * Float(smooth(0.35, 0.95, t / duration))
        }

        sound.fadeEdges(attack: 0.10, release: tail)
        sound.level(rms: 0.070, peakLimit: 0.70)
        return sound
    }

    public static func burst(bank: WaterSoundBank, using rng: inout some RandomNumberGenerator) -> StereoSound {
        let total = 3.4
        var boom = StereoSound(duration: total)
        addTake(of: pick(bank.boom, &rng), to: &boom, rate: 0.88...1.0, wander: 0, using: &rng) { _ in 0.60 }
        boom.lowPass { 900.0 + 5_000.0 * exp(-6.0 * $0) }

        var sound = StereoSound(duration: total)
        let splashes = bank.splash.shuffled(using: &rng)
        addTake(of: splashes[0], to: &sound, rate: 0.94...1.04, wander: 0, using: &rng) { _ in 1.0 }
        addTake(
            of: splashes[splashes.count - 1],
            to: &sound,
            rate: 0.86...0.94,
            wander: 0,
            delay: Double.random(in: 0.03...0.07, using: &rng),
            using: &rng
        ) { _ in 0.75 }
        addTake(of: pick(bank.rush, &rng), to: &sound, rate: 0.92...1.0, using: &rng) { t in
            0.85 * Float(smooth(0.0, 0.10, t) * exp(-1.5 * t))
        }
        sound.lowPass { 4_500.0 + 11_500.0 * exp(-1.8 * $0) }
        sound.mix(boom)

        let takes = bank.bubbles.shuffled(using: &rng)
        let swell: (Double, Double) -> Float = { t, decay in Float(smooth(0.04, 0.26, t) * exp(-decay * t)) }
        addTake(of: takes[0], to: &sound, rate: 0.92...1.06, using: &rng) { 0.70 * swell($0, 0.80) }
        addTake(of: takes[takes.count - 1], to: &sound, rate: 0.80...0.92, using: &rng) { 0.50 * swell($0, 1.10) }

        addReverb(to: &sound, mix: 0.07)
        sound.fadeEdges(attack: 0.001, release: 1.0)
        sound.level(rms: 0.140, peakLimit: 0.85)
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
        let ebb: (Double) -> Float = { t in
            let x = min(t / duration, 1.0)
            return Float(smooth(0.0, 0.22, x) * (1.0 - smooth(0.45, 1.0, x)))
        }
        addTake(of: pick(bank.rush, &rng), to: &sound, rate: 0.84...0.94, using: &rng) { ebb($0) }
        sound.lowPass { 700.0 + 8_500.0 * Double(ebb($0)) }

        let gurgle = pick(bank.drain, &rng)
        let gurgleRate = Double.random(in: 0.94...1.06, using: &rng)
        let gurgleStart = max(0.0, gurgle.duration - total * gurgleRate)
        addTake(
            of: gurgle,
            to: &sound,
            rate: gurgleRate...gurgleRate,
            from: gurgleStart,
            using: &rng
        ) { t in 0.55 * Float(smooth(0.10, 0.75, t / duration)) }
        addTake(of: pick(bank.bubbles, &rng), to: &sound, rate: 0.85...0.98, using: &rng) { t in
            0.30 * Float(smooth(0.0, 0.2, t / duration) * (1.0 - smooth(0.7, 1.2, t / duration)))
        }

        sound.fadeEdges(attack: 0.08, release: 0.5)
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

    private static func flowRate(_ x: Double) -> Double {
        let c = x < 0.5 ? x : 1.0 - x
        return min(4.0 * c * c, 1.0)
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
