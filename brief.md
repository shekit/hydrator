# HydrateMac — Product Brief

## Goal
A native macOS menu-bar hydration reminder app that replaces passive notifications with a fast, realistic full-screen water overlay:
1. On a configurable timer, realistic semi-transparent water rises from the bottom of the screen, filling all connected displays sequentially in their physical linked arrangement order.
2. Water renders at 60fps in Metal with wave heightfields, Snell-style refraction of the live desktop underneath, chromatic dispersion, animated caustics, Fresnel reflections, surface foam, and rising bubbles.
3. On-screen application windows captured via ScreenCaptureKit float buoyantly inside the water—bobbing, tilting with the local wave slope, and settling back to their exact original positions as the water drains.
4. Once filled, the webcam activates automatically and runs an on-device CoreML (YOLO11n `bottle`/`cup`) + Apple Vision (body pose + hand pose) drinking detector.
5. As soon as sustained drinking (~1.5s) is detected, the camera turns off and the water automatically drains away quickly in reverse screen order.

## Key Design Decisions
- **Native Swift + SwiftPM + Metal + CoreML + ScreenCaptureKit + AVFoundation:** Zero external runtime daemons, fast native 60fps rendering, packaged into a standalone `dist/HydrateMac.app` bundle via `scripts/build-app.sh`.
- **Linked Multi-Screen Order:** Displays are ordered via graph traversal of their `NSScreen.frame` shared-edge adjacency starting from the primary display (or bottom-left-most display if no primary is flagged). Filling cascades screen-by-screen (~2.5s total) with smooth overlap; draining reverses the order (~1.5s total).
- **GPU Window Buoyancy:** ScreenCaptureKit captures the desktop backdrop and visible on-screen `SCWindow` snapshots so Metal can smoothly bob, drift, and rotate windows on the wave surface at 60fps (which OS Accessibility APIs cannot rotate or animate smoothly).
- **Occlusion-Resilient Option A Detection:** Combines CoreML YOLO11n (`bottle`, `cup`, `wine glass`) with Apple Vision body-pose (nose/neck/shoulders/wrists) and hand-pose tracking, keeping a 3-second memory of the mouth anchor so opaque bottles blocking the face still trigger reliably.
- **Graceful Fallback & Safety:** Works without Screen Recording permission (semi-transparent water overlay without refraction/window-floating, plus a menu-bar shortcut to enable it). Includes a quick emergency dismiss hotkey (`Cmd+Opt+Shift+W`) and hold-to-dismiss button on the HUD pill so the user is never soft-locked.
- **Dev/Live Isolation:** Config keys use `HYDRATE_DEV_` / `HYDRATE_DATA_DIR` environment overrides in tests so verification runs never touch live `UserDefaults` or live `data/`.
