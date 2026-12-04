import CoreGraphics
import Foundation

public enum DrinkStatus: String, Equatable, Sendable {
    case searching
    case bottleVisible
    case drinking
    case confirmed
}

public struct DrinkFrameObservation: Equatable, Sendable {
    public let timestamp: Double
    public let drinkware: [DrinkwareDetection]
    public let mouthAnchor: CGPoint?
    public let faceScale: CGFloat?
    public let handPoints: [CGPoint]

    public init(
        timestamp: Double,
        drinkware: [DrinkwareDetection],
        mouthAnchor: CGPoint?,
        faceScale: CGFloat? = nil,
        handPoints: [CGPoint] = []
    ) {
        self.timestamp = timestamp
        self.drinkware = drinkware
        self.mouthAnchor = mouthAnchor
        self.faceScale = faceScale
        self.handPoints = handPoints
    }
}

public struct DrinkTrackerConfig: Equatable, Sendable {
    public var requiredDuration: Double
    public var occlusionGraceSeconds: Double
    public var mouthMemorySeconds: Double
    public var decayRatePerSecond: Double
    public var requireHandContact: Bool
    public var handPadding: CGFloat

    public init(
        requiredDuration: Double = 1.5,
        occlusionGraceSeconds: Double = 0.45,
        mouthMemorySeconds: Double = 3.0,
        decayRatePerSecond: Double = 0.65,
        requireHandContact: Bool = true,
        handPadding: CGFloat = 0.13
    ) {
        self.requiredDuration = requiredDuration
        self.occlusionGraceSeconds = occlusionGraceSeconds
        self.mouthMemorySeconds = mouthMemorySeconds
        self.decayRatePerSecond = decayRatePerSecond
        self.requireHandContact = requireHandContact
        self.handPadding = handPadding
    }
}

public struct DrinkTrackingSnapshot: Equatable, Sendable {
    public let status: DrinkStatus
    public let progress: Double
    public let activeBottle: DrinkwareDetection?
    public let mouthAnchor: CGPoint?
    public let isHeld: Bool
    public let isAtMouth: Bool
    public let drinkingProbability: Double
    public let faceDetected: Bool
    public let absentSeconds: Double
    public let shouldAutoDrainForAbsence: Bool

    public init(
        status: DrinkStatus,
        progress: Double,
        activeBottle: DrinkwareDetection?,
        mouthAnchor: CGPoint?,
        isHeld: Bool,
        isAtMouth: Bool,
        drinkingProbability: Double = 0.0,
        faceDetected: Bool = true,
        absentSeconds: Double = 0.0,
        shouldAutoDrainForAbsence: Bool = false
    ) {
        self.status = status
        self.progress = progress
        self.activeBottle = activeBottle
        self.mouthAnchor = mouthAnchor
        self.isHeld = isHeld
        self.isAtMouth = isAtMouth
        self.drinkingProbability = drinkingProbability
        self.faceDetected = faceDetected
        self.absentSeconds = absentSeconds
        self.shouldAutoDrainForAbsence = shouldAutoDrainForAbsence
    }

    public var statusText: String {
        if shouldAutoDrainForAbsence {
            return "Away from desk — draining…"
        }
        if !faceDetected && status == .searching {
            return "Step into view & take a sip"
        }
        switch status {
        case .searching:
            return "Take a sip from your bottle"
        case .bottleVisible:
            return "Bottle spotted — take a sip"
        case .drinking:
            return "Drinking detected…"
        case .confirmed:
            return "Hydrated! Draining…"
        }
    }
}

public final class DrinkDetectionTracker {
    public let config: DrinkTrackerConfig
    private var accumulatedSeconds: Double = 0
    private var lastTimestamp: Double?
    private var lastDrinkMatchTimestamp: Double?
    private var lastHandNearTimestamp: Double?
    private var lastKnownMouth: CGPoint?
    private var lastKnownMouthTimestamp: Double?
    private var lastKnownFaceScale: CGFloat = 0.16
    private var confirmed: Bool = false

    public init(config: DrinkTrackerConfig = DrinkTrackerConfig()) {
        self.config = config
    }

    public func reset() {
        accumulatedSeconds = 0
        lastTimestamp = nil
        lastDrinkMatchTimestamp = nil
        lastHandNearTimestamp = nil
        lastKnownMouth = nil
        lastKnownMouthTimestamp = nil
        lastKnownFaceScale = 0.16
        confirmed = false
    }

    public func update(with frame: DrinkFrameObservation) -> DrinkTrackingSnapshot {
        let dt: Double
        if let prev = lastTimestamp {
            dt = min(max(frame.timestamp - prev, 0.0), 0.5)
        } else {
            dt = 0.0
        }
        lastTimestamp = frame.timestamp

        if let mouth = frame.mouthAnchor {
            lastKnownMouth = mouth
            lastKnownMouthTimestamp = frame.timestamp
        }
        if let scale = frame.faceScale, scale > 0.04 {
            lastKnownFaceScale = min(max(scale, 0.08), 0.35)
        }

        let effectiveMouth: CGPoint?
        if let mouth = frame.mouthAnchor {
            effectiveMouth = mouth
        } else if let cached = lastKnownMouth,
                  let mouthTs = lastKnownMouthTimestamp,
                  (frame.timestamp - mouthTs) <= config.mouthMemorySeconds {
            effectiveMouth = cached
        } else {
            effectiveMouth = nil
        }

        if confirmed {
            return DrinkTrackingSnapshot(
                status: .confirmed,
                progress: 1.0,
                activeBottle: frame.drinkware.first,
                mouthAnchor: effectiveMouth,
                isHeld: true,
                isAtMouth: true
            )
        }

        var matchedBottle: DrinkwareDetection?
        var anyHeld = false
        var anyAtMouth = false

        for item in frame.drinkware {
            let heldNow = isBottleHeld(item.boundingBox, handPoints: frame.handPoints)
            if heldNow {
                anyHeld = true
                lastHandNearTimestamp = frame.timestamp
            }
            let atMouth = isBottleAtMouth(item.boundingBox, mouth: effectiveMouth, faceScale: lastKnownFaceScale)
            if atMouth {
                anyAtMouth = true
            }
            let heldWithGrace = !config.requireHandContact
                || heldNow
                || (lastHandNearTimestamp.map { (frame.timestamp - $0) <= 0.75 } ?? false)
            if atMouth && heldWithGrace {
                matchedBottle = item
                break
            }
        }

        let isDrinkingNow = matchedBottle != nil
        let withinOcclusionGrace: Bool
        if isDrinkingNow {
            lastDrinkMatchTimestamp = frame.timestamp
            withinOcclusionGrace = true
        } else if let lastMatch = lastDrinkMatchTimestamp,
                  accumulatedSeconds > 0,
                  (frame.timestamp - lastMatch) <= config.occlusionGraceSeconds {
            withinOcclusionGrace = true
        } else {
            withinOcclusionGrace = false
        }

        if isDrinkingNow {
            accumulatedSeconds += dt
        } else if !withinOcclusionGrace {
            accumulatedSeconds = max(0.0, accumulatedSeconds - dt * config.decayRatePerSecond)
        }

        let progress = min(max(accumulatedSeconds / max(config.requiredDuration, 0.1), 0.0), 1.0)
        if progress >= 1.0 {
            confirmed = true
            return DrinkTrackingSnapshot(
                status: .confirmed,
                progress: 1.0,
                activeBottle: matchedBottle ?? frame.drinkware.first,
                mouthAnchor: effectiveMouth,
                isHeld: true,
                isAtMouth: true
            )
        }

        let status: DrinkStatus
        if isDrinkingNow || (withinOcclusionGrace && accumulatedSeconds > 0) {
            status = .drinking
        } else if !frame.drinkware.isEmpty {
            status = .bottleVisible
        } else {
            status = .searching
        }

        return DrinkTrackingSnapshot(
            status: status,
            progress: progress,
            activeBottle: matchedBottle ?? frame.drinkware.first,
            mouthAnchor: effectiveMouth,
            isHeld: anyHeld,
            isAtMouth: anyAtMouth
        )
    }

    private func isBottleHeld(_ box: CGRect, handPoints: [CGPoint]) -> Bool {
        guard !handPoints.isEmpty else { return false }
        let expanded = box.insetBy(dx: -config.handPadding, dy: -config.handPadding)
        return handPoints.contains { expanded.contains($0) }
    }

    private func isBottleAtMouth(_ box: CGRect, mouth: CGPoint?, faceScale: CGFloat) -> Bool {
        guard let mouth else { return false }
        let mouthZone = CGRect(
            x: mouth.x - faceScale * 0.95,
            y: mouth.y - faceScale * 0.95,
            width: faceScale * 1.9,
            height: faceScale * 1.6
        )
        if box.intersects(mouthZone) {
            return true
        }
        let topCenter = CGPoint(x: box.midX, y: box.maxY)
        let dist = hypot(topCenter.x - mouth.x, topCenter.y - mouth.y)
        return dist <= faceScale * 1.15
    }
}
