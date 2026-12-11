import Foundation

// Value types and pure helpers shared by the app; kept here so the tests can cover them.

public struct CPUSample: Equatable {
    public init() {}
    public var user: Double = 0
    public var system: Double = 0
    public var perCore: [Double] = []
    public var load1: Double = 0
    public var load5: Double = 0
    public var load15: Double = 0
    public var total: Double { min(1, user + system) }
}

public enum MemoryPressure: Int {
    case normal = 1, warning = 2, critical = 4

    public var title: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }
}

public struct MemorySample: Equatable {
    public init() {}
    public var total: UInt64 = 0
    public var app: UInt64 = 0
    public var wired: UInt64 = 0
    public var compressed: UInt64 = 0
    public var cached: UInt64 = 0
    public var free: UInt64 = 0
    public var swapUsed: UInt64 = 0
    public var swapTotal: UInt64 = 0
    public var pressure: MemoryPressure = .normal

    /// Matches Activity Monitor's "Memory Used" = App + Wired + Compressed.
    public var used: UInt64 { app + wired + compressed }
    public var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

public struct DiskSample: Equatable {
    public init(total: Int64 = 0, available: Int64 = 0) {
        self.total = total
        self.available = available
    }
    public var total: Int64 = 0
    public var available: Int64 = 0
    public var readRate: Double = 0
    public var writeRate: Double = 0
    public var used: Int64 { max(0, total - available) }
    public var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

public struct NetworkSample: Equatable {
    public init() {}
    public var downRate: Double = 0
    public var upRate: Double = 0
    public var totalDown: UInt64 = 0
    public var totalUp: UInt64 = 0
    public var interfaces: [String] = []
}

/// Fixed-length history for sparklines.
public struct History: Equatable {
    public private(set) var values: [Double]
    public let capacity: Int

    public init(capacity: Int = 60) {
        self.capacity = capacity
        values = []
    }

    public mutating func append(_ value: Double) {
        values.append(value)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }
}

public enum HelperError: LocalizedError {
    case notRunning
    case io(String)
    case rejected(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning: return "The privileged helper is not installed or not running."
        case .io(let s): return "Helper communication failed: \(s)"
        case .rejected(let s): return "Helper refused the request: \(s)"
        case .installFailed(let s): return s
        }
    }
}

public enum HelperState: Equatable {
    case unknown
    case notInstalled
    case outdated(installed: Int)
    case running
    /// The daemon accepted the connection but did not answer in time.
    case unresponsive

    public var title: String {
        switch self {
        case .unknown: return "Checking…"
        case .notInstalled: return "Not installed"
        case .outdated(let v): return "Outdated (v\(v))"
        case .running: return "Running"
        case .unresponsive: return "Not responding"
        }
    }
}

public func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

public enum FanMode: String, CaseIterable, Identifiable {
    case auto, boost, max, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .auto: return "Auto"
        case .boost: return "Boost"
        case .max: return "Max"
        case .custom: return "Custom"
        }
    }
}

extension FanMode {
    /// RPM a mode asks the helper for; `.auto` keeps the firmware target.
    public func targetRPM(for fan: FanInfo, boostPercent: Double, customRPM: Double) -> Double {
        switch self {
        case .auto: return fan.target
        case .boost: return fan.minimum + (fan.maximum - fan.minimum) * boostPercent / 100
        case .max: return fan.maximum
        case .custom: return customRPM
        }
    }
}

/// Indices into a core's tick counters, matching CPU_STATE_* in <mach/machine.h>.
public enum CPUState {
    public static let user = 0, system = 1, idle = 2, nice = 3
}

extension CPUSample {
    /// Fills per-core and total usage from two tick snapshots ([core][state]).
    /// Counters are 32-bit and wrap; &- keeps the delta correct across a wrap.
    public mutating func applyTicks(current: [[UInt32]], previous: [[UInt32]]) {
        guard previous.count == current.count else { return }
        var userSum = 0.0, systemSum = 0.0, totalSum = 0.0
        for (now, before) in zip(current, previous) {
            let user = Double(now[CPUState.user] &- before[CPUState.user]) + Double(now[CPUState.nice] &- before[CPUState.nice])
            let system = Double(now[CPUState.system] &- before[CPUState.system])
            let idle = Double(now[CPUState.idle] &- before[CPUState.idle])
            let total = user + system + idle
            perCore.append(total > 0 ? (user + system) / total : 0)
            userSum += user; systemSum += system; totalSum += total
        }
        if totalSum > 0 {
            self.user = userSum / totalSum
            self.system = systemSum / totalSum
        }
    }
}

extension DockerSize {
    /// Reclaimable bytes and dangling-image count from `docker system df`
    /// (Type<TAB>Reclaimable lines) and `docker images --filter dangling=true` sizes.
    public static func reclaimable(df: String, dangling: String) -> (bytes: Int64, items: Int) {
        let buildCache = df.split(separator: "\n")
            .first { $0.hasPrefix("Build Cache") }
            .flatMap { $0.split(separator: "\t").last }
            .flatMap { parse(String($0)) } ?? 0
        let images = dangling.split(separator: "\n").compactMap { parse(String($0)) }
        return (buildCache + images.reduce(0, +), images.count)
    }
}
