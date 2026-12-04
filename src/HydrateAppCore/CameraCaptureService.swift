import AVFoundation
import CoreVideo
import Foundation
import HydrateVision
import Vision

public enum CameraPermissionState: String, Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
    case unavailable
}

public final class CameraCaptureService: NSObject, CameraControlling, AVCaptureVideoDataOutputSampleBufferDelegate {
    private enum CaptureMode {
        case idle
        case warmingUp
        case presenceCheck(startedAt: Double, deadline: Double, consecutiveHits: Int, completion: (Bool) -> Void)
        case drinkDetection
    }

    public let session = AVCaptureSession()
    public private(set) var isRunning: Bool = false
    public private(set) var lastErrorMessage: String?

    public var onErrorChanged: ((String?) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.hydratemac.camera.session", qos: .userInitiated)
    private let visionQueue = DispatchQueue(label: "com.hydratemac.camera.vision", qos: .userInitiated)
    private let modelLoadQueue = DispatchQueue(label: "com.hydratemac.camera.model", qos: .utility)
    private let videoOutput = AVCaptureVideoDataOutput()

    private var isConfigured = false
    private var clipClassifier: MobileCLIPDrinkClassifier?
    private var isLoadingModel = false
    private var clipTracker: CLIPDrinkSessionTracker?
    private var updateHandler: ((DrinkTrackingSnapshot) -> Void)?
    private let stateLock = NSLock()
    private var mode: CaptureMode = .idle
    private var isProcessingFrame = false
    private var lastProcessedTime: Double = 0
    private let minFrameInterval: Double = 1.0 / 15.0

    public override init() {
        super.init()
    }

    public static func permissionState() -> CameraPermissionState {
        guard AVCaptureDevice.default(for: .video) != nil else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    public static func requestPermission(completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    /// Preloads MobileCLIP2 CoreML model on a background queue at app startup without turning on the camera.
    public func preloadModel() {
        stateLock.lock()
        if clipClassifier != nil || isLoadingModel {
            stateLock.unlock()
            return
        }
        isLoadingModel = true
        stateLock.unlock()

        modelLoadQueue.async { [weak self] in
            guard let self else { return }
            let loaded = try? MobileCLIPDrinkClassifier()
            self.stateLock.lock()
            if let loaded { self.clipClassifier = loaded }
            self.isLoadingModel = false
            self.stateLock.unlock()
        }
    }

    /// Starts the webcam preview immediately during the water-rise animation so video is instant when the circle opens.
    public func warmUpPreview() {
        guard Self.permissionState() == .authorized else { return }
        preloadModel()

        stateLock.lock()
        if case .idle = mode {
            mode = .warmingUp
        }
        isRunning = true
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                guard self.configureSession() else { return }
                self.isConfigured = true
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    /// Brief silent webcam check before flooding: requires 3 confirmed close-up face frames
    /// (confidence >= 0.75, size >= 8%x10%) within `timeoutSeconds` after sensor auto-exposure settles.
    /// Fails closed (`false`) if screen is locked, camera is unavailable, or no face is confirmed.
    public func checkPresence(timeoutSeconds: Double = 2.4, completion: @escaping (Bool) -> Void) {
        if Self.isScreenLocked() || Self.permissionState() != .authorized {
            DispatchQueue.main.async { completion(false) }
            return
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        let deadline = startedAt + max(timeoutSeconds, 0.8)
        stateLock.lock()
        mode = .presenceCheck(startedAt: startedAt, deadline: deadline, consecutiveHits: 0, completion: completion)
        isRunning = true
        isProcessingFrame = false
        lastProcessedTime = 0
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                guard self.configureSession() else {
                    self.finishPresenceCheck(found: false)
                    return
                }
                self.isConfigured = true
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds + 0.15) { [weak self] in
            self?.finishPresenceCheck(found: false)
        }
    }

    private static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    public func startDetection(
        requiredDuration: Double,
        onUpdate: @escaping (DrinkTrackingSnapshot) -> Void
    ) {
        preloadModel()

        stateLock.lock()
        updateHandler = onUpdate
        mode = .drinkDetection
        isRunning = true
        isProcessingFrame = false
        lastProcessedTime = 0
        clipClassifier?.reset()
        clipTracker = CLIPDrinkSessionTracker(
            config: CLIPDrinkTrackerConfig(
                threshold: 0.55,
                requiredDuration: max(0.8, requiredDuration),
                absenceAutoDrainSeconds: 60.0
            )
        )
        stateLock.unlock()

        let startBlock: () -> Void = { [weak self] in
            guard let self else { return }
            self.sessionQueue.async {
                self.startSessionLocked()
            }
        }

        switch Self.permissionState() {
        case .authorized:
            startBlock()
        case .notDetermined:
            Self.requestPermission { [weak self] granted in
                if granted {
                    startBlock()
                } else {
                    self?.reportError("Camera permission denied. Enable Camera in Settings or press Dismiss.")
                }
            }
        case .denied:
            reportError("Camera permission denied. Enable Camera in Settings or press Dismiss.")
        case .unavailable:
            reportError("No camera detected. Press Dismiss to drain.")
        }
    }

    public func stopDetection() {
        stateLock.lock()
        isRunning = false
        mode = .idle
        updateHandler = nil
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    private func finishPresenceCheck(found: Bool) {
        var callback: ((Bool) -> Void)?
        stateLock.lock()
        if case .presenceCheck(_, _, _, let completion) = mode {
            callback = completion
            mode = found ? .warmingUp : .idle
            isRunning = found
        }
        stateLock.unlock()

        guard let completion = callback else { return }

        if !found {
            sessionQueue.async { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                let stillIdle: Bool
                if case .idle = self.mode { stillIdle = true } else { stillIdle = false }
                self.stateLock.unlock()
                if stillIdle && self.session.isRunning {
                    self.session.stopRunning()
                }
            }
        }

        DispatchQueue.main.async {
            completion(found)
        }
    }

    private func startSessionLocked() {
        stateLock.lock()
        let shouldRun = isRunning
        stateLock.unlock()
        guard shouldRun else { return }

        // Start camera preview immediately without ever blocking on CoreML load
        if !isConfigured {
            guard configureSession() else { return }
            isConfigured = true
        }

        reportError(nil)
        if !session.isRunning {
            session.startRunning()
        }
    }

    private func configureSession() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .vga640x480
        guard
            let device = AVCaptureDevice.default(for: .video),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input)
        else {
            reportError("Could not attach webcam input.")
            return false
        }
        session.addInput(input)

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoOutput.setSampleBufferDelegate(self, queue: visionQueue)
        guard session.canAddOutput(videoOutput) else {
            reportError("Could not attach video output.")
            return false
        }
        session.addOutput(videoOutput)
        return true
    }

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        let activeMode = mode
        let busy = isProcessingFrame
        let handler = updateHandler
        let classifier = clipClassifier
        let tracker = clipTracker
        if busy || (now - lastProcessedTime) < minFrameInterval {
            stateLock.unlock()
            return
        }
        switch activeMode {
        case .idle, .warmingUp:
            stateLock.unlock()
            return
        case .presenceCheck, .drinkDetection:
            isProcessingFrame = true
            lastProcessedTime = now
            stateLock.unlock()
        }

        defer {
            stateLock.lock()
            isProcessingFrame = false
            stateLock.unlock()
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        switch activeMode {
        case .idle, .warmingUp:
            return

        case .presenceCheck(let startedAt, let deadline, _, _):
            // Skip first 0.3s while camera auto-exposure warms up from dark frame
            if (now - startedAt) < 0.30 {
                return
            }
            let faceReq = VNDetectFaceLandmarksRequest()
            let reqHandler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .upMirrored, options: [:])
            try? reqHandler.perform([faceReq])

            let hasRealSeatedFace = (faceReq.results ?? []).contains { face in
                face.confidence >= 0.75
                    && face.boundingBox.width >= 0.08
                    && face.boundingBox.height >= 0.10
                    && (face.landmarks?.leftEye != nil || face.landmarks?.rightEye != nil || face.landmarks?.nose != nil)
            }

            var reachedRequiredHits = false
            stateLock.lock()
            if case .presenceCheck(let s, let d, let hits, let comp) = mode {
                let nextHits = hasRealSeatedFace ? (hits + 1) : 0
                if nextHits >= 3 {
                    reachedRequiredHits = true
                } else {
                    mode = .presenceCheck(startedAt: s, deadline: d, consecutiveHits: nextHits, completion: comp)
                }
            }
            stateLock.unlock()

            if reachedRequiredHits {
                finishPresenceCheck(found: true)
            } else if now >= deadline {
                finishPresenceCheck(found: false)
            }

        case .drinkDetection:
            guard let classifier, let tracker else { return }
            if let classification = try? classifier.classify(
                pixelBuffer: pixelBuffer,
                timestamp: now,
                orientation: .upMirrored
            ) {
                let snapshot = tracker.update(with: classification, timestamp: now)
                DispatchQueue.main.async {
                    handler?(snapshot)
                }
            }
        }
    }

    private func reportError(_ message: String?) {
        DispatchQueue.main.async { [weak self] in
            self?.lastErrorMessage = message
            self?.onErrorChanged?(message)
        }
    }
}
