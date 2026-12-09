import Darwin
import Foundation
import IOKit

// MARK: - CPU


/// Usage is the delta of per-core tick counters between two samples, the
/// same source Activity Monitor uses.
public final class CPUSampler: @unchecked Sendable {
    /// host_processor_info(PROCESSOR_CPU_LOAD_INFO); injected so the checks can make it fail.
    typealias ProcessorInfo = (inout natural_t, inout processor_info_array_t?, inout mach_msg_type_number_t) -> kern_return_t

    private var previous: [[UInt32]] = []
    private let processorInfo: ProcessorInfo

    public convenience init() {
        self.init { host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &$0, &$1, &$2) }
    }

    init(processorInfo: @escaping ProcessorInfo) {
        self.processorInfo = processorInfo
    }

    public func sample() -> CPUSample {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard processorInfo(&cpuCount, &info, &infoCount) == KERN_SUCCESS, let info else { return CPUSample() }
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
        result.applyTicks(current: current, previous: previous)
        return result
    }
}

// MARK: - Memory



public final class MemorySampler: @unchecked Sendable {
    private let total: UInt64 = {
        var size: UInt64 = 0
        var len = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &size, &len, nil, 0)
        return size
    }()

    /// host_statistics64(HOST_VM_INFO64) and sysctlbyname; injected so the
    /// checks can drive failures and unusual page counts.
    typealias VMStatistics = (inout vm_statistics64) -> kern_return_t
    typealias SysctlByName = (String, UnsafeMutableRawPointer, inout Int) -> Int32

    private let vmStatistics: VMStatistics
    private let sysctlByName: SysctlByName

    public convenience init() {
        self.init(
            vmStatistics: { stats in
                var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
                return withUnsafeMutablePointer(to: &stats) {
                    $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                        host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
                    }
                }
            },
            sysctlByName: { name, value, len in sysctlbyname(name, value, &len, nil, 0) }
        )
    }

    init(vmStatistics: @escaping VMStatistics, sysctlByName: @escaping SysctlByName) {
        self.vmStatistics = vmStatistics
        self.sysctlByName = sysctlByName
    }

    public func sample() -> MemorySample {
        var stats = vm_statistics64()
        let kr = vmStatistics(&stats)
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
        if sysctlByName("vm.swapusage", &swap, &len) == 0 {
            s.swapUsed = swap.xsu_used
            s.swapTotal = swap.xsu_total
        }
        var level: Int32 = 1
        len = MemoryLayout<Int32>.size
        if sysctlByName("kern.memorystatus_vm_pressure_level", &level, &len) == 0 {
            s.pressure = MemoryPressure(rawValue: Int(level)) ?? .normal
        }
        return s
    }
}

// MARK: - Disk


public final class DiskSampler: @unchecked Sendable {
    private var previous: (read: UInt64, write: UInt64, time: TimeInterval)?
    private var lastCapacityCheck: TimeInterval = 0
    private var capacity: (total: Int64, available: Int64) = (0, 0)

    public func sample() -> DiskSample {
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

    public func refreshCapacityNow() { lastCapacityCheck = 0 }

    /// "Important usage" includes purgeable space, which is what Finder reports as available.
    public static func volumeCapacity(of url: URL = URL(fileURLWithPath: "/")) -> (total: Int64, available: Int64) {
        let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        return (Int64(values?.volumeTotalCapacity ?? 0), values?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    /// Byte counters from an IOBlockStorageDriver "Statistics" dictionary.
    static func byteCounts(_ stats: [String: Any]) -> (read: UInt64, write: UInt64) {
        ((stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0, (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0)
    }

    /// Parameters exist for the checks: a nil class makes the lookup fail.
    static func ioCounters(serviceClass: String? = "IOBlockStorageDriver", property: String = "Statistics") -> (read: UInt64, write: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, serviceClass.flatMap { IOServiceMatching($0) }, &iterator) == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, write: UInt64 = 0
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, property as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                let bytes = byteCounts(stats)
                read &+= bytes.read
                write &+= bytes.write
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return (read, write)
    }
}

// MARK: - Network


/// Reads 64-bit interface counters via the IFMIB sysctl. getifaddrs and
/// NET_RT_IFLIST2 both hand unprivileged callers counters truncated to 32
/// bits (verified against netstat), which wrap every 4 GB. Only `en*`
/// interfaces are counted so VPN tunnels do not double-count traffic.
public final class NetworkSampler: @unchecked Sendable {
    private var previous: (down: UInt64, up: UInt64, time: TimeInterval)?

    public func sample() -> NetworkSample {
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

    /// if_nameindex/if_freenameindex are injected so the checks can supply
    /// a failing call, unnamed entries and interfaces the sysctl rejects.
    static func counters(
        nameIndex: () -> UnsafeMutablePointer<if_nameindex>? = { if_nameindex() },
        free: (UnsafeMutablePointer<if_nameindex>) -> Void = { if_freenameindex($0) }
    ) -> (down: UInt64, up: UInt64, names: [String]) {
        guard let list = nameIndex() else { return (0, 0, []) }
        defer { free(list) }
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
