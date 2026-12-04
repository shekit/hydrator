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
    @Published var isConfirmed: Bool = false
    @Published var confirmProgress: Double = 0.0
}

private struct BubbleSeed {
    let angle: Double
    let speed: Double
    let radius: Double
    let lift: Double
    let delay: Double
}

private struct ConfirmationBubbleBurst: View {
    let progress: Double
    let baseRadius: CGFloat

    private static let seeds: [BubbleSeed] = (0..<34).map { i in
        let baseAngle = (Double(i) / 34.0) * Double.pi * 2.0
        let jitter = sin(Double(i) * 12.9898) * 0.14
        let speed = 78.0 + abs(sin(Double(i) * 4.31)) * 98.0
        let radius = 3.5 + abs(cos(Double(i) * 7.13)) * 8.5
        let lift = 18.0 + abs(sin(Double(i) * 2.71)) * 42.0
        let delay = Double(i % 5) * 0.03
        return BubbleSeed(angle: baseAngle + jitter, speed: speed, radius: radius, lift: lift, delay: delay)
    }

    var body: some View {
        Canvas { ctx, size in
            guard progress > 0.001 else { return }
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let eased = 1.0 - pow(1.0 - min(max(progress, 0.0), 1.0), 2.4)

            // Crisp expanding ring ripple right off the circle edge
            let ringAlpha = max(0.0, (1.0 - progress) * 0.85)
            let ringR1 = baseRadius + CGFloat(eased) * 125.0
            let ringRect1 = CGRect(x: center.x - ringR1, y: center.y - ringR1, width: ringR1 * 2, height: ringR1 * 2)
            ctx.stroke(
                Path(ellipseIn: ringRect1),
                with: .color(Color(red: 0.30, green: 0.96, blue: 0.72).opacity(ringAlpha)),
                lineWidth: max(1.0, CGFloat(1.0 - progress) * 6.5)
            )

            let ringR2 = baseRadius + CGFloat(eased) * 78.0
            let ringRect2 = CGRect(x: center.x - ringR2, y: center.y - ringR2, width: ringR2 * 2, height: ringR2 * 2)
            ctx.stroke(
                Path(ellipseIn: ringRect2),
                with: .color(Color.white.opacity(ringAlpha * 0.72)),
                lineWidth: max(0.8, CGFloat(1.0 - progress) * 3.5)
            )

            // Radial translucent bubbles emanating from the circle circumference
            for b in Self.seeds {
                let t = max(0.0, min(1.0, (progress - b.delay) / max(0.2, 1.0 - b.delay)))
                guard t > 0.0 else { continue }
                let move = 1.0 - pow(1.0 - t, 2.2)
                let dist = Double(baseRadius) + move * b.speed
                let x = center.x + CGFloat(cos(b.angle) * dist)
                let y = center.y + CGFloat(sin(b.angle) * dist - move * b.lift)
                let r = CGFloat(b.radius * (0.65 + 0.5 * sin(t * Double.pi)))
                let alpha = (1.0 - pow(t, 1.6)) * 0.92

                let bubbleRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                ctx.fill(
                    Path(ellipseIn: bubbleRect),
                    with: .color(Color(red: 0.45, green: 0.98, blue: 0.80).opacity(alpha * 0.28))
                )
                ctx.stroke(
                    Path(ellipseIn: bubbleRect),
                    with: .color(Color.white.opacity(alpha * 0.85)),
                    lineWidth: 1.3
                )
                let glintR = max(1.2, r * 0.28)
                let glintRect = CGRect(
                    x: x - r * 0.42 - glintR * 0.5,
                    y: y - r * 0.42 - glintR * 0.5,
                    width: glintR * 2,
                    height: glintR * 2
                )
                ctx.fill(Path(ellipseIn: glintRect), with: .color(Color.white.opacity(alpha)))
            }
        }
        .allowsHitTesting(false)
    }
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
            return Color(red: 0.16, green: 0.88, blue: 0.48).opacity(0.65)
        }
        if isSipping {
            return Color(red: 0.18, green: 0.86, blue: 1.0).opacity(0.45)
        }
        return Color.black.opacity(0.35)
    }

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                ConfirmationBubbleBurst(progress: model.confirmProgress, baseRadius: 140)
                    .frame(width: 560, height: 560)

                ZStack {
                    if model.errorMessage == nil {
                        CameraPreviewRepresentable(session: session)
                            .frame(width: 256, height: 256)
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Color.black.opacity(0.45))
                            .frame(width: 256, height: 256)
                            .overlay(
                                Image(systemName: "video.slash.fill")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.white.opacity(0.85))
                            )
                    }

                    if model.isConfirmed {
                        Circle()
                            .fill(Color(red: 0.12, green: 0.78, blue: 0.42).opacity(0.32))
                            .frame(width: 256, height: 256)
                            .overlay(
                                Image(systemName: "checkmark")
                                    .font(.system(size: 72, weight: .bold))
                                    .foregroundStyle(.white)
                                    .shadow(color: Color.black.opacity(0.35), radius: 10)
                            )
                            .transition(.scale.combined(with: .opacity))
                    }

                    Circle()
                        .stroke(Color.white.opacity(0.24), lineWidth: 11)
                        .frame(width: 278, height: 278)

                    Circle()
                        .trim(from: 0, to: CGFloat(min(max(progress, 0.0), 1.0)))
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 11.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 278, height: 278)
                        .animation(.easeOut(duration: 0.12), value: progress)
                }
                .shadow(color: haloColor, radius: model.isConfirmed ? 40 : 24)
                .scaleEffect(model.isConfirmed ? 1.04 : 1.0)
                .animation(.spring(response: 0.3, dampingFraction: 0.65), value: model.isConfirmed)
            }
            .frame(width: 560, height: 340)

            // Minimal cue below circle: drink cup icon while waiting, large minimal percentage while sipping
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
                    Color.clear.frame(height: 52)
                } else if isSipping {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 48, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .shadow(color: Color.black.opacity(0.45), radius: 10, y: 2)
                } else if let snap = model.snapshot, !snap.faceDetected && snap.absentSeconds >= 5.0 {
                    let left = max(0, Int((60.0 - snap.absentSeconds).rounded(.up)))
                    Text("\(left)s")
                        .font(.system(size: 22, weight: .light, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                        .shadow(color: Color.black.opacity(0.4), radius: 6)
                } else {
                    Image(systemName: "cup.and.saucer.fill")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(.white.opacity(0.92))
                        .shadow(color: Color.black.opacity(0.4), radius: 10, y: 2)
                }
            }
            .frame(height: 56)
        }
        .frame(width: 560, height: 430)
        .opacity(model.isConfirmed ? max(0.0, 1.0 - max(0.0, (model.confirmProgress - 0.72) / 0.28)) : 1.0)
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
        let hudView = CenterCameraHUDView(model: viewModel, session: session)
        let centerHost = NSHostingView(rootView: hudView)
        centerHost.frame = NSRect(x: 0, y: 0, width: 560, height: 430)

        let cPanel = NSPanel(
            contentRect: centerHost.frame,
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
        dPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 2)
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

        let cSize = centerPanel.frame.size
        centerPanel.setFrameOrigin(NSPoint(
            x: frame.midX - cSize.width * 0.5,
            y: frame.midY - cSize.height * 0.5 - 12
        ))

        let dSize = dismissPanel.frame.size
        dismissPanel.setFrameOrigin(NSPoint(
            x: frame.midX - dSize.width * 0.5,
            y: frame.minY + 26
        ))
    }
}
