import Foundation

public enum TemperatureUnit: String, CaseIterable, Identifiable, Sendable {
    case celsius, fahrenheit
    public var id: String { rawValue }
    public var symbol: String { self == .celsius ? "°C" : "°F" }
}

public enum Format {
    public static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    /// RAM sizes use binary units, matching Activity Monitor.
    public static func memory<T: BinaryInteger>(_ bytes: T) -> String {
        size(Double(bytes), base: 1024)
    }

    /// Disk sizes use decimal units, matching Finder.
    public static func file<T: BinaryInteger>(_ bytes: T) -> String {
        size(Double(bytes), base: 1000)
    }

    /// One decimal below 100 (13.9 GB), none above (335 GB), so values stay
    /// short enough for the 340 pt popover.
    private static func size(_ bytes: Double, base: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = max(0, bytes)
        var i = 0
        while v >= base, i < units.count - 1 { v /= base; i += 1 }
        if i == 0 { return "\(Int(v)) B" }
        return v < 100 ? String(format: "%.1f %@", v, units[i]) : "\(Int(v.rounded())) \(units[i])"
    }

    public static func rate(_ bytesPerSecond: Double) -> String {
        "\(compactBytes(bytesPerSecond, decimals: true))/s"
    }

    /// e.g. 0 B, 812 KB, 1.4 MB, 12 MB, 1.1 GB (decimal units).
    public static func compactBytes(_ value: Double, decimals: Bool) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = max(0, value)
        var i = 0
        while v >= 1000, i < units.count - 1 { v /= 1000; i += 1 }
        if i == 0 { return "\(Int(v)) B" }
        if decimals, v < 10 { return String(format: "%.1f %@", v, units[i]) }
        return "\(Int(v.rounded())) \(units[i])"
    }

    /// Narrow form for the menu bar: 0K, 812K, 1.4M, 12M.
    public static func menuRate(_ bytesPerSecond: Double) -> String {
        let units = ["K", "M", "G"]
        var v = max(0, bytesPerSecond) / 1000
        var i = 0
        while v >= 1000, i < units.count - 1 { v /= 1000; i += 1 }
        if v < 10, i > 0 { return String(format: "%.1f%@", v, units[i]) }
        return "\(Int(v.rounded()))\(units[i])"
    }

    public static func temperature(_ celsius: Double?, unit: TemperatureUnit, withUnit: Bool = true) -> String {
        guard let celsius else { return "—" }
        let value = unit == .celsius ? celsius : celsius * 9 / 5 + 32
        return withUnit ? "\(Int(value.rounded()))\(unit.symbol)" : "\(Int(value.rounded()))°"
    }

    public static func rpm(_ value: Double) -> String {
        "\(Int(value.rounded())) rpm"
    }

    /// Apple Silicon stops its fans entirely at low load; say so rather than "0 rpm".
    public static func fanSpeed(_ value: Double) -> String {
        value < 1 ? "Off" : rpm(value)
    }

    /// A cleanup age in days: 3 days, 1 week, 2 weeks, 1 month.
    public static func age(days: Double) -> String {
        let d = Int(days.rounded())
        if d >= 30, d % 30 == 0 { return d == 30 ? "1 month" : "\(d / 30) months" }
        if d >= 7, d % 7 == 0 { return d == 7 ? "1 week" : "\(d / 7) weeks" }
        return d == 1 ? "1 day" : "\(d) days"
    }

    public static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
