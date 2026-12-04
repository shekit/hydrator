import AppKit
import AVFoundation
import HydrateVision
import SwiftUI

final class CameraPreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer
    private var sessionObserver: NSObjectProtocol?

    init(session: AVCaptureSession) {
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)
        // The connection does not exist until the session is configured, after the only layout pass.
        sessionObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.didStartRunningNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in self?.mirrorPreview() }
    }

    deinit {
        sessionObserver.map(NotificationCenter.default.removeObserver)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
        mirrorPreview()
    }

    private func mirrorPreview() {
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
    }
}

struct CameraPreviewRepresentable: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> CameraPreviewNSView {
        CameraPreviewNSView(session: session)
    }

    func updateNSView(_ nsView: CameraPreviewNSView, context: Context) {}
}

final class CameraHUDViewModel: ObservableObject {
    @Published var snapshot: DrinkTrackingSnapshot?
    @Published var errorMessage: String?
    @Published var isConfirmed: Bool = false
    @Published var confirmProgress: Double = 0.0
}

struct CenterCameraHUDView: View {
    @ObservedObject var model: CameraHUDViewModel
    let session: AVCaptureSession

    private var progress: Double {
        model.isConfirmed ? 1.0 : (model.snapshot?.progress ?? 0.0)
    }

    private var isSipping: Bool {
        !model.isConfirmed && progress >= 0.02
    }

    private var ringColor: Color {
        if model.isConfirmed {
            return Color(red: 0.16, green: 0.88, blue: 0.48)
        }
        if isSipping {
            return Color(red: 0.18, green: 0.86, blue: 1.0)
        }
        return Color.white.opacity(0.60)
    }

    private var haloColor: Color {
        if model.isConfirmed {
            return Color(red: 0.16, green: 0.88, blue: 0.48).opacity(0.72)
        }
        if isSipping {
            return Color(red: 0.18, green: 0.86, blue: 1.0).opacity(0.45)
        }
        return Color.black.opacity(0.35)
    }

    private var circleFadeOpacity: Double {
        guard model.isConfirmed else { return 1.0 }
        return max(0.0, 1.0 - max(0.0, (model.confirmProgress - 0.65) / 0.35))
    }

    var body: some View {
        ZStack {
            // Centered camera circle (+30%: 400pt circle, 434pt ring) + minimal cue below
            VStack(spacing: 20) {
                ZStack {
                    if model.errorMessage == nil {
                        CameraPreviewRepresentable(session: session)
                            .frame(width: 400, height: 400)
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Color.black.opacity(0.45))
                            .frame(width: 400, height: 400)
                            .overlay(
                                Image(systemName: "video.slash.fill")
                                    .font(.system(size: 72))
                                    .foregroundStyle(.white.opacity(0.85))
                            )
                    }

                    if model.isConfirmed {
                        Circle()
                            .fill(Color(red: 0.12, green: 0.78, blue: 0.42).opacity(0.32))
                            .frame(width: 400, height: 400)
                            .overlay(
                                Image(systemName: "checkmark")
                                    .font(.system(size: 112, weight: .bold))
                                    .foregroundStyle(.white)
                                    .shadow(color: Color.black.opacity(0.35), radius: 12)
                            )
                            .transition(.scale.combined(with: .opacity))
                    }

                    Circle()
                        .stroke(Color.white.opacity(0.24), lineWidth: 16.0)
                        .frame(width: 434, height: 434)

                    Circle()
                        .trim(from: 0, to: CGFloat(min(max(progress, 0.0), 1.0)))
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 16.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 434, height: 434)
                        .animation(.easeOut(duration: 0.12), value: progress)
                }
                .shadow(color: haloColor, radius: model.isConfirmed ? 56 : 32)
                .scaleEffect(model.isConfirmed ? 1.05 : 1.0)
                .animation(.spring(response: 0.28, dampingFraction: 0.62), value: model.isConfirmed)

                ZStack {
                    if let err = model.errorMessage {
                        Text(err)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.55), in: Capsule())
                    } else if model.isConfirmed {
                        Color.clear.frame(height: 64)
                    } else if isSipping {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 64, weight: .light, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .shadow(color: Color.black.opacity(0.45), radius: 10, y: 2)
                    } else if let snap = model.snapshot, !snap.faceDetected && snap.absentSeconds >= 5.0 {
                        let left = max(0, Int((60.0 - snap.absentSeconds).rounded(.up)))
                        Text("\(left)s")
                            .font(.system(size: 26, weight: .light, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.75))
                            .shadow(color: Color.black.opacity(0.4), radius: 6)
                    } else {
                        Image(systemName: "cup.and.saucer.fill")
                            .font(.system(size: 50, weight: .light))
                            .foregroundStyle(.white.opacity(0.92))
                            .shadow(color: Color.black.opacity(0.4), radius: 10, y: 2)
                    }
                }
                .frame(height: 64)
            }
            .offset(y: 30)
            .opacity(circleFadeOpacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct BottomDismissPillView: View {
    let onDismiss: () -> Void

    var body: some View {
        Button(action: onDismiss) {
            HStack(spacing: 6) {
                Text("Dismiss")
                    .font(.system(size: 12, weight: .medium))
                Text("⌘⌥⇧W")
                    .font(.system(size: 11, design: .monospaced))
                    .opacity(0.70)
            }
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(Color.black.opacity(0.32)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .shadow(color: Color.black.opacity(0.25), radius: 8, y: 3)
    }
}

final class CameraHUDPanelController {
    let viewModel = CameraHUDViewModel()
    private let centerPanel: NSPanel
    private let dismissPanel: NSPanel

    init(session: AVCaptureSession, onDismiss: @escaping () -> Void) {
        let initialFrame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let hudView = CenterCameraHUDView(model: viewModel, session: session)
        let centerHost = NSHostingView(rootView: hudView)
        centerHost.frame = NSRect(origin: .zero, size: initialFrame.size)
        centerHost.autoresizingMask = [.width, .height]

        let cPanel = NSPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        cPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 2)
        cPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        cPanel.isOpaque = false
        cPanel.backgroundColor = .clear
        cPanel.hasShadow = false
        cPanel.ignoresMouseEvents = true
        cPanel.contentView = centerHost
        cPanel.isReleasedWhenClosed = false
        self.centerPanel = cPanel

        let dismissHost = NSHostingView(rootView: BottomDismissPillView(onDismiss: onDismiss))
        dismissHost.frame = NSRect(x: 0, y: 0, width: 170, height: 38)

        let dPanel = NSPanel(
            contentRect: dismissHost.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        dPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 3)
        dPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        dPanel.isOpaque = false
        dPanel.backgroundColor = .clear
        dPanel.hasShadow = false
        dPanel.contentView = dismissHost
        dPanel.isReleasedWhenClosed = false
        self.dismissPanel = dPanel
    }

    func show() {
        viewModel.isConfirmed = false
        viewModel.confirmProgress = 0.0
        positionOnPrimaryScreen()
        centerPanel.orderFrontRegardless()
        dismissPanel.orderFrontRegardless()
    }

    func showConfirmation(progress: Double) {
        viewModel.isConfirmed = true
        viewModel.confirmProgress = progress
        dismissPanel.orderOut(nil)
    }

    func hide() {
        centerPanel.orderOut(nil)
        dismissPanel.orderOut(nil)
        viewModel.snapshot = nil
        viewModel.errorMessage = nil
        viewModel.isConfirmed = false
        viewModel.confirmProgress = 0.0
    }

    private func positionOnPrimaryScreen() {
        guard let screen = NSScreen.screens.first else { return }
        let frame = screen.frame
        centerPanel.setFrame(frame, display: false)
        centerPanel.contentView?.frame = NSRect(origin: .zero, size: frame.size)

        let dSize = dismissPanel.frame.size
        dismissPanel.setFrameOrigin(NSPoint(
            x: frame.midX - dSize.width * 0.5,
            y: frame.minY + 26
        ))
    }
}
