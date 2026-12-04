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
