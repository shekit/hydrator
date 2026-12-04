import Foundation
import HydrateCore

public struct DailyDrinkSummary: Equatable, Identifiable, Sendable {
    public let id: String
    public let dayKey: String
    public let date: Date
    public let timestamps: [Date]

    public var count: Int { timestamps.count }
}

public struct HydrationSettings: Codable, Equatable, Sendable {
    public var intervalMinutes: Int
    public var floatingWindowsEnabled: Bool
    public var refractionEnabled: Bool
    public var fastCascade: Bool
    public var launchAtLogin: Bool
    public var soundEnabled: Bool
    public var activeHoursEnabled: Bool
    public var activeStartMinutes: Int
    public var activeEndMinutes: Int
    public var drinkDurationSeconds: Double
    public var timerPaused: Bool
    public var drinksCompletedToday: Int
    public var lastDrinkDayKey: String
    public var drinkLog: [Date]

    public init(
        intervalMinutes: Int = 30,
        floatingWindowsEnabled: Bool = true,
        refractionEnabled: Bool = true,
        fastCascade: Bool = true,
        launchAtLogin: Bool = true,
        soundEnabled: Bool = true,
        activeHoursEnabled: Bool = true,
        activeStartMinutes: Int = 9 * 60,
        activeEndMinutes: Int = 22 * 60,
        drinkDurationSeconds: Double = 1.2,
        timerPaused: Bool = false,
        drinksCompletedToday: Int = 0,
        lastDrinkDayKey: String = HydrationSettings.dayKey(for: Date()),
        drinkLog: [Date] = []
    ) {
        self.intervalMinutes = max(1, intervalMinutes)
        self.floatingWindowsEnabled = floatingWindowsEnabled
        self.refractionEnabled = refractionEnabled
        self.fastCascade = fastCascade
        self.launchAtLogin = launchAtLogin
        self.soundEnabled = soundEnabled
        self.activeHoursEnabled = activeHoursEnabled
        self.activeStartMinutes = ((activeStartMinutes % 1440) + 1440) % 1440
        self.activeEndMinutes = ((activeEndMinutes % 1440) + 1440) % 1440
        self.drinkDurationSeconds = min(max(drinkDurationSeconds, 0.8), 4.0)
        self.timerPaused = timerPaused
        self.drinksCompletedToday = max(0, drinksCompletedToday)
        self.lastDrinkDayKey = lastDrinkDayKey
        self.drinkLog = drinkLog
    }

    enum CodingKeys: String, CodingKey {
        case intervalMinutes, floatingWindowsEnabled, refractionEnabled, fastCascade, launchAtLogin, soundEnabled
        case activeHoursEnabled, activeStartMinutes, activeEndMinutes
        case drinkDurationSeconds, timerPaused, drinksCompletedToday, lastDrinkDayKey, drinkLog
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        intervalMinutes = max(1, try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? 30)
        floatingWindowsEnabled = try c.decodeIfPresent(Bool.self, forKey: .floatingWindowsEnabled) ?? true
        refractionEnabled = try c.decodeIfPresent(Bool.self, forKey: .refractionEnabled) ?? true
        fastCascade = try c.decodeIfPresent(Bool.self, forKey: .fastCascade) ?? true
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? true
        soundEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundEnabled) ?? true
        activeHoursEnabled = try c.decodeIfPresent(Bool.self, forKey: .activeHoursEnabled) ?? true
        let rawStart = try c.decodeIfPresent(Int.self, forKey: .activeStartMinutes) ?? (9 * 60)
        let rawEnd = try c.decodeIfPresent(Int.self, forKey: .activeEndMinutes) ?? (22 * 60)
        activeStartMinutes = ((rawStart % 1440) + 1440) % 1440
        activeEndMinutes = ((rawEnd % 1440) + 1440) % 1440
        drinkDurationSeconds = min(max(try c.decodeIfPresent(Double.self, forKey: .drinkDurationSeconds) ?? 1.2, 0.8), 4.0)
        timerPaused = try c.decodeIfPresent(Bool.self, forKey: .timerPaused) ?? false
        drinksCompletedToday = max(0, try c.decodeIfPresent(Int.self, forKey: .drinksCompletedToday) ?? 0)
        lastDrinkDayKey = try c.decodeIfPresent(String.self, forKey: .lastDrinkDayKey) ?? HydrationSettings.dayKey(for: Date())
        drinkLog = try c.decodeIfPresent([Date].self, forKey: .drinkLog) ?? []
    }

    public func isWithinActiveHours(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard activeHoursEnabled else { return true }
        if activeStartMinutes == activeEndMinutes { return true }
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let current = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        if activeStartMinutes < activeEndMinutes {
            return current >= activeStartMinutes && current < activeEndMinutes
        } else {
            // Supports overnight schedules (e.g. 21:00 -> 03:00)
            return current >= activeStartMinutes || current < activeEndMinutes
        }
    }

    public mutating func recordDrink(at date: Date = Date()) {
        let today = Self.dayKey(for: date)
        if lastDrinkDayKey != today {
            drinksCompletedToday = 0
            lastDrinkDayKey = today
        }
        drinksCompletedToday += 1
        drinkLog.append(date)
        if drinkLog.count > 500 {
            drinkLog.removeFirst(drinkLog.count - 500)
        }
    }

    public func dailySummaries() -> [DailyDrinkSummary] {
        let grouped = Dictionary(grouping: drinkLog) { Self.dayKey(for: $0) }
        return grouped.compactMap { key, dates -> DailyDrinkSummary? in
            let sorted = dates.sorted(by: >)
            guard let first = sorted.first else { return nil }
            return DailyDrinkSummary(id: key, dayKey: key, date: first, timestamps: sorted)
        }
        .sorted { $0.dayKey > $1.dayKey }
    }

    public var cascadeConfig: CascadeConfig {
        if fastCascade {
            return CascadeConfig(
                baseFillDuration: 2.0,
                extraFillPerScreen: 0.65,
                maxFillDuration: 3.6,
                baseDrainDuration: 1.2,
                extraDrainPerScreen: 0.35,
                maxDrainDuration: 2.0,
                overlapFraction: 0.28
            )
        } else {
            return CascadeConfig(
                baseFillDuration: 3.2,
                extraFillPerScreen: 0.9,
                maxFillDuration: 5.2,
                baseDrainDuration: 1.8,
                extraDrainPerScreen: 0.45,
                maxDrainDuration: 3.0,
                overlapFraction: 0.24
            )
        }
    }

    public static func dayKey(for date: Date) -> String {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }
}

public final class HydrationSettingsStore {
    public let fileURL: URL

    public init(directoryURL: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let baseDir: URL
        if let explicit = directoryURL {
            baseDir = explicit
        } else if let envDir = environment["HYDRATE_DATA_DIR"], !envDir.trimmingCharacters(in: .whitespaces).isEmpty {
            baseDir = URL(fileURLWithPath: envDir, isDirectory: true)
        } else if Bundle.main.bundleURL.pathExtension == "app" {
            // Packaged .app stores settings in Application Support so macOS never prompts for Documents access
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            baseDir = appSupport.appendingPathComponent("Hydrator", isDirectory: true)
        } else {
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            baseDir = cwd.appendingPathComponent("data", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent("settings.json")
    }

    public func load(now: Date = Date()) -> HydrationSettings {
        guard
            let data = try? Data(contentsOf: fileURL),
            var decoded = try? makeDecoder().decode(HydrationSettings.self, from: data)
        else {
            return HydrationSettings(lastDrinkDayKey: HydrationSettings.dayKey(for: now))
        }
        let today = HydrationSettings.dayKey(for: now)
        if decoded.lastDrinkDayKey != today {
            decoded.drinksCompletedToday = 0
            decoded.lastDrinkDayKey = today
        }
        return decoded
    }

    public func save(_ settings: HydrationSettings) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(settings)
        try data.write(to: fileURL, options: .atomic)
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
