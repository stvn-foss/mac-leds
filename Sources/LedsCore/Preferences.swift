import Foundation
import Observation

public enum MemoryTrigger: String, CaseIterable, Identifiable {
    case pressure, usage
    public var id: String { rawValue }
    public var title: String { self == .pressure ? "Memory pressure reaches Warning" : "Memory used exceeds threshold" }
}

/// User settings, persisted to UserDefaults on every change.
@MainActor
@Observable
public final class Preferences {
    private let defaults: UserDefaults

    public static let refreshIntervals: [Double] = [1, 5, 10, 30, 60]
    // Ranges the Settings sliders offer. Loading clamps stored values to
    // them, so a hand-edited plist (threshold 0, cooldown 0) cannot make
    // automation fire on every sample.
    public static let fanBoostRange: ClosedRange<Double> = 30...95
    public static let fanTriggerThresholdRange: ClosedRange<Double> = 50...100
    public static let autoMemoryThresholdRange: ClosedRange<Double> = 60...95
    public static let autoMemoryCooldowns: [Double] = [5, 15, 30, 60]
    public static let autoDiskThresholdRange: ClosedRange<Double> = 5...100
    /// Days; 0 cleans everything.
    public static let cleanupAgeDays: [Double] = [0, 3, 7, 14, 30]

    public var refreshInterval: Double { didSet { defaults.set(refreshInterval, forKey: "refreshInterval") } }
    /// Off by default: reading every sensor costs one IPC round trip each
    /// (dozens per sample), while the summary needs only a handful.
    public var monitorAllSensors: Bool { didSet { defaults.set(monitorAllSensors, forKey: "monitorAllSensors") } }
    public var temperatureUnit: TemperatureUnit { didSet { defaults.set(temperatureUnit.rawValue, forKey: "temperatureUnit") } }

    public var showCPU: Bool { didSet { defaults.set(showCPU, forKey: "showCPU") } }
    public var showMemory: Bool { didSet { defaults.set(showMemory, forKey: "showMemory") } }
    public var showDisk: Bool { didSet { defaults.set(showDisk, forKey: "showDisk") } }
    public var showNetwork: Bool { didSet { defaults.set(showNetwork, forKey: "showNetwork") } }
    public var showTemperature: Bool { didSet { defaults.set(showTemperature, forKey: "showTemperature") } }
    public var menuBarTemperature: TemperatureGroup { didSet { defaults.set(menuBarTemperature.rawValue, forKey: "menuBarTemperature") } }

    public var fanBoostPercent: Double { didSet { defaults.set(fanBoostPercent, forKey: "fanBoostPercent") } }

    public static let fanTriggerModes: [FanMode] = [.boost, .max]
    public var fanTriggerEnabled: Bool { didSet { defaults.set(fanTriggerEnabled, forKey: "fanTriggerEnabled") } }
    public var fanTriggerSensor: TemperatureGroup { didSet { defaults.set(fanTriggerSensor.rawValue, forKey: "fanTriggerSensor") } }
    /// Stored in °C whatever the display unit.
    public var fanTriggerThreshold: Double { didSet { defaults.set(fanTriggerThreshold, forKey: "fanTriggerThreshold") } }
    public var fanTriggerMode: FanMode { didSet { defaults.set(fanTriggerMode.rawValue, forKey: "fanTriggerMode") } }

    public var autoMemoryClean: Bool { didSet { defaults.set(autoMemoryClean, forKey: "autoMemoryClean") } }
    public var autoMemoryTrigger: MemoryTrigger { didSet { defaults.set(autoMemoryTrigger.rawValue, forKey: "autoMemoryTrigger") } }
    public var autoMemoryThreshold: Double { didSet { defaults.set(autoMemoryThreshold, forKey: "autoMemoryThreshold") } }
    public var autoMemoryCooldownMinutes: Double { didSet { defaults.set(autoMemoryCooldownMinutes, forKey: "autoMemoryCooldownMinutes") } }

    public var autoDiskClean: Bool { didSet { defaults.set(autoDiskClean, forKey: "autoDiskClean") } }
    public var autoDiskThresholdGB: Double { didSet { defaults.set(autoDiskThresholdGB, forKey: "autoDiskThresholdGB") } }
    public var autoDiskCategories: Set<CleanupCategory> {
        didSet { defaults.set(autoDiskCategories.map(\.rawValue), forKey: "autoDiskCategories") }
    }
    /// Days an item must go unmodified before manual or automatic cleanup
    /// removes it. Holds every category that supports an age.
    public var cleanupMinimumAgeDays: [CleanupCategory: Double] {
        didSet {
            defaults.set(Dictionary(uniqueKeysWithValues: cleanupMinimumAgeDays.map { ($0.key.rawValue, $0.value) }), forKey: "cleanupMinimumAgeDays")
        }
    }

    /// - Parameter defaults: the store; LedsChecks passes a scratch suite.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            "refreshInterval": 5.0,
            "monitorAllSensors": false,
            "temperatureUnit": TemperatureUnit.celsius.rawValue,
            "showCPU": true,
            "showMemory": true,
            "showDisk": false,
            "showNetwork": true,
            "showTemperature": true,
            "menuBarTemperature": TemperatureGroup.cpu.rawValue,
            "fanBoostPercent": 70.0,
            "fanTriggerEnabled": false,
            "fanTriggerSensor": TemperatureGroup.cpu.rawValue,
            "fanTriggerThreshold": 80.0,
            "fanTriggerMode": FanMode.boost.rawValue,
            "autoMemoryClean": false,
            "autoMemoryTrigger": MemoryTrigger.pressure.rawValue,
            "autoMemoryThreshold": 85.0,
            "autoMemoryCooldownMinutes": 15.0,
            "autoDiskClean": false,
            "autoDiskThresholdGB": 15.0,
            "autoDiskCategories": [CleanupCategory.userCaches.rawValue, CleanupCategory.logs.rawValue, CleanupCategory.temporary.rawValue],
            "cleanupMinimumAgeDays": Self.defaultCleanupAgeDays,
        ])
        // Snap values saved by older versions (2 s, 3 s) to the nearest option.
        refreshInterval = Self.nearest(defaults.double(forKey: "refreshInterval"), in: Self.refreshIntervals)
        monitorAllSensors = defaults.bool(forKey: "monitorAllSensors")
        temperatureUnit = defaults.string(forKey: "temperatureUnit").flatMap(TemperatureUnit.init(rawValue:)) ?? .celsius
        showCPU = defaults.bool(forKey: "showCPU")
        showMemory = defaults.bool(forKey: "showMemory")
        showDisk = defaults.bool(forKey: "showDisk")
        showNetwork = defaults.bool(forKey: "showNetwork")
        showTemperature = defaults.bool(forKey: "showTemperature")
        menuBarTemperature = defaults.string(forKey: "menuBarTemperature").flatMap(TemperatureGroup.init(rawValue:)) ?? .cpu
        fanBoostPercent = Self.clamp(defaults.double(forKey: "fanBoostPercent"), to: Self.fanBoostRange)
        fanTriggerEnabled = defaults.bool(forKey: "fanTriggerEnabled")
        fanTriggerSensor = defaults.string(forKey: "fanTriggerSensor").flatMap(TemperatureGroup.init(rawValue:)) ?? .cpu
        fanTriggerThreshold = Self.clamp(defaults.double(forKey: "fanTriggerThreshold"), to: Self.fanTriggerThresholdRange)
        let triggerMode = defaults.string(forKey: "fanTriggerMode").flatMap(FanMode.init(rawValue:)) ?? .boost
        fanTriggerMode = Self.fanTriggerModes.contains(triggerMode) ? triggerMode : .boost
        autoMemoryClean = defaults.bool(forKey: "autoMemoryClean")
        autoMemoryTrigger = defaults.string(forKey: "autoMemoryTrigger").flatMap(MemoryTrigger.init(rawValue:)) ?? .pressure
        autoMemoryThreshold = Self.clamp(defaults.double(forKey: "autoMemoryThreshold"), to: Self.autoMemoryThresholdRange)
        autoMemoryCooldownMinutes = Self.nearest(defaults.double(forKey: "autoMemoryCooldownMinutes"), in: Self.autoMemoryCooldowns)
        autoDiskClean = defaults.bool(forKey: "autoDiskClean")
        autoDiskThresholdGB = Self.clamp(defaults.double(forKey: "autoDiskThresholdGB"), to: Self.autoDiskThresholdRange)
        let raw = defaults.stringArray(forKey: "autoDiskCategories") ?? []
        autoDiskCategories = Set(raw.compactMap(CleanupCategory.init(rawValue:))).subtracting([.trash])
        // A category missing from the stored dictionary, or holding something
        // other than a finite number, keeps its default age.
        let ages = defaults.dictionary(forKey: "cleanupMinimumAgeDays") ?? [:]
        cleanupMinimumAgeDays = Self.defaultCleanupAgeDays.reduce(into: [:]) { result, entry in
            let stored = (ages[entry.key] as? NSNumber)?.doubleValue ?? entry.value
            guard let category = CleanupCategory(rawValue: entry.key) else { return }
            result[category] = Self.nearest(stored.isFinite ? stored : entry.value, in: Self.cleanupAgeDays)
        }
    }

    /// Each category's own age (3 days for temporary files, none elsewhere).
    static var defaultCleanupAgeDays: [String: Double] {
        Dictionary(uniqueKeysWithValues: CleanupCategory.allCases.filter(\.supportsMinimumAge).map { ($0.rawValue, $0.minimumAge / 86_400) })
    }

    /// Seconds; 0 for categories that take no age (Docker, Trash).
    public func minimumAge(for category: CleanupCategory) -> TimeInterval {
        (cleanupMinimumAgeDays[category] ?? 0) * 86_400
    }

    /// Nearest option; ties keep the earlier (smaller) one. NaN maps to the first.
    static func nearest(_ value: Double, in options: [Double]) -> Double {
        options.dropFirst().reduce(options[0]) { abs($1 - value) < abs($0 - value) ? $1 : $0 }
    }

    static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isNaN ? range.lowerBound : min(max(value, range.lowerBound), range.upperBound)
    }

    public var anyMenuBarMetric: Bool { showCPU || showMemory || showDisk || showNetwork || showTemperature }
}
