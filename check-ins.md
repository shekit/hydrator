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
