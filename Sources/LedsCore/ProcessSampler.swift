import Darwin
import Foundation

/// One process as read from libproc, before any deltas.
public struct ProcessRaw: Equatable, Sendable, Codable {
    public var pid: Int32
    /// Start time (µs since epoch). With the pid it forms the key, so a
    /// reused pid never inherits another process's CPU counter.
    public var startTime: UInt64
    public var name: String
    public var path: String
    /// User + system CPU time, nanoseconds.
    public var cpuTimeNs: UInt64
    /// Physical footprint: Activity Monitor's "Memory" column.
    public var footprint: UInt64
    /// Bytes read + written to disk since launch.
    public var diskBytes: UInt64

    public init(pid: Int32, startTime: UInt64, name: String, path: String, cpuTimeNs: UInt64, footprint: UInt64, diskBytes: UInt64 = 0) {
        self.pid = pid
        self.startTime = startTime
        self.name = name
        self.path = path
        self.cpuTimeNs = cpuTimeNs
        self.footprint = footprint
        self.diskBytes = diskBytes
    }

    struct Key: Hashable { var pid: Int32; var startTime: UInt64 }
    var key: Key { Key(pid: pid, startTime: startTime) }
}

/// Usage rolled up per app: helper processes inside an .app bundle count
/// toward that app, the way Activity Monitor's hierarchy does.
public struct AppUsage: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    /// Percent of one core; 250 means two and a half cores busy.
    public var cpuPercent: Double
    public var footprint: UInt64
    /// Disk bytes per second over the last interval.
    public var diskRate: Double
    public var processCount: Int
    /// The busiest process in the group, the one to reveal or quit.
    public var leadPid: Int32
    public var bundlePath: String?

    public init(name: String, cpuPercent: Double, footprint: UInt64, diskRate: Double = 0, processCount: Int = 1,
                leadPid: Int32 = 0, bundlePath: String? = nil) {
        self.name = name
        self.cpuPercent = cpuPercent
        self.footprint = footprint
        self.diskRate = diskRate
        self.processCount = processCount
        self.leadPid = leadPid
        self.bundlePath = bundlePath
    }
}

public enum ProcessGrouping {
    /// The outermost `X.app` in the path, so `Google Chrome.app/…/Google
    /// Chrome Helper.app/…` groups under Google Chrome.
    public static func bundle(of path: String) -> (name: String, path: String)? {
        var prefix: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: false) {
            prefix.append(component)
            if component.hasSuffix(".app"), component.count > 4 {
                return (String(component.dropLast(4)), prefix.joined(separator: "/"))
            }
        }
        return nil
    }

    /// Per-app usage from two consecutive reads `elapsedNs` apart. Processes
    /// absent from `previous` (just started, or a reused pid) count zero CPU
    /// for this interval rather than their whole lifetime.
    public static func usage(current: [ProcessRaw], previous: [ProcessRaw], elapsedNs: UInt64) -> [AppUsage] {
        let before = Dictionary(previous.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let seconds = Double(max(elapsedNs, 1)) / 1e9
        var groups: [String: AppUsage] = [:]
        var leadCPU: [String: Double] = [:]
        for p in current {
            let old = before[p.key]
            let cpuNs = old.map { p.cpuTimeNs >= $0.cpuTimeNs ? p.cpuTimeNs - $0.cpuTimeNs : 0 } ?? 0
            let cpu = Double(cpuNs) / Double(max(elapsedNs, 1)) * 100
            let disk = old.map { p.diskBytes >= $0.diskBytes ? Double(p.diskBytes - $0.diskBytes) / seconds : 0 } ?? 0
            let bundle = bundle(of: p.path)
            let name = bundle?.name ?? p.name
            var g = groups[name] ?? AppUsage(name: name, cpuPercent: 0, footprint: 0, processCount: 0, leadPid: p.pid,
                                             bundlePath: bundle?.path)
            g.cpuPercent += cpu
            g.footprint += p.footprint
            g.diskRate += disk
            g.processCount += 1
            if cpu > leadCPU[name, default: -1] {
                leadCPU[name] = cpu
                g.leadPid = p.pid
            }
            groups[name] = g
        }
        return Array(groups.values)
    }
}

/// Reads every process the user can see. Without root, other users'
/// processes (WindowServer, kernel_task) fail `proc_pid_rusage` and are
/// skipped; reading them would need the privileged helper.
public final class ProcessSampler: @unchecked Sendable {
    typealias Reader = () -> [ProcessRaw]

    private let reader: Reader
    private let clock: () -> UInt64
    private var previous: [ProcessRaw] = []
    private var previousTime: UInt64 = 0

    public convenience init() {
        self.init(reader: ProcessSampler.readAll, clock: { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) })
    }

    init(reader: @escaping Reader, clock: @escaping () -> UInt64) {
        self.reader = reader
        self.clock = clock
    }

    /// Apps sorted by CPU. The first call has no baseline, so CPU and disk
    /// rates read zero until the second.
    /// - Parameter processes: a list read elsewhere (the root helper); nil
    ///   reads locally. Both report the same units, so sources may alternate.
    public func sample(processes: [ProcessRaw]? = nil) -> [AppUsage] {
        let now = clock()
        let current = processes ?? reader()
        defer { previous = current; previousTime = now }
        guard previousTime > 0, now > previousTime else {
            return ProcessGrouping.usage(current: current, previous: [], elapsedNs: 1)
        }
        return ProcessGrouping.usage(current: current, previous: previous, elapsedNs: now - previousTime)
            .sorted { $0.cpuPercent > $1.cpuPercent }
    }

    private static let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (info.numer, max(info.denom, 1))
    }()

    public static func readAll() -> [ProcessRaw] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        guard capacity > 64 else { return [] }
        var pids = [Int32](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<Int32>.stride)))
        guard count > 0 else { return [] }
        return pids.prefix(min(count, capacity)).compactMap { pid in pid > 0 ? read(pid) : nil }
    }

    static func read(_ pid: Int32) -> ProcessRaw? {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else { return nil }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let path = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 ? String(cString: pathBuffer) : ""
        let name = path.isEmpty
            ? withUnsafeBytes(of: bsd.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            : (path as NSString).lastPathComponent
        // rusage CPU times are mach absolute units (41.67 ns on Apple Silicon).
        let ticks = usage.ri_user_time &+ usage.ri_system_time
        let cpuNs = ticks.multipliedReportingOverflow(by: UInt64(timebase.numer)).partialValue / UInt64(timebase.denom)
        return ProcessRaw(
            pid: pid,
            startTime: UInt64(bsd.pbi_start_tvsec) * 1_000_000 + UInt64(bsd.pbi_start_tvusec),
            name: name,
            path: path,
            cpuTimeNs: cpuNs,
            footprint: usage.ri_phys_footprint,
            diskBytes: usage.ri_diskio_bytesread &+ usage.ri_diskio_byteswritten
        )
    }
}
