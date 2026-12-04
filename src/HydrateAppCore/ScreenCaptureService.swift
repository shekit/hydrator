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

public final class ScreenCaptureService {
    private let renderer: MetalWaterRenderer
    private let streamQueue = DispatchQueue(label: "com.hydratemac.screencapture.stream", qos: .userInteractive)
    private let textureLock = NSLock()
    private var textureCache: CVMetalTextureCache?
    private var liveCVTextures: [UInt32: CVMetalTexture] = [:]
    private var liveMetalTextures: [UInt32: MTLTexture] = [:]
    private var activeStreams: [SCStream] = []
    private var streamOutputs: [DisplayLiveStreamOutput] = []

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
        textureLock.lock()
        defer { textureLock.unlock() }
        return liveMetalTextures[displayID]
    }

    public func stopLiveStreams() {
        let streamsToStop = activeStreams
        activeStreams.removeAll()
        streamOutputs.removeAll()

        textureLock.lock()
        liveMetalTextures.removeAll()
        liveCVTextures.removeAll()
        textureLock.unlock()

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

        var snapshots: [UInt32: DisplayCaptureSnapshot] = [:]
        for id in displayIDs {
            snapshots[id] = .empty(displayID: id)
        }

        guard (includeRefraction || includeFloatingWindows) else {
            return snapshots
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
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

            for scDisplay in content.displays where displayIDs.contains(scDisplay.displayID) {
                let displayID = scDisplay.displayID
                let targetWidth = max(1, min(Int(scDisplay.width), 2560))
                let targetHeight = max(1, min(Int(scDisplay.height), 1600))

                if includeFloatingWindows {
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

                    let backdropTex = await captureImageTexture(
                        filter: cleanBackdropFilter,
                        width: targetWidth,
                        height: targetHeight
                    )

                    var capturedFloating: [CapturedFloatingWindow] = []
                    for (desc, normFrame) in selected {
                        guard let scWin = scWindowByID[desc.windowID] else { continue }
                        let winFilter = SCContentFilter(desktopIndependentWindow: scWin)
                        let wPx = max(64, min(Int(desc.frame.width * 2), 1920))
                        let hPx = max(48, min(Int(desc.frame.height * 2), 1200))
                        if let tex = await captureImageTexture(filter: winFilter, width: wPx, height: hPx) {
                            capturedFloating.append(
                                CapturedFloatingWindow(
                                    input: FloatingWindowInput(id: desc.windowID, normalizedFrame: normFrame),
                                    texture: tex
                                )
                            )
                        }
                    }

                    NSLog("Hydrator capture display %u: backdrop=%@ floatingWindows=%d", displayID, backdropTex != nil ? "ok" : "nil", capturedFloating.count)

                    await startLiveBackdropStream(
                        displayID: displayID,
                        filter: cleanBackdropFilter,
                        width: targetWidth,
                        height: targetHeight
                    )

                    snapshots[displayID] = DisplayCaptureSnapshot(
                        displayID: displayID,
                        backdropTexture: backdropTex,
                        floatingWindows: capturedFloating
                    )
                } else {
                    let filter = SCContentFilter(
                        display: scDisplay,
                        excludingApplications: ownApps,
                        exceptingWindows: []
                    )
                    let backdropTex = await captureImageTexture(
                        filter: filter,
                        width: targetWidth,
                        height: targetHeight
                    )
                    await startLiveBackdropStream(
                        displayID: displayID,
                        filter: filter,
                        width: targetWidth,
                        height: targetHeight
                    )
                    snapshots[displayID] = DisplayCaptureSnapshot(
                        displayID: displayID,
                        backdropTexture: backdropTex,
                        floatingWindows: []
                    )
                }
            }
        } catch {
            return snapshots
        }

        return snapshots
    }

    private func startLiveBackdropStream(
        displayID: UInt32,
        filter: SCContentFilter,
        width: Int,
        height: Int
    ) async {
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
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
            activeStreams.append(stream)
            streamOutputs.append(output)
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

        textureLock.lock()
        liveCVTextures[displayID] = cvTex
        liveMetalTextures[displayID] = mtlTex
        textureLock.unlock()
    }

    private func captureImageTexture(
        filter: SCContentFilter,
        width: Int,
        height: Int
    ) async -> MTLTexture? {
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.showsCursor = false
        cfg.capturesAudio = false

        guard let cgImage = try? await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: cfg
        ) else {
            return nil
        }
        return try? renderer.makeTexture(from: cgImage)
    }
}
