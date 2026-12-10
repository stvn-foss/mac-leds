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
    public static let adviceCPURange: ClosedRange<Double> = 50...400
    public static let adviceCPUMinutes: [Double] = [1, 2, 5, 10]
    public static let adviceSwapRange: ClosedRange<Double> = 1...16
    public static let adviceGrowthRange: ClosedRange<Double> = 0.5...8
    public static let adviceGrowthMinutes: [Double] = [15, 30, 60]
    public static let adviceVMRange: ClosedRange<Double> = 2...32
    public static let adviceSprawlRange: ClosedRange<Double> = 10...100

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

    /// Advice thresholds. Percent of one core; sizes in GB (base 1024, as
    /// Activity Monitor shows memory); durations in minutes.
    public var adviceCPUPercent: Double { didSet { defaults.set(adviceCPUPercent, forKey: "adviceCPUPercent") } }
    public var adviceCPUMinutes: Double { didSet { defaults.set(adviceCPUMinutes, forKey: "adviceCPUMinutes") } }
    public var adviceSwapGB: Double { didSet { defaults.set(adviceSwapGB, forKey: "adviceSwapGB") } }
    public var adviceGrowthGB: Double { didSet { defaults.set(adviceGrowthGB, forKey: "adviceGrowthGB") } }
    public var adviceGrowthMinutes: Double { didSet { defaults.set(adviceGrowthMinutes, forKey: "adviceGrowthMinutes") } }
    public var adviceVMGB: Double { didSet { defaults.set(adviceVMGB, forKey: "adviceVMGB") } }
    public var adviceSprawlCount: Double { didSet { defaults.set(adviceSprawlCount, forKey: "adviceSprawlCount") } }

    public var adviceThresholds: ResourceAdvisor.Thresholds {
        var t = ResourceAdvisor.Thresholds()
        let gb = Double(1 << 30)
        t.cpuPercent = adviceCPUPercent
        t.cpuDuration = adviceCPUMinutes * 60
        t.swapBytes = UInt64(adviceSwapGB * gb)
        t.growthBytes = UInt64(adviceGrowthGB * gb)
        t.growthWindow = adviceGrowthMinutes * 60
        t.vmBytes = UInt64(adviceVMGB * gb)
        t.sprawlCount = Int(adviceSprawlCount)
        return t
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
            "adviceCPUPercent": 80.0,
            "adviceCPUMinutes": 2.0,
            "adviceSwapGB": 2.0,
            "adviceGrowthGB": 1.0,
            "adviceGrowthMinutes": 30.0,
            "adviceVMGB": 4.0,
            "adviceSprawlCount": 30.0,
            "autoDiskCategories": [CleanupCategory.userCaches.rawValue, CleanupCategory.logs.rawValue, CleanupCategory.temporary.rawValue],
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
        adviceCPUPercent = Self.clamp(defaults.double(forKey: "adviceCPUPercent"), to: Self.adviceCPURange)
        adviceCPUMinutes = Self.nearest(defaults.double(forKey: "adviceCPUMinutes"), in: Self.adviceCPUMinutes)
        adviceSwapGB = Self.clamp(defaults.double(forKey: "adviceSwapGB"), to: Self.adviceSwapRange)
        adviceGrowthGB = Self.clamp(defaults.double(forKey: "adviceGrowthGB"), to: Self.adviceGrowthRange)
        adviceGrowthMinutes = Self.nearest(defaults.double(forKey: "adviceGrowthMinutes"), in: Self.adviceGrowthMinutes)
        adviceVMGB = Self.clamp(defaults.double(forKey: "adviceVMGB"), to: Self.adviceVMRange)
        adviceSprawlCount = Self.clamp(defaults.double(forKey: "adviceSprawlCount"), to: Self.adviceSprawlRange)
        let raw = defaults.stringArray(forKey: "autoDiskCategories") ?? []
        autoDiskCategories = Set(raw.compactMap(CleanupCategory.init(rawValue:))).subtracting([.trash])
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
