import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import HydrateCore
import Metal
import ScreenCaptureKit

public struct CapturedFloatingWindow {
    public let input: FloatingWindowInput
    public let texture: MTLTexture

    public init(input: FloatingWindowInput, texture: MTLTexture) {
        self.input = input
        self.texture = texture
    }
}

public struct DisplayCaptureSnapshot {
    public let displayID: UInt32
    public let backdropTexture: MTLTexture?
    public let floatingWindows: [CapturedFloatingWindow]

    public static func empty(displayID: UInt32) -> DisplayCaptureSnapshot {
        DisplayCaptureSnapshot(displayID: displayID, backdropTexture: nil, floatingWindows: [])
    }
}

private final class DisplayLiveStreamOutput: NSObject, SCStreamOutput {
    let displayID: UInt32
    private let onFrame: (UInt32, CVPixelBuffer) -> Void

    init(displayID: UInt32, onFrame: @escaping (UInt32, CVPixelBuffer) -> Void) {
        self.displayID = displayID
        self.onFrame = onFrame
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        onFrame(displayID, pixelBuffer)
    }
}

public enum ScreenCaptureCallbackBridge {
    /// Safely bridges Objective-C `(Value?, Error?) -> Void` completion handlers
    /// without hitting Swift's ObjC-async `brk #1` trap if macOS invokes the handler
    /// with `(nil, nil)` or invokes it more than once.
    public static func awaitOptionalResult<T>(
        _ invoke: (@escaping (T?, (any Error)?) -> Void) -> Void
    ) async -> T? {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            invoke { value, error in
                let shouldResume = lock.withLock { () -> Bool in
                    guard !resumed else { return false }
                    resumed = true
                    return true
                }
                guard shouldResume else { return }
                if error != nil {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: value)
                }
            }
        }
    }
}

public final class ScreenCaptureService {
    private let renderer: MetalWaterRenderer
    private let streamQueue = DispatchQueue(label: "com.hydratemac.screencapture.stream", qos: .userInteractive)
    private let stateLock = NSLock()
    private var textureCache: CVMetalTextureCache?
    private var liveCVTextures: [UInt32: CVMetalTexture] = [:]
    private var liveMetalTextures: [UInt32: MTLTexture] = [:]
    private var activeStreams: [SCStream] = []
    private var streamOutputs: [DisplayLiveStreamOutput] = []
    private var captureGeneration: UInt64 = 0

    public init(renderer: MetalWaterRenderer) {
        self.renderer = renderer
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, renderer.device, nil, &textureCache)
    }

    public static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public func liveBackdropTexture(for displayID: UInt32) -> MTLTexture? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return liveMetalTextures[displayID]
    }

    public func stopLiveStreams() {
        stateLock.lock()
        captureGeneration &+= 1
        let streamsToStop = activeStreams
        activeStreams.removeAll()
        streamOutputs.removeAll()
        liveMetalTextures.removeAll()
        liveCVTextures.removeAll()
        stateLock.unlock()

        for stream in streamsToStop {
            Task {
                try? await stream.stopCapture()
            }
        }
    }

    public func captureDisplays(
        displayIDs: [UInt32],
        includeRefraction: Bool,
        includeFloatingWindows: Bool
    ) async -> [UInt32: DisplayCaptureSnapshot] {
        stopLiveStreams()

        let generation = stateLock.withLock { captureGeneration }

        var snapshots: [UInt32: DisplayCaptureSnapshot] = [:]
        for id in displayIDs {
            snapshots[id] = .empty(displayID: id)
        }

        guard (includeRefraction || includeFloatingWindows) else {
            return snapshots
        }

        guard let content: SCShareableContent = await ScreenCaptureCallbackBridge.awaitOptionalResult({ done in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
                done(content, error)
            }
        }) else {
            return snapshots
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let myBundleID = Bundle.main.bundleIdentifier
        let ownApps = content.applications.filter { app in
            app.processID == myPID || (myBundleID != nil && app.bundleIdentifier == myBundleID)
        }
        let ownWindows = content.windows.filter { win in
            ownApps.contains(where: { $0.processID == win.owningApplication?.processID })
        }

        let windowDescriptors: [CapturableWindowDescriptor] = content.windows.map { win in
            CapturableWindowDescriptor(
                windowID: win.windowID,
                ownerPID: win.owningApplication?.processID ?? -1,
                ownerBundleID: win.owningApplication?.bundleIdentifier,
                windowLayer: win.windowLayer,
                isOnScreen: win.isOnScreen,
                frame: win.frame
            )
        }
        let scWindowByID = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })
        let targetDisplays = content.displays.filter { displayIDs.contains($0.displayID) }
        guard let firstDisplay = targetDisplays.first else {
            return snapshots
        }

        // Run ONE sequential capture first so macOS Sequoia's periodic consent dialog
        // can never stack multiple duplicate prompts across parallel display/window tasks.
        let firstSelected = includeFloatingWindows
            ? ScreenCaptureGeometry.selectFloatingWindows(
                candidatesFrontToBack: windowDescriptors,
                displayFrame: firstDisplay.frame,
                excludingPID: myPID,
                excludingBundleID: myBundleID
            )
            : []
        let firstFilter: SCContentFilter
        if includeFloatingWindows {
            let firstSelectedSC = firstSelected.compactMap { scWindowByID[$0.descriptor.windowID] }
            firstFilter = SCContentFilter(display: firstDisplay, excludingWindows: ownWindows + firstSelectedSC)
        } else {
            firstFilter = SCContentFilter(display: firstDisplay, excludingApplications: ownApps, exceptingWindows: [])
        }
        let firstW = max(1, min(Int(firstDisplay.width), 2560))
        let firstH = max(1, min(Int(firstDisplay.height), 1600))
        guard let gateBackdrop = await captureImageTexture(filter: firstFilter, width: firstW, height: firstH) else {
            return snapshots
        }

        await withTaskGroup(of: (UInt32, DisplayCaptureSnapshot).self) { displayGroup in
            for scDisplay in targetDisplays {
                let precomputed = (scDisplay.displayID == firstDisplay.displayID) ? gateBackdrop : nil
                displayGroup.addTask { [self] in
                    let snapshot = await self.captureSingleDisplay(
                        scDisplay: scDisplay,
                        ownApps: ownApps,
                        ownWindows: ownWindows,
                        windowDescriptors: windowDescriptors,
                        scWindowByID: scWindowByID,
                        myPID: myPID,
                        myBundleID: myBundleID,
                        includeFloatingWindows: includeFloatingWindows,
                        precomputedBackdrop: precomputed,
                        generation: generation
                    )
                    return (scDisplay.displayID, snapshot)
                }
            }

            for await (id, snap) in displayGroup {
                snapshots[id] = snap
            }
        }

        return snapshots
    }

    private func captureSingleDisplay(
        scDisplay: SCDisplay,
        ownApps: [SCRunningApplication],
        ownWindows: [SCWindow],
        windowDescriptors: [CapturableWindowDescriptor],
        scWindowByID: [CGWindowID: SCWindow],
        myPID: Int32,
        myBundleID: String?,
        includeFloatingWindows: Bool,
        precomputedBackdrop: MTLTexture?,
        generation: UInt64
    ) async -> DisplayCaptureSnapshot {
        let displayID = scDisplay.displayID
        let targetWidth = max(1, min(Int(scDisplay.width), 2560))
        let targetHeight = max(1, min(Int(scDisplay.height), 1600))

        if !includeFloatingWindows {
            let filter = SCContentFilter(
                display: scDisplay,
                excludingApplications: ownApps,
                exceptingWindows: []
            )
            let backdropTex: MTLTexture?
            if let precomputedBackdrop {
                backdropTex = precomputedBackdrop
            } else {
                backdropTex = await captureImageTexture(filter: filter, width: targetWidth, height: targetHeight)
            }
            Task { [weak self] in
                await self?.startLiveBackdropStream(
                    displayID: displayID,
                    filter: filter,
                    width: targetWidth,
                    height: targetHeight,
                    generation: generation
                )
            }
            return DisplayCaptureSnapshot(displayID: displayID, backdropTexture: backdropTex, floatingWindows: [])
        }

        let selected = ScreenCaptureGeometry.selectFloatingWindows(
            candidatesFrontToBack: windowDescriptors,
            displayFrame: scDisplay.frame,
            excludingPID: myPID,
            excludingBundleID: myBundleID
        )
        let selectedSCWindows = selected.compactMap { scWindowByID[$0.descriptor.windowID] }
        let cleanBackdropFilter = SCContentFilter(
            display: scDisplay,
            excludingWindows: ownWindows + selectedSCWindows
        )

        enum CapturePart {
            case backdrop(MTLTexture?)
            case window(Int, CapturedFloatingWindow?)
        }

        var backdropTex: MTLTexture? = precomputedBackdrop
        var indexedWindows: [(Int, CapturedFloatingWindow)] = []

        await withTaskGroup(of: CapturePart.self) { partGroup in
            if precomputedBackdrop == nil {
                partGroup.addTask { [self] in
                    let tex = await self.captureImageTexture(
                        filter: cleanBackdropFilter,
                        width: targetWidth,
                        height: targetHeight
                    )
                    return .backdrop(tex)
                }
            }

            for (idx, item) in selected.enumerated() {
                guard let scWin = scWindowByID[item.descriptor.windowID] else { continue }
                let winFilter = SCContentFilter(desktopIndependentWindow: scWin)
                let scale = max(1.0, CGFloat(winFilter.pointPixelScale))
                let rawW = max(1.0, item.descriptor.frame.width * scale)
                let rawH = max(1.0, item.descriptor.frame.height * scale)
                let cap = min(1.0, min(2560.0 / rawW, 1600.0 / rawH))
                let wPx = max(16, Int((rawW * cap).rounded()))
                let hPx = max(16, Int((rawH * cap).rounded()))
                let input = FloatingWindowInput(id: item.descriptor.windowID, normalizedFrame: item.normalizedFrame)

                partGroup.addTask { [self] in
                    guard let tex = await self.captureImageTexture(
                        filter: winFilter,
                        width: wPx,
                        height: hPx,
                        ignoreShadowsSingleWindow: true
                    ) else {
                        return .window(idx, nil)
                    }
                    return .window(idx, CapturedFloatingWindow(input: input, texture: tex))
                }
            }

            for await part in partGroup {
                switch part {
                case .backdrop(let tex):
                    backdropTex = tex
                case .window(let idx, let win):
                    if let win {
                        indexedWindows.append((idx, win))
                    }
                }
            }
        }

        // Preserve exact back-to-front painter's order
        let capturedFloating = indexedWindows.sorted { $0.0 < $1.0 }.map(\.1)

        // Start live SCStream in background so it adds zero latency to starting the water animation
        Task { [weak self] in
            await self?.startLiveBackdropStream(
                displayID: displayID,
                filter: cleanBackdropFilter,
                width: targetWidth,
                height: targetHeight,
                generation: generation
            )
        }

        return DisplayCaptureSnapshot(
            displayID: displayID,
            backdropTexture: backdropTex,
            floatingWindows: capturedFloating
        )
    }

    private func startLiveBackdropStream(
        displayID: UInt32,
        filter: SCContentFilter,
        width: Int,
        height: Int,
        generation: UInt64
    ) async {
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.scalesToFit = true
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.queueDepth = 3
        cfg.showsCursor = false
        cfg.capturesAudio = false

        let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
        let output = DisplayLiveStreamOutput(displayID: displayID) { [weak self] id, pixelBuffer in
            self?.ingestLiveFrame(displayID: id, pixelBuffer: pixelBuffer)
        }
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: streamQueue)
            try await stream.startCapture()

            let stillCurrent = stateLock.withLock { () -> Bool in
                let current = (captureGeneration == generation)
                if current {
                    activeStreams.append(stream)
                    streamOutputs.append(output)
                }
                return current
            }

            if !stillCurrent {
                try? await stream.stopCapture()
            }
        } catch {
            // Live stream is best-effort on top of the initial backdrop snapshot
        }
    }

    private func ingestLiveFrame(displayID: UInt32, pixelBuffer: CVPixelBuffer) {
        guard let cache = textureCache else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return }

        var cvTexOut: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTexOut
        )
        guard status == kCVReturnSuccess, let cvTex = cvTexOut, let mtlTex = CVMetalTextureGetTexture(cvTex) else {
            return
        }

        stateLock.lock()
        liveCVTextures[displayID] = cvTex
        liveMetalTextures[displayID] = mtlTex
        stateLock.unlock()
    }

    private func captureImageTexture(
        filter: SCContentFilter,
        width: Int,
        height: Int,
        ignoreShadowsSingleWindow: Bool = false
    ) async -> MTLTexture? {
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.scalesToFit = true
        cfg.ignoreShadowsSingleWindow = ignoreShadowsSingleWindow
        cfg.showsCursor = false
        cfg.capturesAudio = false

        guard let cgImage: CGImage = await ScreenCaptureCallbackBridge.awaitOptionalResult({ done in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { image, error in
                done(image, error)
            }
        }) else {
            return nil
        }
        return try? renderer.makeTexture(from: cgImage)
    }
}
