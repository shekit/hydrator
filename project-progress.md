# HydrateMac — Project Progress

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
