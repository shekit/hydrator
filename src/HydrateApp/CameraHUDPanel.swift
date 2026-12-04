import AppKit
import AVFoundation
import HydrateVision
import SwiftUI

final class CameraPreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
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
}

struct CameraHUDView: View {
    @ObservedObject var model: CameraHUDViewModel
    let session: AVCaptureSession
    let onDismiss: () -> Void

    private var progress: Double {
        model.snapshot?.progress ?? 0.0
    }

    private var statusTitle: String {
        if let err = model.errorMessage {
            return err
        }
        return model.snapshot?.statusText ?? "Raise your water bottle & take a sip"
    }

    private var ringColor: Color {
        switch model.snapshot?.status {
        case .confirmed: return Color(red: 0.20, green: 0.90, blue: 0.62)
        case .drinking: return Color(red: 0.15, green: 0.82, blue: 0.98)
        case .bottleVisible: return Color(red: 0.45, green: 0.85, blue: 1.0)
        default: return Color.white.opacity(0.65)
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if model.errorMessage == nil {
                    CameraPreviewRepresentable(session: session)
                        .frame(width: 68, height: 68)
                        .clipShape(Circle())
                } else {
                    Circle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 68, height: 68)
                        .overlay(
                            Image(systemName: "video.slash.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(.white.opacity(0.8))
                        )
                }

                Circle()
                    .stroke(Color.white.opacity(0.20), lineWidth: 4.5)
                    .frame(width: 74, height: 74)

                Circle()
                    .trim(from: 0, to: CGFloat(min(max(progress, 0.0), 1.0)))
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 74, height: 74)
                    .animation(.easeOut(duration: 0.12), value: progress)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "drop.fill")
                        .foregroundStyle(Color(red: 0.32, green: 0.86, blue: 1.0))
                    Text("Time to Hydrate")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }

                Text(statusTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2)

                HStack(spacing: 8) {
                    if progress > 0.01 {
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(ringColor)
                    } else if let snap = model.snapshot, !snap.faceDetected && snap.absentSeconds >= 5.0 {
                        let left = max(0, Int((60.0 - snap.absentSeconds).rounded(.up)))
                        Text("Away • auto-drain in \(left)s")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.orange.opacity(0.9))
                    } else if let snap = model.snapshot {
                        Text(String(format: "Drink: %.0f%% • ⌘⌥⇧W", snap.drinkingProbability * 100))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.65))
                    } else {
                        Text("Emergency drain: ⌘⌥⇧W")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.55))
                    }

                    Spacer()

                    Button("Dismiss") {
                        onDismiss()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.16), in: Capsule())
                }
            }
            .frame(maxWidth: 235, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color(red: 0.04, green: 0.14, blue: 0.24).opacity(0.68))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                )
        )
        .shadow(color: Color.black.opacity(0.35), radius: 18, y: 8)
    }
}

final class CameraHUDPanelController {
    let viewModel = CameraHUDViewModel()
    private let panel: NSPanel

    init(session: AVCaptureSession, onDismiss: @escaping () -> Void) {
        let hudView = CameraHUDView(model: viewModel, session: session, onDismiss: onDismiss)
        let hosting = NSHostingView(rootView: hudView)
        hosting.frame = NSRect(x: 0, y: 0, width: 365, height: 106)

        let panel = NSPanel(
            contentRect: hosting.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView = hosting
        panel.isReleasedWhenClosed = false
        self.panel = panel
    }

    func show() {
        positionOnPrimaryScreen()
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
        viewModel.snapshot = nil
        viewModel.errorMessage = nil
    }

    private func positionOnPrimaryScreen() {
        guard let screen = NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        let size = panel.frame.size
        let x = frame.midX - size.width * 0.5
        let y = frame.maxY - size.height - 28
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
