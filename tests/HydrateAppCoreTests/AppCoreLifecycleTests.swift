import CoreGraphics
import Foundation
import HydrateAppCore
import HydrateCore
import HydrateVision
import XCTest

private final class MockCameraController: CameraControlling {
    private(set) var isRunning: Bool = false
    private(set) var warmUpCount: Int = 0
    private(set) var startCount: Int = 0
    private(set) var stopCount: Int = 0
    private var handler: ((DrinkTrackingSnapshot) -> Void)?

    func warmUpPreview() {
        warmUpCount += 1
    }

    func startDetection(requiredDuration: Double, onUpdate: @escaping (DrinkTrackingSnapshot) -> Void) {
        isRunning = true
        startCount += 1
        handler = onUpdate
    }

    func stopDetection() {
        isRunning = false
        stopCount += 1
        handler = nil
    }

    func emit(_ snapshot: DrinkTrackingSnapshot) {
        handler?(snapshot)
    }
}

final class AppCoreLifecycleTests: XCTestCase {
    private func makeIsolatedStore(name: String) -> HydrationSettingsStore {
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".harness/runs/p3-tests/\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        return HydrationSettingsStore(directoryURL: dir)
    }

    func testScreenCaptureGeometryNormalizesAndExcludesOwnApp() {
        let display = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
        let ownWindow = CapturableWindowDescriptor(
            windowID: 1, ownerPID: 999, ownerBundleID: "com.hydratemac.app",
            windowLayer: 0, isOnScreen: true,
            frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080)
        )
        let frontApp = CapturableWindowDescriptor(
            windowID: 2, ownerPID: 100, ownerBundleID: "com.example.browser",
            windowLayer: 0, isOnScreen: true,
            frame: CGRect(x: 2020, y: 80, width: 800, height: 500)
        )
        let backApp = CapturableWindowDescriptor(
            windowID: 3, ownerPID: 101, ownerBundleID: "com.example.editor",
            windowLayer: 0, isOnScreen: true,
            frame: CGRect(x: 2120, y: 580, width: 600, height: 500)
        )
        let dockChrome = CapturableWindowDescriptor(
            windowID: 4, ownerPID: 50, ownerBundleID: "com.apple.dock",
            windowLayer: 0, isOnScreen: true,
            frame: CGRect(x: 1920, y: 1000, width: 1920, height: 80)
        )

        let selected = ScreenCaptureGeometry.selectFloatingWindows(
            candidatesFrontToBack: [ownWindow, frontApp, backApp, dockChrome],
            displayFrame: display,
            excludingPID: 999,
            excludingBundleID: "com.hydratemac.app"
        )

        // Expect back-to-front order (backApp first, frontApp second), own app & dock excluded
        XCTAssertEqual(selected.map(\.descriptor.windowID), [3, 2])

        // backApp sits at the very bottom (localTopY=580, h=500 -> bottom at 1080 -> normBottomY=0.0)
        XCTAssertEqual(selected[0].normalizedFrame.minY, 0.0, accuracy: 1e-5)
        XCTAssertEqual(selected[0].normalizedFrame.minX, 200.0 / 1920.0, accuracy: 1e-5)

        // frontApp has localTopY=80, h=500 -> bottom at 580 -> normBottomY = 1 - 580/1080
        XCTAssertEqual(selected[1].normalizedFrame.minY, 1.0 - 580.0 / 1080.0, accuracy: 1e-5)
    }

    func testSettingsStoreIsolatesPersistenceAndResetsDailyCount() throws {
        let store = makeIsolatedStore(name: "settings-isolation")
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        var saved = HydrationSettings(
            intervalMinutes: 45,
            floatingWindowsEnabled: false,
            refractionEnabled: true,
            fastCascade: false,
            drinksCompletedToday: 5,
            lastDrinkDayKey: HydrationSettings.dayKey(for: yesterday)
        )
        try store.save(saved)

        let reloadedSameDay = store.load(now: yesterday)
        XCTAssertEqual(reloadedSameDay.intervalMinutes, 45)
        XCTAssertEqual(reloadedSameDay.floatingWindowsEnabled, false)
        XCTAssertEqual(reloadedSameDay.launchAtLogin, true)
        XCTAssertEqual(reloadedSameDay.drinksCompletedToday, 5)

        let reloadedToday = store.load(now: Date())
        XCTAssertEqual(reloadedToday.drinksCompletedToday, 0)
        saved.drinksCompletedToday = 0
        XCTAssertEqual(reloadedToday.intervalMinutes, saved.intervalMinutes)
    }

    func testFullHydrationLifecycleCameraActivationAndAutoDrain() {
        let store = makeIsolatedStore(name: "full-lifecycle")
        let camera = MockCameraController()
        let displays = [
            DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isPrimary: true),
            DisplayDescriptor(id: 2, frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), isPrimary: false)
        ]
        let controller = HydrationSessionController(
            displays: displays,
            settingsStore: store,
            cameraController: camera
        )

        XCTAssertEqual(controller.state, .idle)
        XCTAssertFalse(camera.isRunning)
        XCTAssertEqual(camera.startCount, 0)

        controller.triggerReminder(demoMode: false)
        XCTAssertEqual(controller.state, .filling(demoMode: false))
        XCTAssertEqual(camera.warmUpCount, 1, "Camera preview warms up during water rise for instant display")
        XCTAssertFalse(camera.isRunning, "Detection loop starts once screens finish filling")

        // Advance through fill duration
        for _ in 0..<200 {
            _ = controller.tick(dt: 1.0 / 60.0)
            if controller.state == .awaitingDrink { break }
        }
        XCTAssertEqual(controller.state, .awaitingDrink)
        XCTAssertTrue(camera.isRunning)
        XCTAssertEqual(camera.startCount, 1)

        // Partial drinking keeps camera active and water full
        camera.emit(DrinkTrackingSnapshot(
            status: .drinking, progress: 0.5, activeBottle: nil,
            mouthAnchor: nil, isHeld: true, isAtMouth: true
        ))
        XCTAssertEqual(controller.state, .awaitingDrink)
        XCTAssertTrue(camera.isRunning)

        // Confirmed drinking stops camera, records timestamp in log, plays confirmation ripple, then drains
        camera.emit(DrinkTrackingSnapshot(
            status: .confirmed, progress: 1.0, activeBottle: nil,
            mouthAnchor: nil, isHeld: true, isAtMouth: true
        ))
        XCTAssertEqual(controller.state, .confirming(progress: 0.0))
        XCTAssertFalse(camera.isRunning)
        XCTAssertEqual(camera.stopCount, 1)
        XCTAssertEqual(controller.settings.drinksCompletedToday, 1)
        XCTAssertEqual(controller.settings.drinkLog.count, 1)
        XCTAssertEqual(controller.settings.dailySummaries().first?.count, 1)

        // Advance through confirmation ripple -> transitions to draining -> idle
        for _ in 0..<100 {
            _ = controller.tick(dt: 1.0 / 60.0)
            if controller.state == .draining { break }
        }
        XCTAssertEqual(controller.state, .draining)

        for _ in 0..<150 {
            _ = controller.tick(dt: 1.0 / 60.0)
            if controller.state == .idle { break }
        }
        XCTAssertEqual(controller.state, .idle)
    }

    func testDemoModeNeverStartsCameraAndEmergencyDismissStopsCamera() {
        let store = makeIsolatedStore(name: "demo-and-dismiss")
        let camera = MockCameraController()
        let displays = [
            DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isPrimary: true)
        ]
        let controller = HydrationSessionController(
            displays: displays,
            settingsStore: store,
            cameraController: camera,
            demoHoldDuration: 0.4
        )

        // Demo mode runs idle -> filling -> demoHold -> draining -> idle with 0 camera starts
        controller.triggerReminder(demoMode: true)
        for _ in 0..<300 {
            _ = controller.tick(dt: 1.0 / 60.0)
            if controller.state == .idle { break }
        }
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(camera.startCount, 0)

        // Emergency dismiss during awaitingDrink turns off camera and drains
        controller.triggerReminder(demoMode: false)
        for _ in 0..<200 {
            _ = controller.tick(dt: 1.0 / 60.0)
            if controller.state == .awaitingDrink { break }
        }
        XCTAssertTrue(camera.isRunning)
        controller.emergencyDismiss()
        XCTAssertFalse(camera.isRunning)
        XCTAssertEqual(controller.state, .draining)
    }

    func testAbsenceDefersBeforeFloodAndAutoDrainsWithoutIncrementingSips() {
        let store = makeIsolatedStore(name: "absence-handling")
        let camera = MockCameraController()
        let displays = [
            DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isPrimary: true)
        ]
        let controller = HydrationSessionController(
            displays: displays,
            settingsStore: store,
            cameraController: camera,
            absenceSnoozeSeconds: 120.0
        )

        // Defer before flood keeps state idle and schedules 2m re-check
        controller.deferForAbsence()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.secondsUntilNextReminder, 120.0, accuracy: 1e-6)

        // Absence while flooded auto-drains, stops camera, does NOT count as a sip, and snoozes 2m
        controller.triggerReminder(demoMode: false)
        for _ in 0..<200 {
            _ = controller.tick(dt: 1.0 / 60.0)
            if controller.state == .awaitingDrink { break }
        }
        XCTAssertTrue(camera.isRunning)

        camera.emit(DrinkTrackingSnapshot(
            status: .searching, progress: 0.0, activeBottle: nil,
            mouthAnchor: nil, isHeld: false, isAtMouth: false,
            drinkingProbability: 0.05, faceDetected: false,
            absentSeconds: 60.5, shouldAutoDrainForAbsence: true
        ))
        XCTAssertEqual(controller.state, .draining)
        XCTAssertFalse(camera.isRunning)
        XCTAssertEqual(controller.settings.drinksCompletedToday, 0)

        for _ in 0..<150 {
            _ = controller.tick(dt: 1.0 / 60.0)
            if controller.state == .idle { break }
        }
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.secondsUntilNextReminder, 120.0, accuracy: 1e-6)
    }

    func testActiveHoursGatingDaytimeOvernightAndDisabled() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        func makeTime(_ h: Int, _ m: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: h, minute: m))!
        }

        let daytime = HydrationSettings(activeHoursEnabled: true, activeStartMinutes: 9 * 60, activeEndMinutes: 22 * 60)
        XCTAssertTrue(daytime.isWithinActiveHours(at: makeTime(9, 0), calendar: cal))
        XCTAssertTrue(daytime.isWithinActiveHours(at: makeTime(15, 30), calendar: cal))
        XCTAssertFalse(daytime.isWithinActiveHours(at: makeTime(22, 0), calendar: cal))
        XCTAssertFalse(daytime.isWithinActiveHours(at: makeTime(23, 15), calendar: cal))
        XCTAssertFalse(daytime.isWithinActiveHours(at: makeTime(8, 59), calendar: cal))

        let overnight = HydrationSettings(activeHoursEnabled: true, activeStartMinutes: 21 * 60, activeEndMinutes: 3 * 60)
        XCTAssertTrue(overnight.isWithinActiveHours(at: makeTime(23, 30), calendar: cal))
        XCTAssertTrue(overnight.isWithinActiveHours(at: makeTime(2, 0), calendar: cal))
        XCTAssertFalse(overnight.isWithinActiveHours(at: makeTime(12, 0), calendar: cal))

        let disabled = HydrationSettings(activeHoursEnabled: false, activeStartMinutes: 9 * 60, activeEndMinutes: 17 * 60)
        XCTAssertTrue(disabled.isWithinActiveHours(at: makeTime(23, 45), calendar: cal))

        // Controller must NOT count down or auto-trigger outside active hours
        let store = makeIsolatedStore(name: "active-hours-controller")
        try store.save(HydrationSettings(intervalMinutes: 1, activeHoursEnabled: true, activeStartMinutes: 9 * 60, activeEndMinutes: 17 * 60))
        let controller = HydrationSessionController(
            displays: [DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isPrimary: true)],
            settingsStore: store
        )
        let localLateNight = Calendar.current.date(bySettingHour: 23, minute: 30, second: 0, of: Date())!
        _ = controller.tick(dt: 65.0, now: localLateNight)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.secondsUntilNextReminder, 60.0, accuracy: 1e-6)
    }

    func testScreenCaptureCallbackBridgeHandlesNilNilAndDoubleInvokeSafely() async {
        struct DummyError: Error {}

        let okValue: Int? = await ScreenCaptureCallbackBridge.awaitOptionalResult { done in
            done(42, nil)
        }
        XCTAssertEqual(okValue, 42)

        let errValue: Int? = await ScreenCaptureCallbackBridge.awaitOptionalResult { done in
            done(42, DummyError())
        }
        XCTAssertNil(errValue)

        // Regression: macOS 15 SCScreenshotManager can invoke completion with (nil, nil),
        // which traps in Swift's synthesized async thunk. Must return nil cleanly.
        let nilNilValue: Int? = await ScreenCaptureCallbackBridge.awaitOptionalResult { done in
            done(nil, nil)
        }
        XCTAssertNil(nilNilValue)

        // Guard against duplicate callbacks resuming a continuation twice.
        let doubleInvokeValue: Int? = await ScreenCaptureCallbackBridge.awaitOptionalResult { done in
            done(nil, nil)
            done(99, nil)
        }
        XCTAssertNil(doubleInvokeValue)
    }
}
