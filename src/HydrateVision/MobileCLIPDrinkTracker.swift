import Foundation

public struct CLIPDrinkTrackerConfig: Equatable, Sendable {
    public var threshold: Double
    public var requiredDuration: Double
    public var graceSeconds: Double
    public var decayRatePerSecond: Double
    public var absenceAutoDrainSeconds: Double

    public init(
        threshold: Double = 0.55,
        requiredDuration: Double = 1.2,
        graceSeconds: Double = 0.35,
        decayRatePerSecond: Double = 0.9,
        absenceAutoDrainSeconds: Double = 60.0
    ) {
        self.threshold = threshold
        self.requiredDuration = requiredDuration
        self.graceSeconds = graceSeconds
        self.decayRatePerSecond = decayRatePerSecond
        self.absenceAutoDrainSeconds = absenceAutoDrainSeconds
    }
}

public final class CLIPDrinkSessionTracker {
    public let config: CLIPDrinkTrackerConfig
    private var accumulatedSeconds: Double = 0
    private var lastTimestamp: Double?
    private var lastDrinkTimestamp: Double?
    private var continuousAbsenceSeconds: Double = 0
    private var confirmed: Bool = false

    public init(config: CLIPDrinkTrackerConfig = CLIPDrinkTrackerConfig()) {
        self.config = config
    }

    public func reset() {
        accumulatedSeconds = 0
        lastTimestamp = nil
        lastDrinkTimestamp = nil
        continuousAbsenceSeconds = 0
        confirmed = false
    }

    public func update(with classification: CLIPDrinkClassification, timestamp: Double) -> DrinkTrackingSnapshot {
        let dt: Double
        if let prev = lastTimestamp {
            dt = min(max(timestamp - prev, 0.0), 0.5)
        } else {
            dt = 0.0
        }
        lastTimestamp = timestamp

        if confirmed {
            return DrinkTrackingSnapshot(
                status: .confirmed,
                progress: 1.0,
                activeBottle: nil,
                mouthAnchor: nil,
                isHeld: true,
                isAtMouth: true,
                drinkingProbability: classification.drinkingProbability,
                faceDetected: classification.faceDetected,
                absentSeconds: 0,
                shouldAutoDrainForAbsence: false
            )
        }

        let isDrinkingNow = classification.isDrinking(threshold: config.threshold)
        let isHoldingNotDrinking = classification.topCategoryID == "holding_bottle"
        let isPresent = classification.faceDetected || isDrinkingNow || isHoldingNotDrinking

        if isPresent {
            continuousAbsenceSeconds = 0
        } else {
            continuousAbsenceSeconds += dt
        }

        if isDrinkingNow {
            accumulatedSeconds += dt
            lastDrinkTimestamp = timestamp
        } else {
            let inGrace = lastDrinkTimestamp.map { (timestamp - $0) <= config.graceSeconds } ?? false
            if !inGrace {
                accumulatedSeconds = max(0.0, accumulatedSeconds - dt * config.decayRatePerSecond)
            }
        }

        let progress = min(max(accumulatedSeconds / max(config.requiredDuration, 0.1), 0.0), 1.0)
        if progress >= 1.0 {
            confirmed = true
            return DrinkTrackingSnapshot(
                status: .confirmed,
                progress: 1.0,
                activeBottle: nil,
                mouthAnchor: nil,
                isHeld: true,
                isAtMouth: true,
                drinkingProbability: classification.drinkingProbability,
                faceDetected: classification.faceDetected,
                absentSeconds: 0,
                shouldAutoDrainForAbsence: false
            )
        }

        let shouldAutoDrain = continuousAbsenceSeconds >= config.absenceAutoDrainSeconds
        let status: DrinkStatus
        if isDrinkingNow || progress > 0.05 {
            status = .drinking
        } else if isHoldingNotDrinking {
            status = .bottleVisible
        } else {
            status = .searching
        }

        return DrinkTrackingSnapshot(
            status: status,
            progress: progress,
            activeBottle: nil,
            mouthAnchor: nil,
            isHeld: isDrinkingNow || isHoldingNotDrinking,
            isAtMouth: isDrinkingNow,
            drinkingProbability: classification.drinkingProbability,
            faceDetected: classification.faceDetected,
            absentSeconds: continuousAbsenceSeconds,
            shouldAutoDrainForAbsence: shouldAutoDrain
        )
    }
}
