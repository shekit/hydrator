# HydrateMac

Native macOS menu-bar hydration reminder app with realistic 60fps Metal water shaders, live desktop refraction, buoyant floating windows, linked multi-screen cascading fill & drain, and on-device CoreML + Vision drinking detection.

## Quick Start

```bash
# Build & sign dist/HydrateMac.app (compiles Metal shaders + bundles YOLO11n CoreML model)
./scripts/build-app.sh

# Launch the menu bar app
open dist/HydrateMac.app
```

Click the **💧 droplet icon** in the macOS menu bar:
- **Demo**: Instant fill & auto-drain preview (no camera required).
- **Trigger Now**: Full cascade across all linked displays → activates webcam PiP HUD → auto-drains as soon as ~1.5s of drinking from a bottle/cup is detected.
- **Emergency Drain**: Press `⌘⌥⇧W` anytime or click **Dismiss** on the floating HUD pill.

## Permissions
- **Screen Recording** *(optional, recommended)*: Enables live desktop refraction and floating window buoyancy via `ScreenCaptureKit`. Without it, HydrateMac renders a semi-transparent water overlay over your live desktop.
- **Camera**: Activates strictly while the overlay is full so on-device CoreML (`yolo11n.mlmodelc`) + Apple Vision pose tracking can detect drinking and auto-drain.

## Development & Tests

```bash
# Run all 18 tests (multi-screen cascade, buoyancy, offscreen Metal render, CoreML YOLO11n, app lifecycle)
swift test

# Re-export & compile CoreML YOLO11n model (already bundled in resources/Models/yolo11n.mlmodelc)
./scripts/export-model.sh
```
