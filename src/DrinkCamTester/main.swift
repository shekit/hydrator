import AppKit
import AVFoundation
import CoreVideo
import HydrateVision
import SwiftUI

final class TesterCameraEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()

    @Published var latest: CLIPDrinkClassification?
    @Published var sipProgress: Double = 0.0
    @Published var sipConfirmed: Bool = false
    @Published var threshold: Double = 0.55
    @Published var errorMessage: String?

    private let sessionQueue = DispatchQueue(label: "com.hydratemac.tester.session", qos: .userInitiated)
    private let visionQueue = DispatchQueue(label: "com.hydratemac.tester.vision", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let lock = NSLock()
    private var isProcessing = false
    private var lastFrameTime: Double = 0
    private var classifier: MobileCLIPDrinkClassifier?
    private var accumulatedSip: Double = 0
    private var lastSipTimestamp: Double = 0
    private var lastConfirmedAt: Double?

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSessionAsync()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.startSessionAsync()
                } else {
                    DispatchQueue.main.async { self?.errorMessage = "Camera access denied." }
                }
            }
        default:
            errorMessage = "Camera access denied. Enable in System Settings → Privacy → Camera."
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            if self?.session.isRunning == true {
                self?.session.stopRunning()
            }
        }
    }

    func resetSip() {
        lock.lock()
        accumulatedSip = 0
        lastConfirmedAt = nil
        lock.unlock()
        DispatchQueue.main.async {
            self.sipProgress = 0
            self.sipConfirmed = false
        }
    }

    private func startSessionAsync() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            do {
                self.classifier = try MobileCLIPDrinkClassifier()
            } catch {
                DispatchQueue.main.async { self.errorMessage = "Model load failed: \(error)" }
                return
            }

            self.session.beginConfiguration()
            self.session.sessionPreset = .vga640x480
            guard
                let device = AVCaptureDevice.default(for: .video),
                let input = try? AVCaptureDeviceInput(device: device),
                self.session.canAddInput(input)
            else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.errorMessage = "No webcam available." }
                return
            }
            self.session.addInput(input)

            self.videoOutput.alwaysDiscardsLateVideoFrames = true
            self.videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            self.videoOutput.setSampleBufferDelegate(self, queue: self.visionQueue)
            if self.session.canAddOutput(self.videoOutput) {
                self.session.addOutput(self.videoOutput)
            }
            self.session.commitConfiguration()
            self.session.startRunning()
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if isProcessing || (now - lastFrameTime) < (1.0 / 15.0) {
            lock.unlock()
            return
        }
        let dt = lastFrameTime > 0 ? min(now - lastFrameTime, 0.3) : 0
        isProcessing = true
        lastFrameTime = now
        let currentThreshold = threshold
        lock.unlock()

        defer {
            lock.lock()
            isProcessing = false
            lock.unlock()
        }

        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer), let classifier else { return }
        guard let result = try? classifier.classify(pixelBuffer: pb, timestamp: now, orientation: .upMirrored) else {
            return
        }

        let isDrinkingNow = result.isDrinking(threshold: currentThreshold)
        var progressOut: Double = 0
        var confirmedOut: Bool = false

        lock.lock()
        if let confirmedAt = lastConfirmedAt, (now - confirmedAt) > 2.2 {
            // Auto-reset after 2.2s so you can test multiple sips effortlessly
            accumulatedSip = 0
            lastConfirmedAt = nil
        }

        if lastConfirmedAt != nil {
            progressOut = 1.0
            confirmedOut = true
        } else {
            if isDrinkingNow {
                accumulatedSip += dt
                lastSipTimestamp = now
            } else if (now - lastSipTimestamp) > 0.35 {
                accumulatedSip = max(0, accumulatedSip - dt * 0.9)
            }
            progressOut = min(max(accumulatedSip / 1.2, 0.0), 1.0)
            if progressOut >= 1.0 {
                confirmedOut = true
                lastConfirmedAt = now
            }
        }
        lock.unlock()

        DispatchQueue.main.async {
            self.latest = result
            self.sipProgress = progressOut
            self.sipConfirmed = confirmedOut
        }
    }
}

final class PreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        previewLayer.videoGravity = .resizeAspect
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
        if let conn = previewLayer.connection, conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = true
        }
    }
}

struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> PreviewNSView { PreviewNSView(session: session) }
    func updateNSView(_ nsView: PreviewNSView, context: Context) {}
}

struct DrinkCamTesterView: View {
    @ObservedObject var engine: TesterCameraEngine

    var body: some View {
        HStack(spacing: 18) {
            ZStack {
                CameraPreviewView(session: engine.session)
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        GeometryReader { geo in
                            if let crop = engine.latest?.cropRect {
                                // Vision origin is bottom-left; SwiftUI origin is top-left
                                let rect = CGRect(
                                    x: crop.minX * geo.size.width,
                                    y: (1.0 - crop.maxY) * geo.size.height,
                                    width: crop.width * geo.size.width,
                                    height: crop.height * geo.size.height
                                )
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(
                                        engine.sipConfirmed ? Color.green : Color.cyan.opacity(0.9),
                                        style: StrokeStyle(lineWidth: 2.5, dash: [8, 5])
                                    )
                                    .frame(width: rect.width, height: rect.height)
                                    .position(x: rect.midX, y: rect.midY)
                                    .animation(.easeOut(duration: 0.1), value: crop)
                            }
                        }
                    )

                if engine.sipConfirmed {
                    VStack {
                        Text("DRINKING DETECTED!")
                            .font(.system(size: 18, weight: .heavy))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(Color.green.opacity(0.92), in: Capsule())
                            .shadow(radius: 10)
                        Spacer()
                    }
                    .padding(.top, 16)
                }

                if let err = engine.errorMessage {
                    Text(err)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(12)
                        .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .frame(width: 560, height: 420)

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MobileCLIP2-S2 (Local)")
                            .font(.system(size: 16, weight: .bold))
                        Text(String(
                            format: "%.1f ms/frame • Face: %@",
                            engine.latest?.inferenceMs ?? 0,
                            (engine.latest?.faceDetected ?? false) ? "Locked" : "Fallback"
                        ))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.12), lineWidth: 6)
                            .frame(width: 52, height: 52)
                        Circle()
                            .trim(from: 0, to: CGFloat(engine.sipProgress))
                            .stroke(engine.sipConfirmed ? Color.green : Color.cyan, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 52, height: 52)
                        Text("\(Int(engine.sipProgress * 100))%")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 9) {
                    ForEach(engine.latest?.scores ?? []) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(item.label)
                                    .font(.system(size: 12, weight: item.isPositive ? .bold : .medium))
                                    .foregroundStyle(item.isPositive ? .primary : .secondary)
                                Spacer()
                                Text(String(format: "%3.0f%%  (cos %.2f)", item.probability * 100, item.cosineSimilarity))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(item.isPositive && item.probability >= engine.threshold ? .green : .secondary)
                            }
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.08))
                                    Capsule()
                                        .fill(item.isPositive ? (item.probability >= engine.threshold ? Color.green : Color.cyan) : Color.secondary.opacity(0.45))
                                        .frame(width: max(4, g.size.width * CGFloat(item.probability)))
                                        .animation(.easeOut(duration: 0.08), value: item.probability)
                                }
                            }
                            .frame(height: 8)
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Trigger Threshold")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("\(Int(engine.threshold * 100))%")
                            .font(.system(size: 12, design: .monospaced))
                    }
                    Slider(value: $engine.threshold, in: 0.30...0.85, step: 0.05)
                }

                HStack {
                    Button("Reset Sip") { engine.resetSip() }
                    Spacer()
                    Button("Quit") { NSApp.terminate(nil) }
                }

                Spacer()
            }
            .frame(width: 320)
        }
        .padding(18)
        .onAppear { engine.start() }
        .onDisappear { engine.stop() }
    }
}

final class TesterAppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private let engine = TesterCameraEngine()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let view = DrinkCamTesterView(engine: engine)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 930, height: 470),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "HydrateMac — MobileCLIP2-S2 Live Drink Detection Tester"
        window.center()
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = TesterAppDelegate()
app.delegate = delegate
app.run()
