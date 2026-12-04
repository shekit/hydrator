import AppKit
import HydrateAppCore
import SwiftUI

struct SettingsWindowView: View {
    @ObservedObject var model: MenuBarViewModel
    let onSelectInterval: (Int) -> Void
    let onToggleFloating: (Bool) -> Void
    let onToggleRefraction: (Bool) -> Void
    let onToggleFastCascade: (Bool) -> Void
    let onToggleLaunchAtLogin: (Bool) -> Void
    let onToggleSound: (Bool) -> Void
    let onToggleActiveHours: (Bool) -> Void
    let onChangeActiveHours: (Int, Int) -> Void
    let onRequestScreenPermission: () -> Void
    let onRequestCameraPermission: () -> Void
    let onRelaunchApp: () -> Void
    let onClearLog: () -> Void

    private let intervals = [15, 30, 45, 60]

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    var body: some View {
        TabView {
            settingsTab
                .tabItem {
                    Label("Settings", systemImage: "gearshape")
                }

            waterLogTab
                .tabItem {
                    Label("Water Log", systemImage: "drop.fill")
                }
        }
        .frame(width: 440, height: 485)
    }

    private func dateFromMinutes(_ minutes: Int) -> Date {
        let cal = Calendar.current
        let h = (minutes / 60) % 24
        let m = minutes % 60
        return cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
    }

    private func minutesFromDate(_ date: Date) -> Int {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    }

    private var settingsTab: some View {
        Form {
            Section("Reminder") {
                HStack {
                    Text("Interval")
                    Spacer()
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
                Toggle("Active Hours Only", isOn: Binding(
                    get: { model.settings.activeHoursEnabled },
                    set: { onToggleActiveHours($0) }
                ))
                if model.settings.activeHoursEnabled {
                    HStack(spacing: 12) {
                        DatePicker(
                            "From",
                            selection: Binding(
                                get: { dateFromMinutes(model.settings.activeStartMinutes) },
                                set: { onChangeActiveHours(minutesFromDate($0), model.settings.activeEndMinutes) }
                            ),
                            displayedComponents: .hourAndMinute
                        )
                        DatePicker(
                            "To",
                            selection: Binding(
                                get: { dateFromMinutes(model.settings.activeEndMinutes) },
                                set: { onChangeActiveHours(model.settings.activeStartMinutes, minutesFromDate($0)) }
                            ),
                            displayedComponents: .hourAndMinute
                        )
                    }
                }
                Toggle("Launch on Startup", isOn: Binding(
                    get: { model.settings.launchAtLogin },
                    set: { onToggleLaunchAtLogin($0) }
                ))
            }

            Section("Water & Visuals") {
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
                Toggle("Sound Effects", isOn: Binding(
                    get: { model.settings.soundEnabled },
                    set: { onToggleSound($0) }
                ))
            }

            Section("Permissions") {
                HStack {
                    Circle()
                        .fill(model.hasScreenPermission ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text("Screen Recording (Refraction & Floating)")
                    Spacer()
                    if model.hasScreenPermission {
                        Text("Enabled")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Enable") { onRequestScreenPermission() }
                            .controlSize(.small)
                        Button("Relaunch") { onRelaunchApp() }
                            .controlSize(.small)
                    }
                }

                HStack {
                    Circle()
                        .fill(model.cameraPermission == .authorized ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text("Camera (MobileCLIP2 Drink Detection)")
                    Spacer()
                    if model.cameraPermission == .authorized {
                        Text("Enabled")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Enable") { onRequestCameraPermission() }
                            .controlSize(.small)
                    }
                }
            }

            Section {
                HStack {
                    Text("Connected displays: \(model.displayCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Emergency dismiss: ⌘⌥⇧W")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var waterLogTab: some View {
        let summaries = model.settings.dailySummaries()
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                statBox(title: "Today", value: "\(model.settings.drinksCompletedToday)")
                statBox(title: "Total Logged", value: "\(model.settings.drinkLog.count)")
                statBox(
                    title: "Last Sip",
                    value: model.settings.drinkLog.max().map { Self.timeFormatter.string(from: $0) } ?? "—"
                )
            }
            .padding(14)

            Divider()

            if summaries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "drop")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("No water logged yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Confirmed sips will appear here grouped by day.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(summaries) { day in
                        Section {
                            ForEach(Array(day.timestamps.enumerated()), id: \.offset) { idx, ts in
                                HStack {
                                    Image(systemName: "drop.fill")
                                        .foregroundStyle(.cyan)
                                        .font(.caption)
                                    Text("Sip #\(day.count - idx)")
                                        .font(.system(size: 12, weight: .medium))
                                    Spacer()
                                    Text(Self.timeFormatter.string(from: ts))
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } header: {
                            HStack {
                                Text(dayTitle(for: day))
                                Spacer()
                                Text("\(day.count) sip\(day.count == 1 ? "" : "s")")
                                    .foregroundStyle(.cyan)
                            }
                        }
                    }
                }
            }

            Divider()

            HStack {
                Text("100% local on-device log")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !model.settings.drinkLog.isEmpty {
                    Button("Clear Log") { onClearLog() }
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func statBox(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private func dayTitle(for day: DailyDrinkSummary) -> String {
        if Calendar.current.isDateInToday(day.date) { return "Today" }
        if Calendar.current.isDateInYesterday(day.date) { return "Yesterday" }
        return Self.dayFormatter.string(from: day.date)
    }
}

final class SettingsWindowController {
    private var window: NSWindow?
    private let makeView: () -> SettingsWindowView

    init(makeView: @escaping () -> SettingsWindowView) {
        self.makeView = makeView
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: makeView())
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: 485),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            win.title = "Hydrator Settings"
            win.contentViewController = hosting
            win.isReleasedWhenClosed = false
            win.center()
            self.window = win
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
