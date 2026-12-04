# HydrateMac — Project Progress

## 2026-12-03 — Phase 2 Complete (CoreML YOLO11n + Vision Drinking Detection)
- `15d92ad` (`P2.1`): Added `scripts/export-model.sh`, exported and compiled `resources/Models/yolo11n.mlmodelc` (5.2 MB CoreML with NMS), and implemented `BottleDetector` filtering `bottle`, `cup`, and `wine glass`.
- `d31b4fc` (`P2.2`): Implemented `DrinkDetectionTracker` (mouth proximity + hand contact + 3s mouth memory + 0.45s occlusion grace + smooth decay) and `VisionDrinkDetector` (single-pass Vision CoreML + BodyPose + HandPose with shoulder-based fallback mouth anchor).
- Independent review (`harness/evaluations/P2-20261204-002657.md`): Core functionality, drinking logic, and hygiene passed; flagged missing `UV_CACHE_DIR`/`TMPDIR` isolation in `scripts/export-model.sh`.
- `a41fa32`: Redirected `UV_CACHE_DIR` and `TMPDIR` inside `.harness/model-export/`; re-verified 14/14 tests (0.41s) and `HYGIENE OK`.
- Next: Phase 3 (`P3.1` ScreenCaptureKit service, `P3.2` Camera + PiP HUD, `P3.3` OverlayWindowManager, Menu Bar UI, Timer & `.app` bundle).

## 2026-12-03 — Phase 1 Complete (Multi-Screen Cascade, Buoyancy, Metal Water Shader)
- `6ce3f64` (`P1.1`): Implemented `DisplayTopology` and `CascadeTimeline`.
- `8a9b9d5` (`P1.2`): Implemented `WaveField` and `BuoyancyEngine`.
- `f9ba7cf` (`P1.3`): Implemented `WaterShaders.metal` and `MetalWaterRenderer`.
- `e955762`: Verified exact `0.0`, `0.5`, and `1.0` Metal renders per P1 review (`harness/evaluations/P1-20261204-002220.md`).
