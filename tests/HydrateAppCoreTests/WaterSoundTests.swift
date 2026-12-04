import Foundation
import HydrateAppCore
import HydrateCore
import XCTest

final class WaterSoundTests: XCTestCase {
    private static let soundsDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("resources/Sounds", isDirectory: true)
    private static let bank = Result { try WaterSoundBank.load(from: soundsDirectory) }

    func testSoundsAreAudibleUnclippedDeterministicAndMatchCascadeTiming() throws {
        let bank = try Self.bank.get()
        for seed in UInt64(1)...6 {
            var rng = SeededGenerator(state: seed)
            let fill = WaterSoundMixer.fill(duration: 2.0, bank: bank, using: &rng)
            let drain = WaterSoundMixer.drain(duration: 1.2, bank: bank, using: &rng)
            let burst = WaterSoundMixer.burst(bank: bank, using: &rng)

            XCTAssertEqual(fill.duration, 2.6, accuracy: 0.01)
            XCTAssertEqual(drain.duration, 2.1, accuracy: 0.01)
            for sound in [fill, drain, burst] {
                XCTAssertTrue(sound.left.allSatisfy(\.isFinite) && sound.right.allSatisfy(\.isFinite))
                XCTAssertGreaterThan(sound.peak, 0.3)
                XCTAssertLessThanOrEqual(sound.peak, 0.86)
                XCTAssertEqual(sound.left.first ?? 1, 0, accuracy: 1e-3)
                XCTAssertEqual(sound.left.last ?? 1, 0, accuracy: 1e-3)
            }
            XCTAssertGreaterThan(burst.peak, fill.peak)

            var first = SeededGenerator(state: seed)
            var second = SeededGenerator(state: seed)
            XCTAssertEqual(
                WaterSoundMixer.burst(bank: bank, using: &first),
                WaterSoundMixer.burst(bank: bank, using: &second)
            )
        }
    }

    func testBurstLandsWithTheSplash() throws {
        let bank = try Self.bank.get()
        for seed in UInt64(1)...6 {
            var rng = SeededGenerator(state: seed)
            let burst = WaterSoundMixer.burst(bank: bank, using: &rng)
            let window = StereoSound.sampleRate / 20
            let energy = stride(from: 0, to: burst.frameCount - window, by: window).map { start in
                burst.left[start..<(start + window)].reduce(0) { $0 + $1 * $1 }
            }
            let loudest = try XCTUnwrap(energy.max())
            let onset = try XCTUnwrap(energy.firstIndex { $0 > loudest * 0.1 })
            XCTAssertLessThanOrEqual(onset, 4)
            XCTAssertGreaterThan(
                energy[..<(energy.count / 3)].reduce(0, +),
                energy[(energy.count * 2 / 3)...].reduce(0, +)
            )
        }
    }

    func testEveryPlayIsDifferent() throws {
        let bank = try Self.bank.get()
        var rng = SeededGenerator(state: 9)
        XCTAssertNotEqual(
            WaterSoundMixer.fill(duration: 2.0, bank: bank, using: &rng),
            WaterSoundMixer.fill(duration: 2.0, bank: bank, using: &rng)
        )
        XCTAssertNotEqual(
            WaterSoundMixer.burst(bank: bank, using: &rng),
            WaterSoundMixer.burst(bank: bank, using: &rng)
        )
    }

    func testAmbienceLoopsWithoutSeamClick() throws {
        let bank = try Self.bank.get()
        for seed in UInt64(1)...4 {
            var rng = SeededGenerator(state: seed)
            let loop = WaterSoundMixer.ambience(bank: bank, using: &rng)
            let steps = zip(loop.left.dropFirst(), loop.left).map { abs($0 - $1) }
            let seam = abs(loop.left[0] - loop.left[loop.frameCount - 1])
            XCTAssertLessThanOrEqual(seam, (steps.max() ?? 0) * 1.5)
            XCTAssertLessThanOrEqual(loop.peak, 0.2 + 1e-4)
            XCTAssertGreaterThan(loop.duration, 15)
        }
    }

    func testWavDataIsWellFormed() throws {
        let bank = try Self.bank.get()
        var rng = SeededGenerator(state: 3)
        let sound = WaterSoundMixer.burst(bank: bank, using: &rng)
        let data = sound.wavData()
        XCTAssertEqual(data.count, 44 + sound.frameCount * 4)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")
    }

    func testMissingClipsThrowInsteadOfCrashing() {
        let missing = Self.soundsDirectory.appendingPathComponent("missing", isDirectory: true)
        XCTAssertThrowsError(try WaterSoundBank.load(from: missing))
    }

    func testEveryBundledClipIsCredited() throws {
        let credits = try String(contentsOf: Self.soundsDirectory.appendingPathComponent("CREDITS.md"), encoding: .utf8)
        let clips = try FileManager.default.contentsOfDirectory(atPath: Self.soundsDirectory.path)
            .filter { $0.hasSuffix(".m4a") }
        XCTAssertFalse(clips.isEmpty)
        for clip in clips {
            XCTAssertTrue(credits.contains("`\(clip.dropLast(4))`"), clip)
        }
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

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
