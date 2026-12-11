import Foundation
@testable import LedsCore

/// Runs the main run loop (and with it the main queue and main-actor tasks)
/// until `done` holds or `timeout` passes.
@discardableResult
func pump(_ timeout: TimeInterval = 5, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !done(), Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    return done()
}

/// Runs an async main-actor body to completion by pumping the main run loop.
final class AsyncBox<T>: @unchecked Sendable { var value: T? }

func runAsync<T>(_ timeout: TimeInterval = 10, _ body: @escaping @MainActor () async -> T) -> T? {
    let box = AsyncBox<T>()
    Task { @MainActor in box.value = await body() }
    pump(timeout) { box.value != nil }
    return box.value
}

func runSamplerChecks() {
    check("CPU sampler reports load and, from the second sample, per-core usage") {
        let s = CPUSampler()
        let first = s.sample()
        usleep(50_000)
        let second = s.sample()
        return first.perCore.isEmpty && second.perCore.count == ProcessInfo.processInfo.processorCount
            && (0...1).contains(second.total) && second.load1 >= 0
    }
    check("memory sampler reads totals, pressure and swap") {
        let m = MemorySampler().sample()
        return m.total == ProcessInfo.processInfo.physicalMemory && m.used > 0 && m.free > 0 && m.used <= m.total
    }
    check("disk sampler reads capacity and, from the second sample, rates") {
        let s = DiskSampler()
        let first = s.sample()
        s.refreshCapacityNow()
        usleep(50_000)
        let second = s.sample()
        let third = s.sample()  // capacity cached: within 10 s
        return first.total > 0 && first.readRate == 0 && second.readRate >= 0 && second.writeRate >= 0
            && third.total == second.total && DiskSampler.volumeCapacity().total > 0
    }
    check("network sampler reads en* counters and, from the second sample, rates") {
        let s = NetworkSampler()
        let first = s.sample()
        usleep(50_000)
        let second = s.sample()
        return first.downRate == 0 && second.downRate >= 0 && second.totalDown >= first.totalDown
            && second.interfaces.allSatisfy { $0.hasPrefix("en") }
    }

    check("CPU sampler returns an empty sample when the kernel call fails") {
        CPUSampler { _, _, _ in KERN_FAILURE }.sample() == CPUSample()
    }
    check("memory sampler keeps only the total when VM statistics fail") {
        let m = MemorySampler(vmStatistics: { _ in KERN_FAILURE }, sysctlByName: { _, _, _ in 0 }).sample()
        return m.app == 0 && m.free == 0 && m.total == ProcessInfo.processInfo.physicalMemory
    }
    check("memory sampler clamps app memory and ignores an unknown pressure level") {
        let s = MemorySampler(
            vmStatistics: { stats in
                stats.internal_page_count = 10
                stats.purgeable_count = 20
                return KERN_SUCCESS
            },
            sysctlByName: { name, value, _ in
                if name == "kern.memorystatus_vm_pressure_level" { value.storeBytes(of: Int32(3), as: Int32.self) }
                return name == "vm.swapusage" ? -1 : 0
            }
        ).sample()
        return s.app == 0 && s.pressure == .normal && s.swapTotal == 0
    }
    check("disk capacity is zero for a missing volume path") {
        let c = DiskSampler.volumeCapacity(of: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        return c.total == 0 && c.available == 0
    }
    check("disk IO counters are zero when the lookup fails or lacks byte counts") {
        DiskSampler.ioCounters(serviceClass: nil) == (0, 0)
            && DiskSampler.ioCounters(property: "NoSuchProperty") == (0, 0)
            && DiskSampler.byteCounts([:]) == (0, 0)
            && DiskSampler.byteCounts(["Bytes (Read)": NSNumber(value: 5), "Bytes (Write)": NSNumber(value: 7)]) == (5, 7)
    }
    check("network counters handle a failed, unnamed or rejected interface list") {
        let failed = NetworkSampler.counters(nameIndex: { nil }, free: { _ in })
        let list = UnsafeMutablePointer<if_nameindex>.allocate(capacity: 4)
        defer { list.deallocate() }
        let lo = strdup("lo0"), en = strdup("en99")
        defer { free(lo); free(en) }
        list[0] = if_nameindex(if_index: 1, if_name: nil)
        list[1] = if_nameindex(if_index: 1, if_name: lo)
        list[2] = if_nameindex(if_index: 9999, if_name: en)  // no such interface: sysctl fails
        list[3] = if_nameindex(if_index: 0, if_name: nil)
        var freed = false
        let fake = NetworkSampler.counters(nameIndex: { list }, free: { _ in freed = true })
        return failed.names.isEmpty && failed.down == 0 && fake.down == 0 && fake.names.isEmpty && freed
    }

    MainActor.assumeIsolated {
        check("monitor publishes samples, histories and the sample callback") {
            let m = SystemMonitor()
            var samples = 0
            m.onSample = { samples += 1 }
            m.includeAllSensors = true
            m.start(interval: 0.5)
            let got = pump(10) { samples >= 3 }
            m.refreshDiskCapacity()
            m.start(interval: 0.5)  // restarting replaces the timer
            pump(2) { samples >= 4 }
            return got && m.cpuHistory.values.count >= 3 && m.memory.total > 0 && m.disk.total > 0
                && m.smcAvailable
        }
        check("monitor skips a tick while the previous sample is in flight") {
            let m = SystemMonitor()
            var samples = 0
            m.onSample = { samples += 1 }
            m.start(interval: 60)
            m.start(interval: 60)  // second immediate tick lands while the first is in flight
            pump(5) { samples >= 1 }
            pump(0.5) { false }
            return samples == 1
        }
        check("monitor callbacks stop once it is released") {
            var m: SystemMonitor? = SystemMonitor()
            m?.start(interval: 60)
            weak let weakMonitor = m
            m = nil
            pump(1) { false }
            return weakMonitor == nil
        }
    }
}
