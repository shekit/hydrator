import AVFoundation
import Foundation
import HydrateCore

public enum WaterSoundCue: Hashable, Sendable {
    case fill(seconds: Double)
    case ambience
    case burst
    case drain(seconds: Double)

    public static func cue(for state: HydrationSessionState, timeline: CascadeTimeline) -> WaterSoundCue? {
        let screens = timeline.orderedDisplays.count
        switch state {
        case .idle: return nil
        case .filling: return .fill(seconds: timeline.config.totalFillDuration(screenCount: screens))
        case .awaitingDrink, .demoHold: return .ambience
        case .confirming: return .burst
        case .draining: return .drain(seconds: timeline.config.totalDrainDuration(screenCount: screens))
        }
    }

    var loops: Bool { self == .ambience }
    var releaseSeconds: Double { self == .burst ? 1.6 : 0.5 }

    func render(with bank: WaterSoundBank) -> Data {
        var rng = SystemRandomNumberGenerator()
        switch self {
        case .fill(let seconds): return WaterSoundMixer.fill(duration: seconds, bank: bank, using: &rng).wavData()
        case .ambience: return WaterSoundMixer.ambience(bank: bank, using: &rng).wavData()
        case .burst: return WaterSoundMixer.burst(bank: bank, using: &rng).wavData()
        case .drain(let seconds): return WaterSoundMixer.drain(duration: seconds, bank: bank, using: &rng).wavData()
        }
    }
}

public enum WaterSoundError: Error, CustomStringConvertible {
    case clipUnreadable(String)

    public var description: String {
        switch self {
        case .clipUnreadable(let name): return "Sound clip unreadable: \(name)"
        }
    }
}

public extension WaterSoundBank {
    static func load(from directory: URL? = nil) throws -> WaterSoundBank {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("Sounds", isDirectory: true)
        let packaged = bundled.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let base = directory ?? packaged
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("resources/Sounds")
        func clips(_ prefix: String, _ count: Int) throws -> [StereoSound] {
            try (1...count).map { try decode(base.appendingPathComponent("\(prefix)-\($0).m4a")) }
        }
        return WaterSoundBank(
            rush: try clips("rush", 2),
            swell: try clips("swell", 1),
            splash: try clips("splash", 4),
            bubbles: try clips("bubbles", 4),
            recede: try clips("recede", 2),
            underwater: try clips("underwater", 2),
            slosh: try clips("slosh", 2)
        )
    }

    private static func decode(_ url: URL) throws -> StereoSound {
        let file = try AVAudioFile(forReading: url)
        guard
            file.processingFormat.channelCount == 2,
            file.processingFormat.sampleRate == Double(StereoSound.sampleRate),
            file.length > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw WaterSoundError.clipUnreadable(url.lastPathComponent) }
        try file.read(into: buffer)
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else {
            throw WaterSoundError.clipUnreadable(url.lastPathComponent)
        }
        let count = Int(buffer.frameLength)
        return StereoSound(
            left: Array(UnsafeBufferPointer(start: channels[0], count: count)),
            right: Array(UnsafeBufferPointer(start: channels[1], count: count))
        )
    }
}

public final class WaterSoundService {
    private let audioQueue = DispatchQueue(label: "hydrator.water-sound", qos: .userInitiated)
    private var bank: WaterSoundBank?
    private var prepared: [WaterSoundCue: Data] = [:]
    private var current: (cue: WaterSoundCue, player: AVAudioPlayer)?
    private var releasing: [AVAudioPlayer] = []

    public init() {}

    public func prepare(timeline: CascadeTimeline) {
        let states: [HydrationSessionState] = [.filling(demoMode: false), .awaitingDrink, .confirming(progress: 0), .draining]
        for cue in states.compactMap({ WaterSoundCue.cue(for: $0, timeline: timeline) }) {
            audioQueue.async { [weak self] in
                guard let self, prepared[cue] == nil else { return }
                do {
                    prepared[cue] = try render(cue)
                } catch {
                    NSLog("Hydrator could not prepare water sound: \(error)")
                }
            }
        }
    }

    public func play(_ cue: WaterSoundCue) {
        audioQueue.async { [weak self] in self?.start(cue) }
    }

    public func stop() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            releaseCurrent(after: 0.25)
            releasing.forEach { $0.setVolume(0, fadeDuration: 0.25) }
        }
    }

    private func start(_ cue: WaterSoundCue) {
        do {
            let next = try AVAudioPlayer(data: prepared.removeValue(forKey: cue) ?? render(cue))
            next.numberOfLoops = cue.loops ? -1 : 0
            next.volume = cue.loops ? 0 : 1
            releaseCurrent(after: current?.cue.releaseSeconds ?? 0)
            guard next.play() else {
                NSLog("Hydrator could not start water sound playback")
                return
            }
            if cue.loops { next.setVolume(1, fadeDuration: 0.9) }
            current = (cue, next)
            if case .drain = cue { endSession() }
        } catch {
            NSLog("Hydrator could not load water sound: \(error)")
        }
    }

    private func releaseCurrent(after seconds: Double) {
        guard let outgoing = current?.player else { return }
        current = nil
        outgoing.setVolume(0, fadeDuration: seconds)
        releasing.append(outgoing)
        audioQueue.asyncAfter(deadline: .now() + seconds + 0.05) { [weak self] in
            outgoing.stop()
            self?.releasing.removeAll { $0 === outgoing }
        }
    }

    private func render(_ cue: WaterSoundCue) throws -> Data {
        let loaded = try bank ?? WaterSoundBank.load()
        bank = loaded
        return cue.render(with: loaded)
    }

    private func endSession() {
        bank = nil
        prepared.removeAll()
    }
}
