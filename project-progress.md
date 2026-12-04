# HydrateMac — Project Progress

## 2026-12-03 — Camera Circle Mirrored
- The preview set mirroring only in its one layout pass at launch, when no camera connection existed, so it never applied. It now applies each time the capture session starts. Detection input is unchanged.
- Verified: connection is nil at layout and unmirrored by default, mirrored after the fix (camera not started); start notification fires on every start; 31/31 tests, `HYGIENE OK`. Not done: live view with the camera on.

## 2026-12-03 — Explosion Toned Down, Branch Merged to `main`
- Watery explosion approved, then toned down on request: -23.5 to -24.4 LUFS across 8 takes (was -21.9 to -23.3), boom 0.30 to 0.26, slightly darker splash. Peaks of the rise are soft-limited to 0.32 so the explosion stays the loudest moment; the rise keeps its level.
- Verified: 31/31 tests, `HYGIENE OK`, release build of `HydrateApp` in `.harness/`. `dist/` was not rebuilt.

## 2026-12-03 — Softer Rise + Watery Explosion (branch `water-quality-sound`)
- Listener feedback: use the softer rise and the lake-wave drain; make the explosion quieter or more watery.
- Rise: flood water under a reversed shore wave, so it swells in. Same clips and balance as the approved preview.
- Explosion: the generated body keeps its shape with a lower boom (0.78 to 0.30) and without its two tuned notes; a real splash and scuba bubbles are blended in. Loudness is -21.9 to -23.3 LUFS across 8 takes (was -17.5). SoundAnalysis across 8 takes: water 0.20 to 0.44, synth/instrument 0.61 to 0.35.
- Verified: 31/31 tests, `HYGIENE OK`, release build of `HydrateApp` in `.harness/`. `dist/` was not rebuilt.

## 2026-12-03 — Sound Feedback Round (branch `water-quality-sound`)
- Listener feedback: keep the generated explosion and the recorded underwater sound; the recorded drain sounded like a toilet flush; the rise is probably fine.
- Explosion restored from `8bd14be` (`WaterBurstSynth`); seed 29 renders a byte-identical file. The app varies the seed on each play. Removed the recorded boom, splash and drain clips.
- Drain rebuilt from CC0 lake and shore waves pulling back. Across 8 takes, SoundAnalysis `toilet_flush` is 0.00–0.01 (was 0.10–0.97) and the water score is 0.63.
- The classifier scores the preferred explosion as synthetic (0.57–0.61), so use it to find faults and let a listener decide.
- Verified: 31/31 tests, `HYGIENE OK`, release build of `HydrateApp` in `.harness/`. `dist/` was not rebuilt.

## 2026-12-03 — Recorded Water Sounds (branch `water-quality-sound`)
- `a9aa102`: Replaced every generated sound with CC0 recordings (21 clips, 3.5 MB, `resources/Sounds/CREDITS.md`). `scripts/prepare-sounds.sh` cuts and levels them; `WaterSoundMixer` picks clips, pitch and start point again on every play. No network use at runtime.
- Apple SoundAnalysis water score, generated to recorded (range across runs of 8 random takes, 2 for ambience): fill 0.22 to 0.62–0.70, ambience 0.22 to 0.71–0.74, burst 0.20 to 0.45–0.49, drain 0.16 to 0.70–0.75. Synth/instrument score on the burst: 0.61 to 0.29–0.33; on the ambience: 0.16 to 0.23–0.25.
- Verified: 31/31 tests, `HYGIENE OK`, release build of `HydrateApp` in `.harness/`.
- Not done: listening test by a person; `dist/` was not rebuilt. `underwater-1..2` come from a recording its author describes as processed; it sits low under real water movement.

## 2026-12-03 — Water, Burst & Ripple Quality + Sound Effects (branch `water-quality-sound`)
- `ef275fa`, `eea884f`: Rebuilt the water shader (caustics projected from the refracting wave field, light shafts, foam, spray, lens bubbles), replaced the SwiftUI burst with a GPU bubble burst that spans linked displays, and replaced the neon rings with dispersive wave packets. Session timings, uniforms and states are unchanged.
- Burst origin moved up 11 pt to match the camera circle. Transient textures are cached per size (two displays of different sizes reallocated every frame before) and released when idle.
- `8bd14be`: Added synthesized fill, ambience, burst and drain sounds with a Sound Effects toggle (default on; settings saved earlier load unchanged).
- Verified: 27/27 tests, `HYGIENE OK`, Metal API + GPU validation clean, release build of `HydrateApp` in `.harness/`.
- GPU time on M2 Max at 3024x1964: calm 1.1–1.5 ms (was 0.7), burst peak 3.4–5.0 ms (was 0.8).
- Not done: live run on real displays and listening test; `dist/` was not rebuilt because the app was running.

## 2026-12-03 — Phase 3 Complete (Native macOS App, Live ScreenCaptureKit, Camera HUD & `.app` Bundle)
- `fec7c04` (`P3.1`): Implemented `ScreenCaptureGeometry` (top-left → bottom-up normalization, own-app & system chrome exclusion, back-to-front ordering) and `ScreenCaptureService`.
- `4f93720` (`P3.2`): Implemented on-demand `CameraCaptureService` (activates only while full, stops on confirmation/dismiss) and floating frosted-glass `CameraHUDPanel` with live mirrored webcam PiP, progress ring, and Dismiss button.
- `ca386f0` (`P3.3`): Implemented `HydrationSettingsStore`, `HydrationSessionController`, multi-screen 60fps `OverlayWindowManager`, `MenuBarPopoverView`, `AppCoordinator` (global `⌘⌥⇧W` hotkey), `resources/Info.plist`, `scripts/build-app.sh`, and `AppCoreLifecycleTests`.
- Independent review (`harness/evaluations/P3-20261204-003325.md`): Core functionality & `.app` packaging passed; flagged static backdrop screenshot vs live stream, `.build/` scratch path in `build-app.sh`, Application Support default path, and absolute paths in logs.
- `4480292`: Added live `SCStream` + zero-copy `CVMetalTextureCache` backdrop streaming to `ScreenCaptureService`, switched `build-app.sh` to `--scratch-path .harness/swift-release-build` with sanitized relative output, defaulted settings store to project-local `data/`, re-verified 18/18 tests, rebuilt and verified `dist/HydrateMac.app`, and `HYGIENE OK`.
- All 3 phases (`P1`, `P2`, `P3`) complete.

## 2026-12-03 — Phase 2 Complete (CoreML YOLO11n + Vision Drinking Detection)
- `15d92ad` (`P2.1`), `d31b4fc` (`P2.2`), `a41fa32` (review fix for `harness/evaluations/P2-20261204-002657.md`).

## 2026-12-03 — Phase 1 Complete (Multi-Screen Cascade, Buoyancy, Metal Water Shader)
- `6ce3f64` (`P1.1`), `8a9b9d5` (`P1.2`), `f9ba7cf` (`P1.3`), `e955762` (review fix for `harness/evaluations/P1-20261204-002220.md`).
