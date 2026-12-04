# HydrateMac — Phase Check-Ins

## Phase 1 (`P1`) — Multi-Screen Cascade, Buoyancy & Metal Water Shader
- **Built:** `src/HydrateCore/DisplayTopology.swift`, `CascadeTimeline.swift`, `WaveField.swift`, `BuoyancyEngine.swift`, `MetalWaterRenderer.swift`, `Shaders/WaterShaders.metal`, and `tests/HydrateCoreTests/` (9 tests).
- **Took:** ~7 minutes total (build + GPU render check + 52s independent review + fix).
- **Try it:**
  | Action | Expected result |
  | :--- | :--- |
  | `swift test --filter HydrateCoreTests` | 9/9 tests pass in <0.2s; renders saved to `.harness/runs/p1-metal-verify/` |
  | Open `.harness/runs/p1-metal-verify/water-fill-0.5.png` | Tilted floating windows refracting beneath a 3D rippling waterline with caustics and bubbles |
- **Scenarios:**
  - Single, horizontal, vertical, and L-shaped multi-screen layouts order by linked adjacency and cascade fill/drain in reverse order.
  - Submerged windows bob, drift, and tilt within safe bounds and settle back to zero on drain.
  - Offscreen Metal pipeline renders transparent `0.0`, mid `0.5` with refraction/reflections/caustics, full `1.0`, and translucent fallback without GPU errors.
- **Waiting on you:** None (continuing autonomously to Phase 2).
- **Review:** `FAIL` on first run (`harness/evaluations/P1-20261204-002220.md`) for one test-evidence mismatch (`0.58` vs contracted `0.5`); fixed in commit `e955762` with 9/9 tests and `HYGIENE OK`.

## Phase 2 (`P2`) — On-Device CoreML YOLO11n + Vision Drinking Detection
- **Built:** `scripts/export-model.sh`, `resources/Models/yolo11n.mlmodelc`, `src/HydrateVision/BottleDetector.swift`, `DrinkDetectionTracker.swift`, `VisionDrinkDetector.swift`, and `tests/HydrateVisionTests/DrinkDetectionTests.swift` (5 tests).
- **Took:** ~4 minutes total (CoreML export + Swift build/test + 46s independent review + isolation fix).
- **Try it:**
  | Action | Expected result |
  | :--- | :--- |
  | `swift test --filter HydrateVisionTests` | 5/5 tests pass in ~0.35s including live CoreML YOLO11n + Vision inference |
- **Scenarios:**
  - Compiled `yolo11n.mlmodelc` loads on Apple Silicon and runs end-to-end through `VNCoreMLRequest` + BodyPose + HandPose.
  - Holding a bottle away from the face produces 0% progress; holding it at the mouth for >=1.5s confirms drinking and preserves progress across brief face occlusion and frame drops.
- **Waiting on you:** None (continuing autonomously to Phase 3).
- **Review:** `FAIL` on first run (`harness/evaluations/P2-20261204-002657.md`) for unredirected `UV_CACHE_DIR`/`TMPDIR` in `export-model.sh`; fixed in commit `a41fa32` with 14/14 tests and `HYGIENE OK`.

## Phase 3 (`P3`) — Native macOS App, Live ScreenCaptureKit, Camera HUD & `.app` Bundle
- **Built:** `src/HydrateAppCore/` (`ScreenCaptureGeometry`, `ScreenCaptureService` with live `SCStream` + `CVMetalTextureCache`, `CameraCaptureService`, `HydrationSettings`, `HydrationSessionController`), `src/HydrateApp/` (`OverlayWindowManager`, `CameraHUDPanel`, `MenuBarPopoverView`, `AppCoordinator`, `main.swift`), `resources/Info.plist`, `scripts/build-app.sh`, `tests/HydrateAppCoreTests/`, and `dist/HydrateMac.app`.
- **Took:** ~7 minutes total (implementation + release packaging + 54s independent review + live-stream/isolation fixes).
- **Try it:**
  | Action | Expected result |
  | :--- | :--- |
  | `open dist/HydrateMac.app` | Water drop icon appears in menu bar with countdown timer |
  | Click menu bar icon → **Demo** | Realistic Metal water cascades across displays in linked order with refracting backdrop and floating tilted windows, then auto-drains |
  | Click menu bar icon → **Trigger Now** | Water cascades full, webcam activates with floating PiP progress ring; taking a ~1.5s sip from a bottle/cup auto-drains the water and shuts off the camera |
  | Press `⌘⌥⇧W` (or click **Dismiss**) | Immediately stops camera and drains water |
- **Scenarios:**
  - `swift test` passes all 18 unit, GPU offscreen Metal, CoreML YOLO11n inference, and app lifecycle tests in 0.44s.
  - `./scripts/build-app.sh` produces ad-hoc signed `dist/HydrateMac.app` with compiled `default.metallib`, `yolo11n.mlmodelc`, and `Info.plist`, passing `codesign --verify --deep --strict`.
  - Live `SCStream` backdrop updates zero-copy into Metal while active and stops cleanly when idle; permissionless mode degrades cleanly to translucent water.
- **Waiting on you:** Grant **Camera** and **Screen Recording** permissions when prompted (or from the menu bar popover) on first launch of `dist/HydrateMac.app`.
- **Review:** `FAIL` on first run (`harness/evaluations/P3-20261204-003325.md`) for static backdrop screenshot, `.build/` scratch path, Application Support default, and paths in logs; all 4 fixed in commit `4480292` (live `SCStream` backdrop, `.harness/` scratch path, project-local `data/`, sanitized logs) with 18/18 tests and `HYGIENE OK`.
