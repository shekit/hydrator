import Foundation
import HydrateCore
import HydrateVision

public enum HydrationSessionState: Equatable, Sendable {
    case idle
    case filling(demoMode: Bool)
    case awaitingDrink
    case confirming(progress: Double)
    case demoHold(remainingSeconds: Double)
    case draining
}

public protocol CameraControlling: AnyObject {
    var isRunning: Bool { get }
    func warmUpPreview()
    func startDetection(requiredDuration: Double, onUpdate: @escaping (DrinkTrackingSnapshot) -> Void)
    func stopDetection()
}

public extension CameraControlling {
    func warmUpPreview() {}
}

public final class HydrationSessionController {
    public private(set) var state: HydrationSessionState = .idle
    public private(set) var settings: HydrationSettings
    public private(set) var secondsUntilNextReminder: Double
    public private(set) var latestDrinkSnapshot: DrinkTrackingSnapshot?
    public private(set) var timeline: CascadeTimeline
    public private(set) var rippleProgress: Double = 0.0

    public var onStateChanged: ((HydrationSessionState) -> Void)?
    public var onDrinkProgressChanged: ((DrinkTrackingSnapshot?) -> Void)?
    public var onSettingsChanged: ((HydrationSettings) -> Void)?

    private let settingsStore: HydrationSettingsStore
    private weak var cameraController: CameraControlling?
    private let demoHoldDuration: Double
    private let confirmationDuration: Double
    private let absenceSnoozeSeconds: Double
    private var nextResetDurationOverride: Double?
    private var confirmElapsed: Double = 0.0

    public init(
        displays: [DisplayDescriptor],
        settingsStore: HydrationSettingsStore = HydrationSettingsStore(),
        cameraController: CameraControlling? = nil,
        demoHoldDuration: Double = 2.0,
        confirmationDuration: Double = 1.35,
        absenceSnoozeSeconds: Double = 120.0
    ) {
        self.settingsStore = settingsStore
        let loaded = settingsStore.load()
        self.settings = loaded
        self.secondsUntilNextReminder = Double(loaded.intervalMinutes * 60)
        self.cameraController = cameraController
        self.demoHoldDuration = demoHoldDuration
        self.confirmationDuration = max(0.2, confirmationDuration)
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
        rippleProgress = 0.0
        confirmElapsed = 0.0
        onDrinkProgressChanged?(nil)
        timeline.startFill()
        if !demoMode {
            // Warm up camera sensor during the ~2s water rise so video is live on frame 1 when circle appears
            cameraController?.warmUpPreview()
        }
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
        rippleProgress = 0.0
        timeline.startDrain()
        transition(to: .draining)
    }

    public func handleDrinkSnapshot(_ snapshot: DrinkTrackingSnapshot, now: Date = Date()) {
        guard state == .awaitingDrink else { return }
        latestDrinkSnapshot = snapshot
        onDrinkProgressChanged?(snapshot)

        if snapshot.status == .confirmed {
            cameraController?.stopDetection()
            settings.recordDrink(at: now)
            try? settingsStore.save(settings)
            onSettingsChanged?(settings)

            nextResetDurationOverride = nil
            confirmElapsed = 0.0
            rippleProgress = 0.001
            transition(to: .confirming(progress: 0.0))
        } else if snapshot.shouldAutoDrainForAbsence {
            cameraController?.stopDetection()
            nextResetDurationOverride = absenceSnoozeSeconds
            rippleProgress = 0.0
            timeline.startDrain()
            transition(to: .draining)
        }
    }

    @discardableResult
    public func tick(dt: Double, now: Date = Date()) -> [ScreenWaterState] {
        let safeDt = max(0.0, dt)

        switch state {
        case .idle:
            if !settings.timerPaused && settings.isWithinActiveHours(at: now) {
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

        case .confirming:
            confirmElapsed += safeDt
            let p = min(max(confirmElapsed / confirmationDuration, 0.0), 1.0)
            rippleProgress = p
            let states = timeline.advance(by: safeDt)
            if p >= 1.0 {
                rippleProgress = 0.0
                timeline.startDrain()
                transition(to: .draining)
            } else {
                state = .confirming(progress: p)
            }
            return states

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
                rippleProgress = 0.0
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
