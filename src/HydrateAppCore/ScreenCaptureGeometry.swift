import CoreGraphics
import Foundation
import HydrateCore

public struct CapturableWindowDescriptor: Equatable, Sendable {
    public let windowID: UInt32
    public let ownerPID: Int32
    public let ownerBundleID: String?
    public let windowLayer: Int
    public let isOnScreen: Bool
    /// Top-left global display coordinates (matching SCWindow.frame / CGWindowBounds).
    public let frame: CGRect

    public init(
        windowID: UInt32,
        ownerPID: Int32,
        ownerBundleID: String?,
        windowLayer: Int,
        isOnScreen: Bool,
        frame: CGRect
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerBundleID = ownerBundleID
        self.windowLayer = windowLayer
        self.isOnScreen = isOnScreen
        self.frame = frame
    }
}

public enum ScreenCaptureGeometry {
    public static let minWindowWidth: CGFloat = 90.0
    public static let minWindowHeight: CGFloat = 65.0
    public static let maxFloatingWindowsPerDisplay: Int = 10

    /// Converts top-left global window bounds (`SCWindow.frame`) into display-local
    /// bottom-up normalized `[0, 1]` coordinates matching `FloatingWindowInput`.
    public static func normalizeToBottomUp(windowFrame: CGRect, displayFrame: CGRect) -> CGRect {
        guard displayFrame.width > 0, displayFrame.height > 0 else { return .zero }
        let localX = windowFrame.minX - displayFrame.minX
        let localTopY = windowFrame.minY - displayFrame.minY

        let normX = localX / displayFrame.width
        let normW = windowFrame.width / displayFrame.width
        let normH = windowFrame.height / displayFrame.height
        let normBottomY = 1.0 - (localTopY + windowFrame.height) / displayFrame.height
        return CGRect(x: normX, y: normBottomY, width: normW, height: normH)
    }

    /// Filters visible normal app windows belonging to a display, excluding our own app
    /// and system chrome, returning back-to-front order (input is front-to-back).
    public static func selectFloatingWindows(
        candidatesFrontToBack: [CapturableWindowDescriptor],
        displayFrame: CGRect,
        excludingPID: Int32,
        excludingBundleID: String?
    ) -> [(descriptor: CapturableWindowDescriptor, normalizedFrame: CGRect)] {
        let excludedSystemBundles: Set<String> = [
            "com.apple.dock",
            "com.apple.WindowManager",
            "com.apple.controlcenter",
            "com.apple.notificationcenterui",
            "com.apple.SystemUIServer"
        ]

        let filtered = candidatesFrontToBack.filter { win in
            guard win.isOnScreen else { return false }
            guard win.windowLayer == 0 else { return false }
            guard win.ownerPID != excludingPID else { return false }
            if let bid = win.ownerBundleID {
                if let exBid = excludingBundleID, bid == exBid { return false }
                if excludedSystemBundles.contains(bid) { return false }
            }
            guard win.frame.width >= minWindowWidth, win.frame.height >= minWindowHeight else {
                return false
            }
            let intersection = win.frame.intersection(displayFrame)
            guard !intersection.isNull else { return false }
            let winArea = max(win.frame.width * win.frame.height, 1.0)
            let visibleFraction = (intersection.width * intersection.height) / winArea
            return visibleFraction >= 0.25
        }

        // Keep top N front-most windows, then reverse to back-to-front for painter's compositing
        let capped = Array(filtered.prefix(maxFloatingWindowsPerDisplay)).reversed()
        return capped.map { win in
            (win, normalizeToBottomUp(windowFrame: win.frame, displayFrame: displayFrame))
        }
    }
}
