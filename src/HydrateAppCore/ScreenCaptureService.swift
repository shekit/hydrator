import CoreGraphics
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

public final class ScreenCaptureService {
    private let renderer: MetalWaterRenderer

    public init(renderer: MetalWaterRenderer) {
        self.renderer = renderer
    }

    public static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public func captureDisplays(
        displayIDs: [UInt32],
        includeRefraction: Bool,
        includeFloatingWindows: Bool
    ) async -> [UInt32: DisplayCaptureSnapshot] {
        var snapshots: [UInt32: DisplayCaptureSnapshot] = [:]
        for id in displayIDs {
            snapshots[id] = .empty(displayID: id)
        }

        guard includeRefraction, Self.hasScreenRecordingPermission() else {
            return snapshots
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let myPID = ProcessInfo.processInfo.processIdentifier
            let myBundleID = Bundle.main.bundleIdentifier
            let ownApps = content.applications.filter { app in
                app.processID == myPID || (myBundleID != nil && app.bundleIdentifier == myBundleID)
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

                    let ownWindows = content.windows.filter { win in
                        ownApps.contains(where: { $0.processID == win.owningApplication?.processID })
                    }
                    // Exclude own overlay windows and captured floating windows so wallpaper stays intact without ghosts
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
                        let wPx = max(64, min(Int(desc.frame.width), 1920))
                        let hPx = max(48, min(Int(desc.frame.height), 1200))
                        if let tex = await captureImageTexture(filter: winFilter, width: wPx, height: hPx) {
                            capturedFloating.append(
                                CapturedFloatingWindow(
                                    input: FloatingWindowInput(id: desc.windowID, normalizedFrame: normFrame),
                                    texture: tex
                                )
                            )
                        }
                    }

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
                    snapshots[displayID] = DisplayCaptureSnapshot(
                        displayID: displayID,
                        backdropTexture: backdropTex,
                        floatingWindows: []
                    )
                }
            }
        } catch {
            // Permission revoked or capture unavailable: fall back cleanly to translucent water mode
            return snapshots
        }

        return snapshots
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
