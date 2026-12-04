import Foundation

public enum CascadePhase: String, Equatable, Sendable {
    case idle
    case filling
    case holdingFull
    case draining
}

public struct CascadeConfig: Equatable, Sendable {
    public var baseFillDuration: Double
    public var extraFillPerScreen: Double
    public var maxFillDuration: Double
    public var baseDrainDuration: Double
    public var extraDrainPerScreen: Double
    public var maxDrainDuration: Double
    public var overlapFraction: Double

    public init(
        baseFillDuration: Double = 2.0,
        extraFillPerScreen: Double = 0.65,
        maxFillDuration: Double = 3.8,
        baseDrainDuration: Double = 1.2,
        extraDrainPerScreen: Double = 0.35,
        maxDrainDuration: Double = 2.2,
        overlapFraction: Double = 0.28
    ) {
        self.baseFillDuration = baseFillDuration
        self.extraFillPerScreen = extraFillPerScreen
        self.maxFillDuration = maxFillDuration
        self.baseDrainDuration = baseDrainDuration
        self.extraDrainPerScreen = extraDrainPerScreen
        self.maxDrainDuration = maxDrainDuration
        self.overlapFraction = min(max(overlapFraction, 0.0), 0.75)
    }

    public func totalFillDuration(screenCount: Int) -> Double {
        let count = max(1, screenCount)
        return min(maxFillDuration, baseFillDuration + extraFillPerScreen * Double(count - 1))
    }

    public func totalDrainDuration(screenCount: Int) -> Double {
        let count = max(1, screenCount)
        return min(maxDrainDuration, baseDrainDuration + extraDrainPerScreen * Double(count - 1))
    }
}

public struct ScreenWaterState: Equatable, Sendable {
    public let displayID: UInt32
    public let orderIndex: Int
    public let fillLevel: Double
    public let velocity: Double
    public let phase: CascadePhase
}

public final class CascadeTimeline {
    public private(set) var orderedDisplays: [OrderedDisplay]
    public let config: CascadeConfig
    public private(set) var phase: CascadePhase = .idle
    public private(set) var phaseElapsed: Double = 0.0

    private var drainStartLevels: [UInt32: Double] = [:]
    private var lastLevels: [UInt32: Double] = [:]

    public init(displays: [DisplayDescriptor], config: CascadeConfig = CascadeConfig()) {
        self.orderedDisplays = DisplayTopology.orderedDisplays(displays)
        self.config = config
    }

    public func updateDisplays(_ displays: [DisplayDescriptor]) {
        self.orderedDisplays = DisplayTopology.orderedDisplays(displays)
        if phase == .holdingFull {
            for item in orderedDisplays {
                lastLevels[item.descriptor.id] = 1.0
            }
        }
    }

    public func startFill() {
        phase = .filling
        phaseElapsed = 0.0
        drainStartLevels.removeAll()
    }

    public func startDrain() {
        guard phase != .idle else { return }
        let current = currentLevels()
        drainStartLevels = current
        phase = .draining
        phaseElapsed = 0.0
    }

    public func reset() {
        phase = .idle
        phaseElapsed = 0.0
        drainStartLevels.removeAll()
        lastLevels.removeAll()
    }

    @discardableResult
    public func advance(by dt: Double) -> [ScreenWaterState] {
        let safeDt = max(0.0, dt)
        let prevLevels = currentLevels()

        switch phase {
        case .idle:
            break
        case .filling:
            phaseElapsed += safeDt
            if phaseElapsed >= config.totalFillDuration(screenCount: orderedDisplays.count) {
                phase = .holdingFull
                phaseElapsed = 0.0
            }
        case .holdingFull:
            phaseElapsed += safeDt
        case .draining:
            phaseElapsed += safeDt
            if phaseElapsed >= config.totalDrainDuration(screenCount: orderedDisplays.count) {
                phase = .idle
                phaseElapsed = 0.0
                drainStartLevels.removeAll()
            }
        }

        let newLevels = currentLevels()
        lastLevels = newLevels

        return orderedDisplays.map { item in
            let id = item.descriptor.id
            let level = newLevels[id] ?? 0.0
            let prev = prevLevels[id] ?? level
            let vel = safeDt > 1e-6 ? (level - prev) / safeDt : 0.0
            return ScreenWaterState(
                displayID: id,
                orderIndex: item.orderIndex,
                fillLevel: level,
                velocity: vel,
                phase: phase
            )
        }
    }

    public func snapshot() -> [ScreenWaterState] {
        let levels = currentLevels()
        return orderedDisplays.map { item in
            ScreenWaterState(
                displayID: item.descriptor.id,
                orderIndex: item.orderIndex,
                fillLevel: levels[item.descriptor.id] ?? 0.0,
                velocity: 0.0,
                phase: phase
            )
        }
    }

    private func currentLevels() -> [UInt32: Double] {
        let count = orderedDisplays.count
        guard count > 0 else { return [:] }

        var levels: [UInt32: Double] = [:]
        switch phase {
        case .idle:
            for item in orderedDisplays { levels[item.descriptor.id] = 0.0 }
        case .holdingFull:
            for item in orderedDisplays { levels[item.descriptor.id] = 1.0 }
        case .filling:
            let total = config.totalFillDuration(screenCount: count)
            let progress = min(max(phaseElapsed / total, 0.0), 1.0)
            for item in orderedDisplays {
                let local = segmentProgress(global: progress, index: item.orderIndex, count: count)
                levels[item.descriptor.id] = easeFluidRise(local)
            }
        case .draining:
            let total = config.totalDrainDuration(screenCount: count)
            let progress = min(max(phaseElapsed / total, 0.0), 1.0)
            for item in orderedDisplays {
                let reverseIndex = (count - 1) - item.orderIndex
                let local = segmentProgress(global: progress, index: reverseIndex, count: count)
                let start = drainStartLevels[item.descriptor.id] ?? 1.0
                levels[item.descriptor.id] = start * (1.0 - easeFluidDrain(local))
            }
        }
        return levels
    }

    private func segmentProgress(global: Double, index: Int, count: Int) -> Double {
        guard count > 1 else { return global }
        let stride = 1.0 - config.overlapFraction
        let span = 1.0 / (1.0 + Double(count - 1) * stride)
        let start = Double(index) * span * stride
        let raw = (global - start) / span
        return min(max(raw, 0.0), 1.0)
    }

    private func easeFluidRise(_ t: Double) -> Double {
        let c = min(max(t, 0.0), 1.0)
        return c < 0.5
            ? 4.0 * c * c * c
            : 1.0 - pow(-2.0 * c + 2.0, 3.0) / 2.0
    }

    private func easeFluidDrain(_ t: Double) -> Double {
        let c = min(max(t, 0.0), 1.0)
        return c * c * (3.0 - 2.0 * c)
    }
}
