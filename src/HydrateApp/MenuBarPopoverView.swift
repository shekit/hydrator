import HydrateAppCore
import SwiftUI

final class MenuBarViewModel: ObservableObject {
    @Published var settings: HydrationSettings
    @Published var state: HydrationSessionState = .idle
    @Published var secondsRemaining: Double = 1800
    @Published var hasScreenPermission: Bool = false
    @Published var cameraPermission: CameraPermissionState = .notDetermined
    @Published var displayCount: Int = 1

    init(settings: HydrationSettings) {
        self.settings = settings
    }

    var formattedCountdown: String {
        let total = max(0, Int(secondsRemaining.rounded(.up)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var isOverlayActive: Bool {
        state != .idle
    }
}

struct MenuBarPopoverView: View {
    @ObservedObject var model: MenuBarViewModel
    let onTriggerNow: () -> Void
    let onDemoFillDrain: () -> Void
    let onDrainNow: () -> Void
    let onTogglePause: () -> Void
    let onSelectInterval: (Int) -> Void
    let onToggleFloating: (Bool) -> Void
    let onToggleRefraction: (Bool) -> Void
    let onToggleFastCascade: (Bool) -> Void
    let onRequestScreenPermission: () -> Void
    let onRequestCameraPermission: () -> Void
    let onQuit: () -> Void

    private let intervals = [15, 30, 45, 60]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("HydrateMac", systemImage: "drop.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.cyan)
                Spacer()
                Text("\(model.settings.drinksCompletedToday) sips today")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.cyan.opacity(0.12), in: Capsule())
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.settings.timerPaused ? "Timer Paused" : "Next reminder")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(model.formattedCountdown)
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                }
                Spacer()
                Button(model.settings.timerPaused ? "Resume" : "Pause") {
                    onTogglePause()
                }
                .controlSize(.small)
            }
            .padding(10)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 8) {
                if model.isOverlayActive {
                    Button(action: onDrainNow) {
                        Label("Drain Now", systemImage: "arrow.down.to.line")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                } else {
                    Button(action: onTriggerNow) {
                        Label("Trigger Now", systemImage: "water.waves")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)

                    Button(action: onDemoFillDrain) {
                        Text("Demo")
                    }
                    .buttonStyle(.bordered)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Reminder Interval")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(intervals, id: \.self) { mins in
                        Button("\(mins)m") {
                            onSelectInterval(mins)
                        }
                        .buttonStyle(.bordered)
                        .tint(model.settings.intervalMinutes == mins ? .cyan : .secondary)
                        .controlSize(.small)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("Floating Windows", isOn: Binding(
                    get: { model.settings.floatingWindowsEnabled },
                    set: { onToggleFloating($0) }
                ))
                Toggle("Desktop Refraction", isOn: Binding(
                    get: { model.settings.refractionEnabled },
                    set: { onToggleRefraction($0) }
                ))
                Toggle("Fast Cascade Fill & Drain", isOn: Binding(
                    get: { model.settings.fastCascade },
                    set: { onToggleFastCascade($0) }
                ))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 12))

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Circle()
                        .fill(model.hasScreenPermission ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text("Screen Recording (Refraction & Floating)")
                        .font(.system(size: 11))
                    Spacer()
                    if !model.hasScreenPermission {
                        Button("Enable") { onRequestScreenPermission() }
                            .controlSize(.mini)
                    }
                }

                HStack {
                    Circle()
                        .fill(model.cameraPermission == .authorized ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text("Camera (Drink Detection)")
                        .font(.system(size: 11))
                    Spacer()
                    if model.cameraPermission != .authorized {
                        Button("Enable") { onRequestCameraPermission() }
                            .controlSize(.mini)
                    }
                }
            }

            Divider()

            HStack {
                Text("\(model.displayCount) display\(model.displayCount == 1 ? "" : "s") • Dismiss: ⌘⌥⇧W")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { onQuit() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
