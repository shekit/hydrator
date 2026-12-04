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
    let onDrainNow: () -> Void
    let onTogglePause: () -> Void
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    private var countdownSubtitle: String {
        if model.settings.timerPaused { return "Timer Paused" }
        if !model.settings.isWithinActiveHours() { return "Outside active hours" }
        return "Next reminder"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Hydrator", systemImage: "drop.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.cyan)
                Spacer()
                Text("\(model.settings.drinksCompletedToday) sips today")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.cyan.opacity(0.14), in: Capsule())
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(countdownSubtitle)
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
            }

            Divider()

            HStack {
                Button(action: onOpenSettings) {
                    Label("Settings & Log…", systemImage: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)

                Spacer()

                Button("Quit") { onQuit() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 268)
    }
}
