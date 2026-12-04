import AppKit
import CoreGraphics
import HydrateAppCore
import HydrateCore
import MetalKit

final class DisplayOverlaySlot: NSObject, MTKViewDelegate {
    let displayID: UInt32
    let window: NSWindow
    let mtkView: MTKView
    let renderer: MetalWaterRenderer
    let buoyancy: BuoyancyEngine

    var captureSnapshot: DisplayCaptureSnapshot
    var liveBackdropTexture: MTLTexture?
    var currentFillLevel: Float = 0
    var currentTurbulence: Float = 0.25
    var currentTime: Float = 0
    var currentRippleProgress: Float = 0
    var currentRippleOriginUV: SIMD2<Float> = SIMD2<Float>(0.5, 0.5)
    var currentRippleStartRadius: Float = 0.14
    var currentRippleScale: SIMD4<Float> = SIMD4<Float>(1.0, 1.0, 1.0, 0.0)
    var refractionEnabled: Bool = true
    var floatingWindowsEnabled: Bool = true

    init(screen: NSScreen, displayID: UInt32, renderer: MetalWaterRenderer) {
        self.displayID = displayID
        self.renderer = renderer
        self.buoyancy = BuoyancyEngine()
        self.captureSnapshot = .empty(displayID: displayID)

        let frame = screen.frame
        let win = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        win.setFrame(frame, display: false)
        win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.isReleasedWhenClosed = false

        let view = MTKView(frame: NSRect(origin: .zero, size: frame.size), device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.autoresizingMask = [.width, .height]

        self.window = win
        self.mtkView = view
        super.init()

        view.delegate = self
        win.contentView = view
    }

    func updateFrame(for screen: NSScreen) {
        window.setFrame(screen.frame, display: false)
        mtkView.frame = NSRect(origin: .zero, size: screen.frame.size)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard
            let drawable = view.currentDrawable,
            let cmd = renderer.commandQueue.makeCommandBuffer()
        else { return }

        let size = view.drawableSize
        guard size.width > 0, size.height > 0 else { return }
        let aspect = Float(size.width / size.height)

        let windowInputs = floatingWindowsEnabled ? captureSnapshot.floatingWindows.map(\.input) : []
        let poses = buoyancy.step(
            windows: windowInputs,
            fillLevel: currentFillLevel,
            time: currentTime,
            dt: 1.0 / 60.0,
            turbulence: currentTurbulence
        )

        var renderItems: [FloatingWindowRenderItem] = []
        if floatingWindowsEnabled && poses.count == captureSnapshot.floatingWindows.count {
            renderItems = zip(poses, captureSnapshot.floatingWindows).map { pose, captured in
                FloatingWindowRenderItem(pose: pose, texture: captured.texture)
            }
        }

        let activeBackdrop = liveBackdropTexture ?? captureSnapshot.backdropTexture
        let hasBackdrop = (refractionEnabled || floatingWindowsEnabled) && (activeBackdrop != nil)
        let uniforms = WaterUniforms(
            time: currentTime,
            fillLevel: currentFillLevel,
            turbulence: currentTurbulence,
            aspectRatio: aspect,
            refractionStrength: refractionEnabled ? 1.0 : 0.0,
            hasBackdrop: hasBackdrop,
            overlayOpacity: 1.0,
            rippleProgress: currentRippleProgress,
            rippleOrigin: currentRippleOriginUV,
            rippleStrength: 1.2,
            rippleStartRadius: currentRippleStartRadius,
            rippleScale: currentRippleScale
        )

        renderer.encode(
            into: drawable.texture,
            commandBuffer: cmd,
            uniforms: uniforms,
            backdropTexture: hasBackdrop ? activeBackdrop : nil,
            floatingWindows: renderItems
        )
        cmd.present(drawable)
        cmd.commit()
    }
}

final class OverlayWindowManager {
    private let renderer: MetalWaterRenderer
    private var slots: [UInt32: DisplayOverlaySlot] = [:]
    private var isVisible = false

    init(renderer: MetalWaterRenderer) {
        self.renderer = renderer
        rebuildDisplays()
    }

    static func currentDisplayDescriptors() -> [DisplayDescriptor] {
        let screens = NSScreen.screens
        let primaryID = screens.first.flatMap { displayID(for: $0) }
        return screens.compactMap { screen in
            guard let id = displayID(for: screen) else { return nil }
            return DisplayDescriptor(
                id: id,
                frame: screen.frame,
                isPrimary: id == primaryID,
                scaleFactor: screen.backingScaleFactor
            )
        }
    }

    static func displayID(for screen: NSScreen) -> UInt32? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return num.uint32Value
    }

    func rebuildDisplays() {
        let screens = NSScreen.screens
        var activeIDs: Set<UInt32> = []

        for screen in screens {
            guard let id = Self.displayID(for: screen) else { continue }
            activeIDs.insert(id)
            if let existing = slots[id] {
                existing.updateFrame(for: screen)
            } else {
                slots[id] = DisplayOverlaySlot(screen: screen, displayID: id, renderer: renderer)
            }
        }

        for (id, slot) in slots where !activeIDs.contains(id) {
            slot.window.orderOut(nil)
            slots.removeValue(forKey: id)
        }
    }

    func applyCaptures(_ captures: [UInt32: DisplayCaptureSnapshot]) {
        for (id, slot) in slots {
            slot.captureSnapshot = captures[id] ?? .empty(displayID: id)
            slot.buoyancy.reset()
        }
    }

    func showOverlays() {
        guard !isVisible else { return }
        isVisible = true
        for slot in slots.values {
            slot.window.orderFrontRegardless()
        }
    }

    func hideOverlays() {
        guard isVisible else { return }
        isVisible = false
        for slot in slots.values {
            slot.currentFillLevel = 0
            slot.captureSnapshot = .empty(displayID: slot.displayID)
            slot.liveBackdropTexture = nil
            slot.buoyancy.reset()
            slot.window.orderOut(nil)
        }
        renderer.releaseTransientTextures()
    }

    func renderFrame(
        states: [ScreenWaterState],
        elapsedTime: Float,
        rippleProgress: Float,
        refractionEnabled: Bool,
        floatingWindowsEnabled: Bool,
        liveBackdropProvider: (UInt32) -> MTLTexture? = { _ in nil }
    ) {
        guard isVisible else { return }
        let stateByID = Dictionary(uniqueKeysWithValues: states.map { ($0.displayID, $0) })
        let screens = NSScreen.screens
        let primaryFrame = screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1512, height: 982)
        // HUD layout places the 434pt camera ring 12 pt above the primary display's center (AppKit bottom-up coords)
        let globalOrigin = CGPoint(x: primaryFrame.midX, y: primaryFrame.midY + 12.0)

        // Farthest corner distance across ALL connected displays so one unbroken ripple sweeps across every monitor
        var globalMaxRadius: CGFloat = 1.0
        for screen in screens {
            let f = screen.frame
            let corners = [
                CGPoint(x: f.minX, y: f.minY),
                CGPoint(x: f.maxX, y: f.minY),
                CGPoint(x: f.minX, y: f.maxY),
                CGPoint(x: f.maxX, y: f.maxY)
            ]
            for c in corners {
                globalMaxRadius = max(globalMaxRadius, hypot(c.x - globalOrigin.x, c.y - globalOrigin.y))
            }
        }
        globalMaxRadius += 160.0

        let cameraEdgeRadiusPts: CGFloat = 225.0
        let startNormRadius = Float(cameraEdgeRadiusPts / globalMaxRadius)
        let unitH = Float(primaryFrame.height / globalMaxRadius)

        for (id, slot) in slots {
            let state = stateByID[id]
            let fill = Float(state?.fillLevel ?? 0.0)
            let speed = Float(abs(state?.velocity ?? 0.0))
            let f = slot.window.frame
            let originU = Float((globalOrigin.x - f.minX) / max(f.width, 1.0))
            let originBottomUpV = Float((globalOrigin.y - f.minY) / max(f.height, 1.0))
            let originUV = SIMD2<Float>(originU, 1.0 - originBottomUpV)

            slot.currentFillLevel = fill
            slot.currentTurbulence = min(0.25 + speed * 0.85, 1.35)
            slot.currentTime = elapsedTime
            slot.currentRippleProgress = rippleProgress
            slot.currentRippleOriginUV = originUV
            slot.currentRippleStartRadius = startNormRadius
            slot.currentRippleScale = SIMD4<Float>(
                Float(f.width / globalMaxRadius),
                Float(f.height / globalMaxRadius),
                unitH,
                0.0
            )
            slot.refractionEnabled = refractionEnabled
            slot.floatingWindowsEnabled = floatingWindowsEnabled
            slot.liveBackdropTexture = liveBackdropProvider(id)
            slot.mtkView.draw()
        }
    }
}
