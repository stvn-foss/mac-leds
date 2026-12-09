import Darwin
import Foundation
import IOKit

// MARK: - CPU

struct CPUSample: Equatable {
    var user: Double = 0
    var system: Double = 0
    var perCore: [Double] = []
    var load1: Double = 0
    var load5: Double = 0
    var load15: Double = 0
    var total: Double { min(1, user + system) }
}

/// Usage is the delta of per-core tick counters between two samples, the
/// same source Activity Monitor uses.
final class CPUSampler: @unchecked Sendable {
    private var previous: [[UInt32]] = []

    func sample() -> CPUSample {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return CPUSample() }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        let states = Int(CPU_STATE_MAX)
        var current: [[UInt32]] = []
        for cpu in 0..<Int(cpuCount) {
            current.append((0..<states).map { UInt32(bitPattern: info[cpu * states + $0]) })
        }
        defer { previous = current }

        var result = CPUSample()
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 {
            result.load1 = loads[0]; result.load5 = loads[1]; result.load15 = loads[2]
        }
        guard previous.count == current.count else { return result }

        var userSum = 0.0, systemSum = 0.0, totalSum = 0.0
        for (now, before) in zip(current, previous) {
            // Counters are 32-bit and wrap; &- keeps the delta correct across a wrap.
            let user = Double(now[Int(CPU_STATE_USER)] &- before[Int(CPU_STATE_USER)])
                + Double(now[Int(CPU_STATE_NICE)] &- before[Int(CPU_STATE_NICE)])
            let system = Double(now[Int(CPU_STATE_SYSTEM)] &- before[Int(CPU_STATE_SYSTEM)])
            let idle = Double(now[Int(CPU_STATE_IDLE)] &- before[Int(CPU_STATE_IDLE)])
            let total = user + system + idle
            result.perCore.append(total > 0 ? (user + system) / total : 0)
            userSum += user; systemSum += system; totalSum += total
        }
        if totalSum > 0 {
            result.user = userSum / totalSum
            result.system = systemSum / totalSum
        }
        return result
    }
}

// MARK: - Memory

enum MemoryPressure: Int {
    case normal = 1, warning = 2, critical = 4

    var title: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }
}

struct MemorySample: Equatable {
    var total: UInt64 = 0
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var free: UInt64 = 0
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0
    var pressure: MemoryPressure = .normal

    /// Matches Activity Monitor's "Memory Used" = App + Wired + Compressed.
    var used: UInt64 { app + wired + compressed }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

final class MemorySampler: @unchecked Sendable {
    private let total: UInt64 = {
        var size: UInt64 = 0
        var len = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &size, &len, nil, 0)
        return size
    }()

    func sample() -> MemorySample {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        var s = MemorySample()
        s.total = total
        guard kr == KERN_SUCCESS else { return s }
        let page = UInt64(vm_kernel_page_size)
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        s.app = (internalPages > purgeable ? internalPages - purgeable : 0) * page
        s.wired = UInt64(stats.wire_count) * page
        s.compressed = UInt64(stats.compressor_page_count) * page
        s.cached = (UInt64(stats.external_page_count) + purgeable) * page
        s.free = (UInt64(stats.free_count) + UInt64(stats.speculative_count)) * page

        var swap = xsw_usage()
        var len = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &len, nil, 0) == 0 {
            s.swapUsed = swap.xsu_used
            s.swapTotal = swap.xsu_total
        }
        var level: Int32 = 1
        len = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &len, nil, 0) == 0 {
            s.pressure = MemoryPressure(rawValue: Int(level)) ?? .normal
        }
        return s
    }
}

// MARK: - Disk

struct DiskSample: Equatable {
    var total: Int64 = 0
    var available: Int64 = 0
    var readRate: Double = 0
    var writeRate: Double = 0
    var used: Int64 { max(0, total - available) }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

final class DiskSampler: @unchecked Sendable {
    private var previous: (read: UInt64, write: UInt64, time: TimeInterval)?
    private var lastCapacityCheck: TimeInterval = 0
    private var capacity: (total: Int64, available: Int64) = (0, 0)

    func sample() -> DiskSample {
        let now = ProcessInfo.processInfo.systemUptime
        // Volume capacity is comparatively expensive and changes slowly.
        if now - lastCapacityCheck > 10 || capacity.total == 0 {
            capacity = Self.volumeCapacity()
            lastCapacityCheck = now
        }
        var s = DiskSample(total: capacity.total, available: capacity.available)
        let io = Self.ioCounters()
        if let p = previous, now > p.time {
            let dt = now - p.time
            s.readRate = Double(io.read &- p.read) / dt
            s.writeRate = Double(io.write &- p.write) / dt
        }
        previous = (io.read, io.write, now)
        return s
    }

    func refreshCapacityNow() { lastCapacityCheck = 0 }

    /// "Important usage" includes purgeable space, which is what Finder reports as available.
    static func volumeCapacity() -> (total: Int64, available: Int64) {
        let url = URL(fileURLWithPath: "/")
        let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        return (Int64(values?.volumeTotalCapacity ?? 0), values?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    private static func ioCounters() -> (read: UInt64, write: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, write: UInt64 = 0
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                read &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                write &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return (read, write)
    }
}

// MARK: - Network

struct NetworkSample: Equatable {
    var downRate: Double = 0
    var upRate: Double = 0
    var totalDown: UInt64 = 0
    var totalUp: UInt64 = 0
    var interfaces: [String] = []
}

/// Reads 64-bit interface counters via the IFMIB sysctl. getifaddrs and
/// NET_RT_IFLIST2 both hand unprivileged callers counters truncated to 32
/// bits (verified against netstat), which wrap every 4 GB. Only `en*`
/// interfaces are counted so VPN tunnels do not double-count traffic.
final class NetworkSampler: @unchecked Sendable {
    private var previous: (down: UInt64, up: UInt64, time: TimeInterval)?

    func sample() -> NetworkSample {
        var s = NetworkSample()
        let counters = Self.counters()
        s.totalDown = counters.down
        s.totalUp = counters.up
        s.interfaces = counters.names
        let now = ProcessInfo.processInfo.systemUptime
        if let p = previous, now > p.time, counters.down >= p.down, counters.up >= p.up {
            let dt = now - p.time
            s.downRate = Double(counters.down - p.down) / dt
            s.upRate = Double(counters.up - p.up) / dt
        }
        previous = (counters.down, counters.up, now)
        return s
    }

    private static func counters() -> (down: UInt64, up: UInt64, names: [String]) {
        guard let list = if_nameindex() else { return (0, 0, []) }
        defer { if_freenameindex(list) }
        var down: UInt64 = 0, up: UInt64 = 0
        var names: [String] = []
        var i = 0
        while list[i].if_index != 0 {
            let entry = list[i]
            i += 1
            guard let cName = entry.if_name else { continue }
            let name = String(cString: cName)
            guard name.hasPrefix("en") else { continue }
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(entry.if_index), IFDATA_GENERAL]
            var data = ifmibdata()
            var len = MemoryLayout<ifmibdata>.size
            guard sysctl(&mib, UInt32(mib.count), &data, &len, nil, 0) == 0,
                  (data.ifmd_flags & UInt32(IFF_UP)) != 0 else { continue }
            down &+= data.ifmd_data.ifi_ibytes
            up &+= data.ifmd_data.ifi_obytes
            if data.ifmd_data.ifi_ibytes > 0 { names.append(name) }
        }
        return (down, up, names)
    }
}
