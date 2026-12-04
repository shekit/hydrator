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
    let wobblePhase: Double
}

private struct ConfirmationBubbleBurst: View {
    let progress: Double
    let baseRadius: CGFloat

    private static let seeds: [BubbleSeed] = (0..<68).map { i in
        let baseAngle = (Double(i) / 68.0) * Double.pi * 2.0
        let jitter = sin(Double(i) * 12.9898) * 0.16
        let tier = Double(i % 3)
        let speed = 170.0 + tier * 175.0 + abs(sin(Double(i) * 4.31)) * 195.0
        let radius = 4.0 + abs(cos(Double(i) * 7.13)) * 12.5
        let lift = 28.0 + abs(sin(Double(i) * 2.71)) * 90.0
        let delay = Double(i % 6) * 0.032
        let wobblePhase = Double(i) * 1.7
        return BubbleSeed(
            angle: baseAngle + jitter,
            speed: speed,
            radius: radius,
            lift: lift,
            delay: delay,
            wobblePhase: wobblePhase
        )
    }

    var body: some View {
        Canvas { ctx, size in
            guard progress > 0.001 else { return }
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let maxSpan = hypot(size.width * 0.5, size.height * 0.5) + 60.0
            let p = min(max(progress, 0.0), 1.0)
            let eased1 = 1.0 - pow(1.0 - p, 2.0)
            let eased2 = 1.0 - pow(1.0 - max(0.0, (p - 0.09) / 0.91), 2.1)
            let eased3 = 1.0 - pow(1.0 - max(0.0, (p - 0.19) / 0.81), 2.2)

            // Three bold full-screen concentric ripple rings synced with the GPU water shockwave
            let ringFade1 = max(0.0, 1.0 - pow(p, 1.35))
            let r1 = baseRadius + CGFloat(eased1) * (maxSpan - baseRadius)
            let rect1 = CGRect(x: center.x - r1, y: center.y - r1, width: r1 * 2, height: r1 * 2)
            ctx.stroke(
                Path(ellipseIn: rect1),
                with: .color(Color(red: 0.32, green: 0.98, blue: 0.78).opacity(ringFade1 * 0.88)),
                lineWidth: max(2.0, CGFloat(ringFade1) * 14.0)
            )
            ctx.stroke(
                Path(ellipseIn: rect1),
                with: .color(Color.white.opacity(ringFade1 * 0.85)),
                lineWidth: max(1.0, CGFloat(ringFade1) * 4.5)
            )

            if p > 0.09 {
                let ringFade2 = max(0.0, 1.0 - pow((p - 0.09) / 0.91, 1.35))
                let r2 = baseRadius + CGFloat(eased2) * (maxSpan * 0.88 - baseRadius)
                let rect2 = CGRect(x: center.x - r2, y: center.y - r2, width: r2 * 2, height: r2 * 2)
                ctx.stroke(
                    Path(ellipseIn: rect2),
                    with: .color(Color(red: 0.55, green: 0.96, blue: 1.0).opacity(ringFade2 * 0.72)),
                    lineWidth: max(1.5, CGFloat(ringFade2) * 9.0)
                )
            }

            if p > 0.19 {
                let ringFade3 = max(0.0, 1.0 - pow((p - 0.19) / 0.81, 1.4))
                let r3 = baseRadius + CGFloat(eased3) * (maxSpan * 0.72 - baseRadius)
                let rect3 = CGRect(x: center.x - r3, y: center.y - r3, width: r3 * 2, height: r3 * 2)
                ctx.stroke(
                    Path(ellipseIn: rect3),
                    with: .color(Color.white.opacity(ringFade3 * 0.55)),
                    lineWidth: max(1.0, CGFloat(ringFade3) * 5.0)
                )
            }

            // Full-screen unclipped translucent bubbles bursting out from the circle perimeter
            for b in Self.seeds {
                let t = max(0.0, min(1.0, (p - b.delay) / max(0.2, 1.0 - b.delay)))
                guard t > 0.0 else { continue }
                let move = 1.0 - pow(1.0 - t, 1.95)
                let dist = Double(baseRadius) + move * b.speed
                let wobble = sin(t * 7.5 + b.wobblePhase) * 10.0 * t
                let x = center.x + CGFloat(cos(b.angle) * dist + wobble)
                let y = center.y + CGFloat(sin(b.angle) * dist - move * b.lift)
                let r = CGFloat(b.radius * (0.65 + 0.55 * sin(t * Double.pi)))
                let alpha = (1.0 - pow(t, 1.8)) * 0.95

                let bubbleRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                ctx.fill(
                    Path(ellipseIn: bubbleRect),
                    with: .color(Color(red: 0.45, green: 0.98, blue: 0.82).opacity(alpha * 0.28))
                )
                ctx.stroke(
                    Path(ellipseIn: bubbleRect),
                    with: .color(Color.white.opacity(alpha * 0.90)),
                    lineWidth: 1.5
                )
                let glintR = max(1.4, r * 0.28)
                let glintRect = CGRect(
                    x: x - r * 0.40 - glintR * 0.5,
                    y: y - r * 0.40 - glintR * 0.5,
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
            // Full-screen unclipped bubble & ring explosion layer
            ConfirmationBubbleBurst(progress: model.confirmProgress, baseRadius: 168)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Centered camera circle (+20%: 308pt circle, 334pt ring) + minimal cue below
            VStack(spacing: 20) {
                ZStack {
                    if model.errorMessage == nil {
                        CameraPreviewRepresentable(session: session)
                            .frame(width: 308, height: 308)
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Color.black.opacity(0.45))
                            .frame(width: 308, height: 308)
                            .overlay(
                                Image(systemName: "video.slash.fill")
                                    .font(.system(size: 56))
                                    .foregroundStyle(.white.opacity(0.85))
                            )
                    }

                    if model.isConfirmed {
                        Circle()
                            .fill(Color(red: 0.12, green: 0.78, blue: 0.42).opacity(0.32))
                            .frame(width: 308, height: 308)
                            .overlay(
                                Image(systemName: "checkmark")
                                    .font(.system(size: 86, weight: .bold))
                                    .foregroundStyle(.white)
                                    .shadow(color: Color.black.opacity(0.35), radius: 10)
                            )
                            .transition(.scale.combined(with: .opacity))
                    }

                    Circle()
                        .stroke(Color.white.opacity(0.24), lineWidth: 12.5)
                        .frame(width: 334, height: 334)

                    Circle()
                        .trim(from: 0, to: CGFloat(min(max(progress, 0.0), 1.0)))
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 13.0, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 334, height: 334)
                        .animation(.easeOut(duration: 0.12), value: progress)
                }
                .shadow(color: haloColor, radius: model.isConfirmed ? 48 : 28)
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
                        Color.clear.frame(height: 60)
                    } else if isSipping {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 54, weight: .light, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .shadow(color: Color.black.opacity(0.45), radius: 10, y: 2)
                    } else if let snap = model.snapshot, !snap.faceDetected && snap.absentSeconds >= 5.0 {
                        let left = max(0, Int((60.0 - snap.absentSeconds).rounded(.up)))
                        Text("\(left)s")
                            .font(.system(size: 24, weight: .light, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.75))
                            .shadow(color: Color.black.opacity(0.4), radius: 6)
                    } else {
                        Image(systemName: "cup.and.saucer.fill")
                            .font(.system(size: 42, weight: .light))
                            .foregroundStyle(.white.opacity(0.92))
                            .shadow(color: Color.black.opacity(0.4), radius: 10, y: 2)
                    }
                }
                .frame(height: 62)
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
