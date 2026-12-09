import Foundation
import Observation
import LedsCore

enum TemperatureUnit: String, CaseIterable, Identifiable {
    case celsius, fahrenheit
    var id: String { rawValue }
    var symbol: String { self == .celsius ? "°C" : "°F" }
}

enum MemoryTrigger: String, CaseIterable, Identifiable {
    case pressure, usage
    var id: String { rawValue }
    var title: String { self == .pressure ? "Memory pressure reaches Warning" : "Memory used exceeds threshold" }
}

/// User settings, persisted to UserDefaults on every change.
@MainActor
@Observable
final class Preferences {
    private let defaults = UserDefaults.standard

    static let refreshIntervals: [Double] = [1, 5, 10, 30, 60]

    var refreshInterval: Double { didSet { defaults.set(refreshInterval, forKey: "refreshInterval") } }
    /// Off by default: reading every sensor costs one IPC round trip each
    /// (dozens per sample), while the summary needs only a handful.
    var monitorAllSensors: Bool { didSet { defaults.set(monitorAllSensors, forKey: "monitorAllSensors") } }
    var temperatureUnit: TemperatureUnit { didSet { defaults.set(temperatureUnit.rawValue, forKey: "temperatureUnit") } }

    var showCPU: Bool { didSet { defaults.set(showCPU, forKey: "showCPU") } }
    var showMemory: Bool { didSet { defaults.set(showMemory, forKey: "showMemory") } }
    var showDisk: Bool { didSet { defaults.set(showDisk, forKey: "showDisk") } }
    var showNetwork: Bool { didSet { defaults.set(showNetwork, forKey: "showNetwork") } }
    var showTemperature: Bool { didSet { defaults.set(showTemperature, forKey: "showTemperature") } }
    var menuBarTemperature: TemperatureGroup { didSet { defaults.set(menuBarTemperature.rawValue, forKey: "menuBarTemperature") } }

    var fanBoostPercent: Double { didSet { defaults.set(fanBoostPercent, forKey: "fanBoostPercent") } }

    static let fanTriggerModes: [FanMode] = [.boost, .max]
    var fanTriggerEnabled: Bool { didSet { defaults.set(fanTriggerEnabled, forKey: "fanTriggerEnabled") } }
    var fanTriggerSensor: TemperatureGroup { didSet { defaults.set(fanTriggerSensor.rawValue, forKey: "fanTriggerSensor") } }
    /// Stored in °C whatever the display unit.
    var fanTriggerThreshold: Double { didSet { defaults.set(fanTriggerThreshold, forKey: "fanTriggerThreshold") } }
    var fanTriggerMode: FanMode { didSet { defaults.set(fanTriggerMode.rawValue, forKey: "fanTriggerMode") } }

    var autoMemoryClean: Bool { didSet { defaults.set(autoMemoryClean, forKey: "autoMemoryClean") } }
    var autoMemoryTrigger: MemoryTrigger { didSet { defaults.set(autoMemoryTrigger.rawValue, forKey: "autoMemoryTrigger") } }
    var autoMemoryThreshold: Double { didSet { defaults.set(autoMemoryThreshold, forKey: "autoMemoryThreshold") } }
    var autoMemoryCooldownMinutes: Double { didSet { defaults.set(autoMemoryCooldownMinutes, forKey: "autoMemoryCooldownMinutes") } }

    var autoDiskClean: Bool { didSet { defaults.set(autoDiskClean, forKey: "autoDiskClean") } }
    var autoDiskThresholdGB: Double { didSet { defaults.set(autoDiskThresholdGB, forKey: "autoDiskThresholdGB") } }
    var autoDiskCategories: Set<CleanupCategory> {
        didSet { defaults.set(autoDiskCategories.map(\.rawValue), forKey: "autoDiskCategories") }
    }

    init() {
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
        ])
        // Snap values saved by older versions (2 s, 3 s) to the nearest option.
        let savedInterval = defaults.double(forKey: "refreshInterval")
        refreshInterval = Self.refreshIntervals.min { abs($0 - savedInterval) < abs($1 - savedInterval) } ?? 5
        monitorAllSensors = defaults.bool(forKey: "monitorAllSensors")
        temperatureUnit = TemperatureUnit(rawValue: defaults.string(forKey: "temperatureUnit") ?? "") ?? .celsius
        showCPU = defaults.bool(forKey: "showCPU")
        showMemory = defaults.bool(forKey: "showMemory")
        showDisk = defaults.bool(forKey: "showDisk")
        showNetwork = defaults.bool(forKey: "showNetwork")
        showTemperature = defaults.bool(forKey: "showTemperature")
        menuBarTemperature = TemperatureGroup(rawValue: defaults.string(forKey: "menuBarTemperature") ?? "") ?? .cpu
        fanBoostPercent = defaults.double(forKey: "fanBoostPercent")
        fanTriggerEnabled = defaults.bool(forKey: "fanTriggerEnabled")
        fanTriggerSensor = TemperatureGroup(rawValue: defaults.string(forKey: "fanTriggerSensor") ?? "") ?? .cpu
        fanTriggerThreshold = defaults.double(forKey: "fanTriggerThreshold")
        let triggerMode = FanMode(rawValue: defaults.string(forKey: "fanTriggerMode") ?? "") ?? .boost
        fanTriggerMode = Self.fanTriggerModes.contains(triggerMode) ? triggerMode : .boost
        autoMemoryClean = defaults.bool(forKey: "autoMemoryClean")
        autoMemoryTrigger = MemoryTrigger(rawValue: defaults.string(forKey: "autoMemoryTrigger") ?? "") ?? .pressure
        autoMemoryThreshold = defaults.double(forKey: "autoMemoryThreshold")
        autoMemoryCooldownMinutes = defaults.double(forKey: "autoMemoryCooldownMinutes")
        autoDiskClean = defaults.bool(forKey: "autoDiskClean")
        autoDiskThresholdGB = defaults.double(forKey: "autoDiskThresholdGB")
        let raw = defaults.stringArray(forKey: "autoDiskCategories") ?? []
        autoDiskCategories = Set(raw.compactMap(CleanupCategory.init(rawValue:))).subtracting([.trash])
    }

    var anyMenuBarMetric: Bool { showCPU || showMemory || showDisk || showNetwork || showTemperature }
}
