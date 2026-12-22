import Foundation

public enum TemperatureGroup: String, CaseIterable, Codable, Sendable, Identifiable {
    case cpu, gpu, soc, ssd, battery
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .soc: return "SoC die"
        case .ssd: return "SSD"
        case .battery: return "Battery"
        }
    }
}

public struct TemperatureReading: Sendable, Equatable {
    public var groups: [TemperatureGroup: Double] = [:]
    /// Hottest single CPU core sensor, useful next to the average.
    public var cpuMax: Double?
    /// Every individual sensor (HID names and SMC keys) for the Sensors tab.
    public var sensors: [(name: String, value: Double)] = []

    public init() {}

    /// One-decimal reading for `LedsHelper probe`, "-" when the group has no sensor.
    public func probeValue(_ group: TemperatureGroup) -> String {
        groups[group].map { String(format: "%.1f", $0) } ?? "-"
    }

    public static func == (lhs: TemperatureReading, rhs: TemperatureReading) -> Bool {
        lhs.groups == rhs.groups && lhs.cpuMax == rhs.cpuMax && lhs.sensors.map(\.name) == rhs.sensors.map(\.name)
            && lhs.sensors.map(\.value) == rhs.sensors.map(\.value)
    }
}

/// Aggregates SMC key families and HID sensors into user-facing groups.
///
/// Key families were verified on Apple Silicon by loading every core and
/// watching which families rise: `Tp*` (performance cores) and `Te*`
/// (efficiency cores) track CPU load, `Tg*` tracks GPU. Intel Macs expose
/// the classic `TC0P`/`TC0D`/`TG0P` keys instead.
public final class TemperatureReader: @unchecked Sendable {
    private let smc: SMC?
    private let hid: HIDTemperatureSensors?
    private var cpuKeys: [String] = []
    private var gpuKeys: [String] = []
    private var allTempKeys: [String] = []

    public convenience init(smc: SMC?) {
        self.init(smc: smc, hid: HIDTemperatureSensors())
    }

    init(smc: SMC?, hid: HIDTemperatureSensors?) {
        self.smc = smc
        self.hid = hid
        guard let smc else { return }
        let keys = smc.allKeys().filter { $0.hasPrefix("T") }
        allTempKeys = keys
        let arm = keys.contains { $0.hasPrefix("Tp") || $0.hasPrefix("Te") }
        if arm {
            cpuKeys = keys.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Te") }
            gpuKeys = keys.filter { $0.hasPrefix("Tg") }
        } else {
            cpuKeys = keys.filter { ["TC0P", "TC0D", "TC0E", "TC0F", "TCXC"].contains($0) || $0.range(of: #"^TC\dC$"#, options: .regularExpression) != nil }
            gpuKeys = keys.filter { ["TG0P", "TG0D", "TGDD"].contains($0) }
        }
    }

    private static func valid(_ v: Double?) -> Double? {
        guard let v, v > 5, v < 125 else { return nil }
        return v
    }

    private static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// HID sensors the summary groups need: SoC dies, SSD and battery.
    public static func isSummarySensor(_ name: String) -> Bool {
        name.hasPrefix("PMU tdie") || name.localizedCaseInsensitiveContains("NAND")
            || name.localizedCaseInsensitiveContains("battery")
    }

    /// - Parameter groups: groups to read; nil reads every group. Each SMC key
    ///   and HID sensor is a kernel round trip (79 CPU/GPU keys on an M3 Pro),
    ///   so skipping groups nobody is looking at is the main saving per tick.
    ///   `includeAllSensors` overrides it.
    public func read(includeAllSensors: Bool, groups: Set<TemperatureGroup>? = nil) -> TemperatureReading {
        var r = TemperatureReading()
        let want: (TemperatureGroup) -> Bool = { includeAllSensors || groups?.contains($0) ?? true }
        if let smc {
            if want(.cpu) {
                let cpu = cpuKeys.compactMap { Self.valid(smc.readDouble($0)) }
                r.groups[.cpu] = Self.mean(cpu)
                r.cpuMax = cpu.max()
            }
            if want(.gpu) {
                r.groups[.gpu] = Self.mean(gpuKeys.compactMap { Self.valid(smc.readDouble($0)) })
            }
            if want(.battery) {
                r.groups[.battery] = Self.valid(smc.readDouble("TB0T"))
            }
            if includeAllSensors {
                for key in allTempKeys {
                    if let v = Self.valid(smc.readDouble(key)) { r.sensors.append(("SMC \(key)", v)) }
                }
            }
        }
        if let hid, want(.soc) || want(.ssd) || want(.battery) {
            let values = includeAllSensors ? hid.read() : hid.read(where: { name in
                (want(.soc) && name.hasPrefix("PMU tdie"))
                    || (want(.ssd) && name.localizedCaseInsensitiveContains("NAND"))
                    || (want(.battery) && name.localizedCaseInsensitiveContains("battery"))
            })
            let dies = values.filter { $0.key.hasPrefix("PMU tdie") }.map(\.value)
            r.groups[.soc] = dies.max()
            if let nand = values.first(where: { $0.key.localizedCaseInsensitiveContains("NAND") })?.value {
                r.groups[.ssd] = nand
            }
            if let batt = values.first(where: { $0.key.localizedCaseInsensitiveContains("battery") })?.value {
                r.groups[.battery] = batt
            }
            if includeAllSensors {
                r.sensors = values.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { ($0.key, $0.value) } + r.sensors
            }
        }
        return r
    }
}
