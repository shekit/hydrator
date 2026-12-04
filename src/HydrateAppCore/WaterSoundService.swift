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

    func render() -> Data {
        switch self {
        case .fill(let seconds): return WaterSoundSynth.fill(duration: seconds).wavData()
        case .ambience: return WaterSoundSynth.ambience().wavData()
        case .burst: return WaterSoundSynth.burst().wavData()
        case .drain(let seconds): return WaterSoundSynth.drain(duration: seconds).wavData()
        }
    }
}

public final class WaterSoundService {
    private let audioQueue = DispatchQueue(label: "hydrator.water-sound", qos: .userInitiated)
    private var renderedCues: [WaterSoundCue: Data] = [:]
    private var current: (cue: WaterSoundCue, player: AVAudioPlayer)?
    private var releasing: [AVAudioPlayer] = []

    public init() {}

    public func prepare(timeline: CascadeTimeline) {
        let states: [HydrationSessionState] = [.filling(demoMode: false), .awaitingDrink, .confirming(progress: 0), .draining]
        let cues = states.compactMap { WaterSoundCue.cue(for: $0, timeline: timeline) }
        audioQueue.async { [weak self] in
            cues.forEach { _ = self?.renderedData(for: $0) }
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
            let next = try AVAudioPlayer(data: renderedData(for: cue))
            next.numberOfLoops = cue.loops ? -1 : 0
            next.volume = cue.loops ? 0 : 1
            releaseCurrent(after: current?.cue.releaseSeconds ?? 0)
            guard next.play() else {
                NSLog("Hydrator could not start water sound playback")
                return
            }
            if cue.loops { next.setVolume(1, fadeDuration: 0.9) }
            current = (cue, next)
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

    private func renderedData(for cue: WaterSoundCue) -> Data {
        if let cached = renderedCues[cue] { return cached }
        let data = cue.render()
        renderedCues[cue] = data
        return data
    }
}
