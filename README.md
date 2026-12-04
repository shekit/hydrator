# Hydrator

Native macOS menu-bar app that floods all your screens with realistic Metal water every 30 minutes—and won't drain until it sees you take a sip. **100% local & on-device** (no webcam frames ever leave your Mac).

## Download (macOS 14+, Apple Silicon)

**[Download Hydrator-v1.0.0.dmg](https://github.com/shekit/hydrator/releases/latest/download/Hydrator-v1.0.0.dmg)** *(Developer ID signed & Apple Notarized)*

1. Open `Hydrator-v1.0.0.dmg` and drag **Hydrator** into **Applications**.
2. Launch **Hydrator** — look for the **💧 droplet icon** in your menu bar.
3. Open **💧 → Settings & Log…** to grant:
   - **Camera** — turns on only during reminders to verify presence and detect when you drink (`MobileCLIP2-S2`, runs locally on Apple Neural Engine).
   - **Screen Recording** *(optional, recommended)* — enables live desktop refraction and floating window buoyancy across monitors.
4. Press `⌘⌥⇧W` or click **Dismiss** at the bottom of the screen anytime for an emergency drain.

## Features
- **Realistic 60fps Metal water shader:** Live desktop refraction, chromatic dispersion, caustics, reflections, bubbles, and a multi-screen confirmation shockwave ripple.
- **Floating windows:** Visible app windows bob and tilt buoyantly on the wave surface and settle cleanly back into place as the water drains.
- **Linked multi-screen cascade:** Fills displays sequentially in their physical arrangement order and drains in reverse.
- **100% local drinking detection:** Pre-flood face presence check (won't flood an empty desk), `MobileCLIP2-S2` CoreML sip detection, and 60s absence auto-drain.
- **Settings & Water Log:** Configurable interval, Active Hours, Launch on Startup, Sound Effects toggle, and a local daily hydration log.

## Build from Source

```bash
./scripts/build-app.sh
open dist/Hydrator.app

# Run tests
swift test --scratch-path .harness/swift-test-build
```
