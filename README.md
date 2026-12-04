# Hydrator

Native macOS menu-bar hydration reminder app with realistic 60fps Metal water shaders, live desktop refraction, buoyant floating windows, linked multi-screen cascading fill & drain, and 100% local on-device MobileCLIP2-S2 drinking detection.

## Quick Start

```bash
# Build & sign dist/Hydrator.app
./scripts/build-app.sh

# Launch the menu bar app
open dist/Hydrator.app
```

Click the **💧 droplet icon** in the macOS menu bar:
- **Trigger Now**: Cascades realistic water across all displays → opens centered camera circle → turns green with a bubble burst and pronounced water ripple when you sip → auto-drains.
- **Settings & Log…**: Configure reminder interval, Floating Windows, Refraction, Fast Cascade, Sound Effects, Permissions, and view your local daily **Water Log**.
- **Emergency Drain**: Press `⌘⌥⇧W` anytime or click **Dismiss** at the bottom of the screen.

## Development & Tests

```bash
swift test --scratch-path .harness/swift-test-build
./scripts/check-hygiene.sh
```
