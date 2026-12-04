import Foundation
import HydrateCore
import HydrateVision

public enum HydrationSessionState: Equatable, Sendable {
    case idle
    case filling(demoMode: Bool)
    case awaitingDrink
    case demoHold(remainingSeconds: Double)
    case draining
}

public protocol CameraControlling: AnyObject {
    var isRunning: Bool { get }
    func startDetection(requiredDuration: Double, onUpdate: @escaping (DrinkTrackingSnapshot) -> Void)
    func stopDetection()
}

public final class HydrationSessionController {
    public private(set) var state: HydrationSessionState = .idle
    public private(set) var settings: HydrationSettings
    public private(set) var secondsUntilNextReminder: Double
    public private(set) var latestDrinkSnapshot: DrinkTrackingSnapshot?
    public private(set) var timeline: CascadeTimeline

    public var onStateChanged: ((HydrationSessionState) -> Void)?
    public var onDrinkProgressChanged: ((DrinkTrackingSnapshot?) -> Void)?
    public var onSettingsChanged: ((HydrationSettings) -> Void)?

    private let settingsStore: HydrationSettingsStore
    private weak var cameraController: CameraControlling?
    private let demoHoldDuration: Double
    private let absenceSnoozeSeconds: Double
    private var nextResetDurationOverride: Double?

    public init(
        displays: [DisplayDescriptor],
        settingsStore: HydrationSettingsStore = HydrationSettingsStore(),
        cameraController: CameraControlling? = nil,
        demoHoldDuration: Double = 2.0,
        absenceSnoozeSeconds: Double = 120.0
    ) {
        self.settingsStore = settingsStore
        let loaded = settingsStore.load()
        self.settings = loaded
        self.secondsUntilNextReminder = Double(loaded.intervalMinutes * 60)
        self.cameraController = cameraController
        self.demoHoldDuration = demoHoldDuration
        self.absenceSnoozeSeconds = absenceSnoozeSeconds
        self.timeline = CascadeTimeline(displays: displays, config: loaded.cascadeConfig)
    }

    public func attachCameraController(_ controller: CameraControlling) {
        self.cameraController = controller
    }

    public func updateDisplays(_ displays: [DisplayDescriptor]) {
        timeline.updateDisplays(displays)
    }

    public func updateSettings(_ mutate: (inout HydrationSettings) -> Void) {
        let oldInterval = settings.intervalMinutes
        let oldFast = settings.fastCascade
        mutate(&settings)
        if settings.intervalMinutes != oldInterval && state == .idle {
            secondsUntilNextReminder = Double(settings.intervalMinutes * 60)
        }
        if settings.fastCascade != oldFast && state == .idle {
            let currentDisplays = timeline.orderedDisplays.map(\.descriptor)
            timeline = CascadeTimeline(displays: currentDisplays, config: settings.cascadeConfig)
        }
        try? settingsStore.save(settings)
        onSettingsChanged?(settings)
    }

    public func triggerReminder(demoMode: Bool = false) {
        guard state == .idle else { return }
        latestDrinkSnapshot = nil
        onDrinkProgressChanged?(nil)
        timeline.startFill()
        transition(to: .filling(demoMode: demoMode))
    }

    public func deferForAbsence() {
        guard state == .idle else { return }
        secondsUntilNextReminder = absenceSnoozeSeconds
    }

    public func emergencyDismiss() {
        guard state != .idle && state != .draining else { return }
        cameraController?.stopDetection()
        nextResetDurationOverride = nil
        timeline.startDrain()
        transition(to: .draining)
    }

    public func handleDrinkSnapshot(_ snapshot: DrinkTrackingSnapshot, now: Date = Date()) {
        guard state == .awaitingDrink else { return }
        latestDrinkSnapshot = snapshot
        onDrinkProgressChanged?(snapshot)

        if snapshot.status == .confirmed {
            cameraController?.stopDetection()
            let today = HydrationSettings.dayKey(for: now)
            if settings.lastDrinkDayKey != today {
                settings.drinksCompletedToday = 0
                settings.lastDrinkDayKey = today
            }
            settings.drinksCompletedToday += 1
            try? settingsStore.save(settings)
            onSettingsChanged?(settings)

            nextResetDurationOverride = nil
            timeline.startDrain()
            transition(to: .draining)
        } else if snapshot.shouldAutoDrainForAbsence {
            cameraController?.stopDetection()
            nextResetDurationOverride = absenceSnoozeSeconds
            timeline.startDrain()
            transition(to: .draining)
        }
    }

    @discardableResult
    public func tick(dt: Double) -> [ScreenWaterState] {
        let safeDt = max(0.0, dt)

        switch state {
        case .idle:
            if !settings.timerPaused {
                secondsUntilNextReminder = max(0.0, secondsUntilNextReminder - safeDt)
                if secondsUntilNextReminder <= 0.0 {
                    triggerReminder(demoMode: false)
                }
            }
            return timeline.snapshot()

        case .filling(let demoMode):
            let states = timeline.advance(by: safeDt)
            if timeline.phase == .holdingFull {
                if demoMode {
                    transition(to: .demoHold(remainingSeconds: demoHoldDuration))
                } else {
                    transition(to: .awaitingDrink)
                    cameraController?.startDetection(requiredDuration: settings.drinkDurationSeconds) { [weak self] snap in
                        self?.handleDrinkSnapshot(snap)
                    }
                }
            }
            return states

        case .awaitingDrink:
            return timeline.advance(by: safeDt)

        case .demoHold(let remaining):
            let states = timeline.advance(by: safeDt)
            let nextRemaining = remaining - safeDt
            if nextRemaining <= 0.0 {
                timeline.startDrain()
                transition(to: .draining)
            } else {
                state = .demoHold(remainingSeconds: nextRemaining)
            }
            return states

        case .draining:
            let states = timeline.advance(by: safeDt)
            if timeline.phase == .idle {
                latestDrinkSnapshot = nil
                onDrinkProgressChanged?(nil)
                secondsUntilNextReminder = nextResetDurationOverride ?? Double(settings.intervalMinutes * 60)
                nextResetDurationOverride = nil
                transition(to: .idle)
            }
            return states
        }
    }

    private func transition(to newState: HydrationSessionState) {
        state = newState
        onStateChanged?(newState)
    }
}
