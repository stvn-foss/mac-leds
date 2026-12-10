import Foundation

public struct Advice: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case sustainedCPU, systemIndexing, memoryPressure, swap, memoryGrowth, virtualMachine, processSprawl
    }

    public enum Severity: Int, Comparable, Sendable {
        case info, warning, critical
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    public var id: String { "\(kind.rawValue):\(app ?? "")" }
    public var kind: Kind
    public var severity: Severity
    /// App the advice names, so the UI can offer Quit or Reveal.
    public var app: String?
    public var leadPid: Int32?
    /// What was measured, stated as fact.
    public var finding: String
    /// What the user can do about it.
    public var suggestion: String
}

/// Turns per-app samples into advice. Every rule reports the numbers it
/// saw; none acts on its own. State is the per-app history the time-based
/// rules need, so it is a value the caller keeps between samples.
public struct ResourceAdvisor: Sendable {
    public struct Thresholds: Equatable, Sendable {
        public var cpuPercent = 80.0
        public var cpuDuration: TimeInterval = 120
        public var swapBytes: UInt64 = 2 << 30
        public var growthBytes: UInt64 = 1 << 30
        public var growthWindow: TimeInterval = 30 * 60
        public var vmBytes: UInt64 = 4 << 30
        public var sprawlCount = 30
        public init() {}
    }

    /// Background system jobs that run hot for a while and stop by themselves.
    static let indexers: Set<String> = [
        "mds", "mds_stores", "mdworker", "mdworker_shared", "mediaanalysisd", "photoanalysisd", "photolibraryd",
        "backupd", "softwareupdated", "corespotlightd", "spotlightknowledged", "fileproviderd", "bird", "cloudd",
    ]
    static let vmMarkers = ["Docker", "com.docker", "Virtualization", "qemu", "OrbStack", "UTM", "Parallels", "VMware"]

    public var thresholds = Thresholds()
    private var hotSince: [String: Date] = [:]
    /// Footprint samples per app inside the growth window, oldest first.
    private var footprints: [String: [(Date, UInt64)]] = [:]

    public init(thresholds: Thresholds = Thresholds()) {
        self.thresholds = thresholds
    }

    public mutating func update(apps: [AppUsage], memory: MemorySample, now: Date = Date()) -> [Advice] {
        let t = thresholds
        var advice: [Advice] = []
        let names = Set(apps.map(\.name))
        hotSince = hotSince.filter { names.contains($0.key) }
        footprints = footprints.filter { names.contains($0.key) }

        for app in apps {
            if app.cpuPercent >= t.cpuPercent {
                let since = hotSince[app.name] ?? now
                hotSince[app.name] = since
                let held = now.timeIntervalSince(since)
                if held >= t.cpuDuration {
                    advice.append(cpuAdvice(app, held: held))
                }
            } else {
                hotSince[app.name] = nil
            }

            var series = (footprints[app.name] ?? []).filter { now.timeIntervalSince($0.0) <= t.growthWindow }
            series.append((now, app.footprint))
            footprints[app.name] = series
            if let growth = growthAdvice(app, series: series, now: now) { advice.append(growth) }

            if Self.vmMarkers.contains(where: { app.name.localizedCaseInsensitiveContains($0) }), app.footprint >= t.vmBytes {
                advice.append(Advice(
                    kind: .virtualMachine, severity: .warning, app: app.name, leadPid: app.leadPid,
                    finding: "\(Self.vmLabel(app.name)) holds \(Format.memory(app.footprint)).",
                    suggestion: "A VM reserves its memory up front, even when idle. Lower its memory limit, or quit it when not in use."
                ))
            }
            if app.processCount >= t.sprawlCount {
                advice.append(Advice(
                    kind: .processSprawl, severity: .info, app: app.name, leadPid: app.leadPid,
                    finding: "\(app.name) runs \(app.processCount) processes using \(Format.memory(app.footprint)) together.",
                    suggestion: "Each tab or window is its own process. Close tabs and windows you do not need."
                ))
            }
        }

        if memory.pressure != .normal {
            let top = apps.sorted { $0.footprint > $1.footprint }.prefix(3)
            let list = top.map { "\($0.name) \(Format.memory($0.footprint))" }.joined(separator: ", ")
            advice.append(Advice(
                kind: .memoryPressure, severity: memory.pressure == .critical ? .critical : .warning,
                app: top.first?.name, leadPid: top.first?.leadPid,
                finding: "Memory pressure is \(memory.pressure == .critical ? "critical" : "high"). Largest: \(list).",
                suggestion: "Apps are actively using this memory, so a RAM cleanup will not free it. Quit or restart the largest app."
            ))
        }
        if memory.swapUsed >= t.swapBytes {
            advice.append(Advice(
                kind: .swap, severity: .warning, app: nil, leadPid: nil,
                finding: "\(Format.memory(memory.swapUsed)) is swapped to disk.",
                suggestion: "The current workload needs more RAM than this Mac has. Keep fewer heavy apps open at once."
            ))
        }
        return advice.sorted { ($0.severity, $1.kind.rawValue) > ($1.severity, $0.kind.rawValue) }
    }

    private func cpuAdvice(_ app: AppUsage, held: TimeInterval) -> Advice {
        let finding = "\(app.name) has used \(Int(app.cpuPercent.rounded()))% CPU for \(Self.duration(held))."
        if Self.indexers.contains(app.name) {
            return Advice(kind: .systemIndexing, severity: .info, app: app.name, leadPid: app.leadPid, finding: finding,
                          suggestion: "This is a macOS background job (indexing, backup or sync). It slows down by itself when it finishes. No action needed.")
        }
        return Advice(kind: .sustainedCPU, severity: .warning, app: app.name, leadPid: app.leadPid, finding: finding,
                      suggestion: "If you are not using it for heavy work, it may be stuck. Quit and reopen it.")
    }

    private func growthAdvice(_ app: AppUsage, series: [(Date, UInt64)], now: Date) -> Advice? {
        let t = thresholds
        guard let first = series.first, now.timeIntervalSince(first.0) >= t.growthWindow * 0.9,
              app.footprint > first.1, app.footprint - first.1 >= t.growthBytes else { return nil }
        // A leak climbs steadily; a spike that comes back down is normal work.
        let rises = zip(series, series.dropFirst()).filter { $1.1 >= $0.1 }.count
        guard Double(rises) >= Double(series.count - 1) * 0.8 else { return nil }
        let grew = app.footprint - first.1
        return Advice(kind: .memoryGrowth, severity: .warning, app: app.name, leadPid: app.leadPid,
                      finding: "\(app.name) grew by \(Format.memory(grew)) in \(Self.duration(now.timeIntervalSince(first.0))), to \(Format.memory(app.footprint)).",
                      suggestion: "Memory that only goes up can be a leak. Restart the app to get it back.")
    }

    /// Apple's Virtualization framework runs every VM (Docker, OrbStack,
    /// UTM, sandboxes) in one XPC service whose name says nothing to users.
    static func vmLabel(_ name: String) -> String {
        name.hasPrefix("com.apple.Virtualization") ? "A virtual machine (Docker, OrbStack, UTM or similar)" : "\(name)'s virtual machine"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 1 ? "\(minutes) min" : "\(Int(seconds)) s"
    }
}
