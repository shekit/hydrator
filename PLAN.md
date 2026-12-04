# HydrateMac — Implementation Plan

## Phase 1 (`P1`): Multi-Screen Cascading Engine, Buoyancy Physics & Metal Water Shader
**Try it when done:** Run `swift test --filter HydrateCoreTests` and inspect the offscreen Metal verification renders in `.harness/runs/` showing realistic rising water with wave refraction, caustics, Fresnel reflections, and floating tilted windows across multi-screen topologies.
- `P1.1`: Linked multi-screen topology ordering (`DisplayTopology`) and fast cascading fill/drain timeline (`CascadeTimeline`).
- `P1.2`: Per-window buoyancy physics simulator (`BuoyancyEngine`) coupled to the analytic multi-octave wave heightfield (`WaveField`).
- `P1.3`: Metal water shader (`WaterShaders.metal`) & offscreen/onscreen `MetalWaterRenderer` with desktop refraction, chromatic dispersion, caustics, reflections, foam, bubbles, and floating window compositing.

## Phase 2 (`P2`): On-Device Drinking Detection (CoreML YOLO11n + Apple Vision)
**Try it when done:** Run `swift test --filter HydrateVisionTests` verifying both the occlusion-resilient drinking state machine and live CoreML YOLO11n bottle/cup inference on test images.
- `P2.1`: Export/bundle CoreML YOLO11n object detector (`yolo11n.mlpackage` / compiled `.mlmodelc`) and `BottleDetector` wrapper filtering `bottle`, `cup`, and `wine glass`.
- `P2.2`: `DrinkDetectionTracker` state machine + `VisionDrinkDetector` fusing CoreML detections with Apple Vision body pose & hand pose for ~1.5s sustained drinking confirmation.

## Phase 3 (`P3`): Native macOS App, ScreenCaptureKit Capture, Camera HUD & `.app` Bundle
**Try it when done:** Run `./scripts/build-app.sh` to produce `dist/HydrateMac.app`, launch it from the menu bar, click **Trigger Now** or **Demo Fill & Drain**, watch realistic water cascade across displays with floating windows, drink from a bottle in front of the webcam, and see it auto-drain.
- `P3.1`: `ScreenCaptureService` capturing per-display live desktop backdrop and individual visible `SCWindow` textures via ScreenCaptureKit (with clean permissionless fallback).
- `P3.2`: `CameraCaptureService` (on-demand `AVCaptureSession`) + sleek floating camera PiP progress HUD pill with emergency dismiss (`Cmd+Opt+Shift+W`).
- `P3.3`: Multi-screen `OverlayWindowManager`, `HydrationTimerController`, SwiftUI menu-bar controls, preferences persistence, and `scripts/build-app.sh` `.app` bundler.
