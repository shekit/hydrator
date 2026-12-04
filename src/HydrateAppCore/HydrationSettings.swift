import Foundation
import HydrateCore

public struct HydrationSettings: Codable, Equatable, Sendable {
    public var intervalMinutes: Int
    public var floatingWindowsEnabled: Bool
    public var refractionEnabled: Bool
    public var fastCascade: Bool
    public var drinkDurationSeconds: Double
    public var timerPaused: Bool
    public var drinksCompletedToday: Int
    public var lastDrinkDayKey: String

    public init(
        intervalMinutes: Int = 30,
        floatingWindowsEnabled: Bool = true,
        refractionEnabled: Bool = true,
        fastCascade: Bool = true,
        drinkDurationSeconds: Double = 1.5,
        timerPaused: Bool = false,
        drinksCompletedToday: Int = 0,
        lastDrinkDayKey: String = HydrationSettings.dayKey(for: Date())
    ) {
        self.intervalMinutes = max(1, intervalMinutes)
        self.floatingWindowsEnabled = floatingWindowsEnabled
        self.refractionEnabled = refractionEnabled
        self.fastCascade = fastCascade
        self.drinkDurationSeconds = min(max(drinkDurationSeconds, 0.8), 4.0)
        self.timerPaused = timerPaused
        self.drinksCompletedToday = max(0, drinksCompletedToday)
        self.lastDrinkDayKey = lastDrinkDayKey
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
        } else {
            // Keep runtime data inside the project folder (`data/`) when launched from a project tree
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            let repoDataDir = Self.findProjectDataDirectory(startingAt: Bundle.main.bundleURL)
                ?? Self.findProjectDataDirectory(startingAt: cwd)
            baseDir = repoDataDir ?? cwd.appendingPathComponent("data", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent("settings.json")
    }

    private static func findProjectDataDirectory(startingAt url: URL) -> URL? {
        var current = url.standardizedFileURL
        for _ in 0..<6 {
            let pkg = current.appendingPathComponent("Package.swift")
            if FileManager.default.fileExists(atPath: pkg.path) {
                return current.appendingPathComponent("data", isDirectory: true)
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    public func load(now: Date = Date()) -> HydrationSettings {
        guard
            let data = try? Data(contentsOf: fileURL),
            var decoded = try? JSONDecoder().decode(HydrationSettings.self, from: data)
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
        let data = try encoder.encode(settings)
        try data.write(to: fileURL, options: .atomic)
    }
}
