import Foundation
import HydrateAppCore
import HydrateCore
import XCTest

final class WaterSoundTests: XCTestCase {
    func testSoundsAreAudibleUnclippedDeterministicAndMatchCascadeTiming() {
        let fill = WaterSoundSynth.fill(duration: 2.0)
        let drain = WaterSoundSynth.drain(duration: 1.2)
        let burst = WaterSoundSynth.burst()

        XCTAssertEqual(fill.duration, 2.6, accuracy: 0.01)
        XCTAssertEqual(drain.duration, 2.1, accuracy: 0.01)
        XCTAssertEqual(burst, WaterSoundSynth.burst())
        for sound in [fill, drain, burst] {
            XCTAssertTrue(sound.left.allSatisfy(\.isFinite) && sound.right.allSatisfy(\.isFinite))
            XCTAssertGreaterThan(sound.peak, 0.3)
            XCTAssertLessThanOrEqual(sound.peak, 0.86)
            XCTAssertEqual(sound.left.first ?? 1, 0, accuracy: 1e-3)
            XCTAssertEqual(sound.left.last ?? 1, 0, accuracy: 1e-3)
        }
        XCTAssertGreaterThan(burst.peak, fill.peak)
    }

    func testAmbienceLoopsWithoutSeamClick() {
        let loop = WaterSoundSynth.ambience()
        let steps = zip(loop.left.dropFirst(), loop.left).map { abs($0 - $1) }
        let seam = abs(loop.left[0] - loop.left[loop.frameCount - 1])
        XCTAssertLessThanOrEqual(seam, (steps.max() ?? 0) * 1.5)
        XCTAssertLessThan(loop.peak, 0.2)
    }

    func testWavDataIsWellFormed() {
        let sound = WaterSoundSynth.burst()
        let data = sound.wavData()
        XCTAssertEqual(data.count, 44 + sound.frameCount * 4)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")
    }

    func testCuesFollowSessionStates() {
        let timeline = CascadeTimeline(displays: [
            DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isPrimary: true),
            DisplayDescriptor(id: 2, frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080))
        ])
        XCTAssertNil(WaterSoundCue.cue(for: .idle, timeline: timeline))
        XCTAssertEqual(WaterSoundCue.cue(for: .filling(demoMode: false), timeline: timeline), .fill(seconds: timeline.config.totalFillDuration(screenCount: 2)))
        XCTAssertEqual(WaterSoundCue.cue(for: .awaitingDrink, timeline: timeline), .ambience)
        XCTAssertEqual(WaterSoundCue.cue(for: .confirming(progress: 0.4), timeline: timeline), .burst)
        XCTAssertEqual(WaterSoundCue.cue(for: .draining, timeline: timeline), .drain(seconds: timeline.config.totalDrainDuration(screenCount: 2)))
    }

    func testSettingsSavedBeforeSoundExistedLoadWithSoundOn() throws {
        let legacy = Data(#"{"intervalMinutes": 45, "launchAtLogin": false}"#.utf8)
        let decoded = try JSONDecoder().decode(HydrationSettings.self, from: legacy)
        XCTAssertTrue(decoded.soundEnabled)
        XCTAssertEqual(decoded.intervalMinutes, 45)
        XCTAssertFalse(decoded.launchAtLogin)
    }
}
