import AppKit
import HydrateAppCore
import HydrateCore
import HydrateVision
import SwiftUI

final class AppCoordinator: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var settingsWindowController: SettingsWindowController!
    private var renderer: MetalWaterRenderer!
    private var overlayManager: OverlayWindowManager!
    private var captureService: ScreenCaptureService!
    private var cameraService: CameraCaptureService!
    private let soundService = WaterSoundService()
    private var hudController: CameraHUDPanelController!
    private var sessionController: HydrationSessionController!
    private var menuModel: MenuBarViewModel!

    private var idleTimer: Timer?
    private var animationTimer: Timer?
    private var lastFrameUptime: Double = 0
    private var shaderElapsed: Float = 0
    private var isCapturingBackdrop = false
    private var isCheckingPresence = false
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        do {
            renderer = try MetalWaterRenderer()
        } catch {
            NSLog("Hydrator failed to initialize Metal renderer: \(error)")
            NSApp.terminate(nil)
            return
        }

        let displays = OverlayWindowManager.currentDisplayDescriptors()
        overlayManager = OverlayWindowManager(renderer: renderer)
        captureService = ScreenCaptureService(renderer: renderer)
        cameraService = CameraCaptureService()
        cameraService.preloadModel()
        cameraService.preloadModel()
        sessionController = HydrationSessionController(
            displays: displays,
            settingsStore: HydrationSettingsStore(),
            cameraController: cameraService
        )
        menuModel = MenuBarViewModel(settings: sessionController.settings)
        menuModel.displayCount = displays.count
        menuModel.secondsRemaining = sessionController.secondsUntilNextReminder
        LaunchAtLoginService.setEnabled(sessionController.settings.launchAtLogin)
        refreshPermissions()

        hudController = CameraHUDPanelController(session: cameraService.session) { [weak self] in
            self?.sessionController.emergencyDismiss()
        }

        settingsWindowController = SettingsWindowController { [weak self] in
            guard let self else { fatalError("Coordinator deallocated") }
            return SettingsWindowView(
                model: self.menuModel,
                onSelectInterval: { [weak self] mins in
                    self?.sessionController.updateSettings { $0.intervalMinutes = mins }
                    self?.menuModel.secondsRemaining = self?.sessionController.secondsUntilNextReminder ?? Double(mins * 60)
                    self?.updateStatusTitle()
                },
                onToggleFloating: { [weak self] val in
                    self?.sessionController.updateSettings { $0.floatingWindowsEnabled = val }
                },
                onToggleRefraction: { [weak self] val in
                    self?.sessionController.updateSettings { $0.refractionEnabled = val }
                },
                onToggleFastCascade: { [weak self] val in
                    self?.sessionController.updateSettings { $0.fastCascade = val }
                },
                onToggleLaunchAtLogin: { [weak self] val in
                    LaunchAtLoginService.setEnabled(val)
                    self?.sessionController.updateSettings { $0.launchAtLogin = val }
                },
                onToggleSound: { [weak self] val in
                    self?.sessionController.updateSettings { $0.soundEnabled = val }
                    if !val { self?.soundService.stop() }
                },
                onToggleActiveHours: { [weak self] val in
                    self?.sessionController.updateSettings { $0.activeHoursEnabled = val }
                    self?.updateStatusTitle()
                },
                onChangeActiveHours: { [weak self] startMins, endMins in
                    self?.sessionController.updateSettings {
                        $0.activeStartMinutes = startMins
                        $0.activeEndMinutes = endMins
                    }
                    self?.updateStatusTitle()
                },
                onRequestScreenPermission: { [weak self] in
                    ScreenCaptureService.requestScreenRecordingPermission()
                    self?.openPrivacyPane("Privacy_ScreenCapture")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self?.refreshPermissions() }
                },
                onRequestCameraPermission: { [weak self] in
                    switch CameraCaptureService.permissionState() {
                    case .notDetermined:
                        CameraCaptureService.requestPermission { _ in
                            self?.refreshPermissions()
                        }
                    default:
                        self?.openPrivacyPane("Privacy_Camera")
                    }
                },
                onRelaunchApp: { [weak self] in
                    self?.relaunchApp()
                },
                onClearLog: { [weak self] in
                    self?.sessionController.updateSettings {
                        $0.drinkLog.removeAll()
                        $0.drinksCompletedToday = 0
                    }
                }
            )
        }

        wireCallbacks()
        setupStatusItem()
        installHotkeys()
        observeScreenChanges()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshPermissions()
        }
        startIdleTimer()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cameraService?.stopDetection()
        captureService?.stopLiveStreams()
        if let monitor = globalKeyMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
    }

    private func wireCallbacks() {
        cameraService.onErrorChanged = { [weak self] message in
            self?.hudController.viewModel.errorMessage = message
        }

        sessionController.onDrinkProgressChanged = { [weak self] snapshot in
            self?.hudController.viewModel.snapshot = snapshot
        }

        sessionController.onSettingsChanged = { [weak self] settings in
            self?.menuModel.settings = settings
        }

        sessionController.onStateChanged = { [weak self] newState in
            guard let self else { return }
            self.menuModel.state = newState
            self.playSound(for: newState)
            switch newState {
            case .idle:
                self.stopAnimationLoop()
                self.captureService.stopLiveStreams()
                self.hudController.hide()
                self.overlayManager.hideOverlays()
                self.updateStatusTitle()
            case .filling:
                self.overlayManager.showOverlays()
                self.startAnimationLoop()
            case .awaitingDrink:
                self.hudController.show()
            case .confirming(let p):
                self.hudController.showConfirmation(progress: p)
            case .demoHold:
                self.hudController.hide()
            case .draining:
                self.hudController.hide()
            }
        }
    }

    private func playSound(for state: HydrationSessionState) {
        guard
            sessionController.settings.soundEnabled,
            let cue = WaterSoundCue.cue(for: state, timeline: sessionController.timeline)
        else { return }
        soundService.play(cue)
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "drop.fill", accessibilityDescription: "Hydrator")
            button.imagePosition = .imageLeading
            button.action = #selector(togglePopover)
            button.target = self
        }
        updateStatusTitle()

        let view = MenuBarPopoverView(
            model: menuModel,
            onTriggerNow: { [weak self] in self?.startHydrationFlow() },
            onDrainNow: { [weak self] in self?.sessionController.emergencyDismiss() },
            onTogglePause: { [weak self] in
                self?.sessionController.updateSettings { $0.timerPaused.toggle() }
                self?.updateStatusTitle()
            },
            onOpenSettings: { [weak self] in
                self?.popover.performClose(nil)
                self?.refreshPermissions()
                self?.settingsWindowController.show()
            },
            onQuit: { NSApp.terminate(nil) }
        )

        popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: view)
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        refreshPermissions()
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func startHydrationFlow() {
        guard sessionController.state == .idle, !isCapturingBackdrop else { return }
        popover.performClose(nil)
        isCapturingBackdrop = true

        overlayManager.rebuildDisplays()
        let displays = OverlayWindowManager.currentDisplayDescriptors()
        sessionController.updateDisplays(displays)
        menuModel.displayCount = displays.count
        if sessionController.settings.soundEnabled {
            soundService.prepare(timeline: sessionController.timeline)
        }

        let includeRefraction = sessionController.settings.refractionEnabled
        let includeFloating = sessionController.settings.floatingWindowsEnabled

        Task { [weak self] in
            guard let self else { return }
            let captures = await self.captureService.captureDisplays(
                displayIDs: displays.map(\.id),
                includeRefraction: includeRefraction,
                includeFloatingWindows: includeFloating
            )
            await MainActor.run {
                self.isCapturingBackdrop = false
                self.overlayManager.applyCaptures(captures)
                self.sessionController.triggerReminder(demoMode: false)
            }
        }
    }

    private func startIdleTimer() {
        idleTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.sessionController.state == .idle && !self.isCheckingPresence && !self.isCapturingBackdrop {
                let now = Date()
                if !self.sessionController.settings.timerPaused && self.sessionController.settings.isWithinActiveHours(at: now) {
                    let next = self.sessionController.secondsUntilNextReminder - 1.0
                    if next <= 0 {
                        self.checkPresenceAndTrigger()
                    } else {
                        _ = self.sessionController.tick(dt: 1.0, now: now)
                    }
                }
                self.menuModel.secondsRemaining = self.sessionController.secondsUntilNextReminder
                self.updateStatusTitle()
            }
        }
    }

    private func checkPresenceAndTrigger() {
        guard sessionController.state == .idle, !isCheckingPresence, !isCapturingBackdrop else { return }
        guard sessionController.settings.isWithinActiveHours() else { return }
        isCheckingPresence = true
        cameraService.checkPresence(timeoutSeconds: 2.4) { [weak self] present in
            guard let self else { return }
            self.isCheckingPresence = false
            guard self.sessionController.state == .idle else { return }
            if present && self.sessionController.settings.isWithinActiveHours() {
                self.startHydrationFlow()
            } else {
                self.sessionController.deferForAbsence()
                self.menuModel.secondsRemaining = self.sessionController.secondsUntilNextReminder
                self.updateStatusTitle()
            }
        }
    }

    private func startAnimationLoop() {
        guard animationTimer == nil else { return }
        lastFrameUptime = ProcessInfo.processInfo.systemUptime
        shaderElapsed = 0

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = min(max(now - self.lastFrameUptime, 1.0 / 120.0), 0.05)
            self.lastFrameUptime = now
            self.shaderElapsed += Float(dt)

            let states = self.sessionController.tick(dt: dt)
            if case .confirming(let p) = self.sessionController.state {
                self.hudController.showConfirmation(progress: p)
            }

            self.overlayManager.renderFrame(
                states: states,
                elapsedTime: self.shaderElapsed,
                rippleProgress: Float(self.sessionController.rippleProgress),
                refractionEnabled: self.sessionController.settings.refractionEnabled,
                floatingWindowsEnabled: self.sessionController.settings.floatingWindowsEnabled,
                liveBackdropProvider: { [weak self] displayID in
                    self?.captureService.liveBackdropTexture(for: displayID)
                }
            )
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func stopAnimationLoop() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    private func installHotkeys() {
        let handler: (NSEvent) -> Bool = { [weak self] event in
            let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
            let isEscapeCombo = flags == [.command, .option, .shift]
                && event.charactersIgnoringModifiers?.lowercased() == "w"
            if isEscapeCombo {
                DispatchQueue.main.async {
                    self?.sessionController.emergencyDismiss()
                }
                return true
            }
            return false
        }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            _ = handler(event)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handler(event) ? nil : event
        }
    }

    private func observeScreenChanges() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.overlayManager.rebuildDisplays()
            let displays = OverlayWindowManager.currentDisplayDescriptors()
            self.sessionController.updateDisplays(displays)
            self.menuModel.displayCount = displays.count
        }
    }

    private func refreshPermissions() {
        menuModel.hasScreenPermission = ScreenCaptureService.hasScreenRecordingPermission()
        menuModel.cameraPermission = CameraCaptureService.permissionState()
    }

    private func updateStatusTitle() {
        guard let button = statusItem?.button else { return }
        if sessionController.settings.timerPaused {
            button.title = " ⏸"
        } else if sessionController.state != .idle {
            button.title = " 💧"
        } else if !sessionController.settings.isWithinActiveHours() {
            button.title = " 🌙"
        } else {
            let mins = max(1, Int(ceil(sessionController.secondsUntilNextReminder / 60.0)))
            button.title = " \(mins)m"
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", bundleURL.path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
