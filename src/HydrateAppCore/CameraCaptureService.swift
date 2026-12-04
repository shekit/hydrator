import AVFoundation
import CoreVideo
import Foundation
import HydrateVision

public enum CameraPermissionState: String, Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
    case unavailable
}

public final class CameraCaptureService: NSObject, CameraControlling, AVCaptureVideoDataOutputSampleBufferDelegate {
    public let session = AVCaptureSession()
    public private(set) var isRunning: Bool = false
    public private(set) var lastErrorMessage: String?

    public var onErrorChanged: ((String?) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.hydratemac.camera.session", qos: .userInitiated)
    private let visionQueue = DispatchQueue(label: "com.hydratemac.camera.vision", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()

    private var isConfigured = false
    private var visionDetector: VisionDrinkDetector?
    private var updateHandler: ((DrinkTrackingSnapshot) -> Void)?
    private let stateLock = NSLock()
    private var isProcessingFrame = false
    private var lastProcessedTime: Double = 0
    private let minFrameInterval: Double = 1.0 / 12.0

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

    public func startDetection(
        requiredDuration: Double,
        onUpdate: @escaping (DrinkTrackingSnapshot) -> Void
    ) {
        stateLock.lock()
        updateHandler = onUpdate
        isRunning = true
        isProcessingFrame = false
        lastProcessedTime = 0
        stateLock.unlock()

        let startBlock: () -> Void = { [weak self] in
            guard let self else { return }
            self.sessionQueue.async {
                self.startSessionLocked(requiredDuration: requiredDuration)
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
                    self?.reportError("Camera permission denied. Enable Camera in System Settings or press Dismiss.")
                }
            }
        case .denied:
            reportError("Camera permission denied. Enable Camera in System Settings or press Dismiss.")
        case .unavailable:
            reportError("No camera detected. Press Dismiss to drain.")
        }
    }

    public func stopDetection() {
        stateLock.lock()
        isRunning = false
        updateHandler = nil
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    private func startSessionLocked(requiredDuration: Double) {
        stateLock.lock()
        let shouldRun = isRunning
        stateLock.unlock()
        guard shouldRun else { return }

        if visionDetector == nil {
            do {
                visionDetector = try VisionDrinkDetector(
                    trackerConfig: DrinkTrackerConfig(requiredDuration: requiredDuration)
                )
            } catch {
                reportError("Drink detector model failed to load: \(error)")
                return
            }
        } else {
            visionDetector?.reset()
        }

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
        let active = isRunning
        let busy = isProcessingFrame
        let handler = updateHandler
        if !active || busy || (now - lastProcessedTime) < minFrameInterval {
            stateLock.unlock()
            return
        }
        isProcessingFrame = true
        lastProcessedTime = now
        stateLock.unlock()

        defer {
            stateLock.lock()
            isProcessingFrame = false
            stateLock.unlock()
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer), let detector = visionDetector else {
            return
        }

        if let snapshot = try? detector.process(
            pixelBuffer: pixelBuffer,
            timestamp: now,
            orientation: .upMirrored
        ) {
            DispatchQueue.main.async {
                handler?(snapshot)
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
