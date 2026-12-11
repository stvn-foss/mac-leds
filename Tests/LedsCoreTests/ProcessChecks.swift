import Foundation
@testable import LedsCore
import LedsTestSupport

func proc(_ pid: Int32, _ path: String, cpu: UInt64, mem: UInt64 = 0, start: UInt64 = 1, disk: UInt64 = 0) -> ProcessRaw {
    ProcessRaw(pid: pid, startTime: start, name: (path as NSString).lastPathComponent, path: path,
               cpuTimeNs: cpu, footprint: mem, diskBytes: disk)
}

func runProcessChecks() {
    let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    let helper = "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
    let second: UInt64 = 1_000_000_000

    check("grouping: helper app rolls up to the outer bundle") { ProcessGrouping.bundle(of: helper)?.name == "Google Chrome" }
    check("grouping: bundle path stops at the outer .app") {
        ProcessGrouping.bundle(of: helper)?.path == "/Applications/Google Chrome.app"
    }
    check("grouping: plain binary has no bundle") { ProcessGrouping.bundle(of: "/usr/libexec/mds_stores") == nil }

    check("usage: CPU is delta over elapsed, summed per app") {
        let before = [proc(1, chrome, cpu: 0), proc(2, helper, cpu: 0)]
        let after = [proc(1, chrome, cpu: second / 2), proc(2, helper, cpu: second)]
        let apps = ProcessGrouping.usage(current: after, previous: before, elapsedNs: second)
        return apps.count == 1 && abs(apps[0].cpuPercent - 150) < 0.001 && apps[0].processCount == 2
    }
    check("usage: lead pid is the busiest process") {
        let before = [proc(1, chrome, cpu: 0), proc(2, helper, cpu: 0)]
        let after = [proc(1, chrome, cpu: 10), proc(2, helper, cpu: second)]
        return ProcessGrouping.usage(current: after, previous: before, elapsedNs: second).first?.leadPid == 2
    }
    check("usage: a reused pid counts no CPU for its first interval") {
        let before = [proc(7, "/bin/a", cpu: 0, start: 1)]
        let after = [proc(7, "/bin/a", cpu: 50 * second, start: 2)]
        return ProcessGrouping.usage(current: after, previous: before, elapsedNs: second).first?.cpuPercent == 0
    }
    check("usage: a counter going backwards reads zero, not overflow") {
        let apps = ProcessGrouping.usage(current: [proc(3, "/bin/b", cpu: 5)], previous: [proc(3, "/bin/b", cpu: 9)], elapsedNs: second)
        return apps.first?.cpuPercent == 0
    }
    check("usage: footprint sums and disk becomes a rate") {
        let before = [proc(1, chrome, cpu: 0, disk: 0), proc(2, helper, cpu: 0, disk: 0)]
        let after = [proc(1, chrome, cpu: 0, mem: 100, disk: 1000), proc(2, helper, cpu: 0, mem: 50, disk: 1000)]
        let app = ProcessGrouping.usage(current: after, previous: before, elapsedNs: 2 * second).first
        return app?.footprint == 150 && app?.diskRate == 1000
    }
    check("sampler: first sample has no baseline") {
        let s = ProcessSampler(reader: { [proc(1, "/bin/a", cpu: second)] }, clock: { 5 * second })
        return s.sample().first?.cpuPercent == 0
    }
    check("sampler: second sample sorts by CPU") {
        var t: UInt64 = second
        var round: UInt64 = 0
        let s = ProcessSampler(reader: { [proc(1, "/bin/a", cpu: round * second / 10), proc(2, "/bin/b", cpu: round * second)] },
                               clock: { t })
        _ = s.sample()
        t += second; round = 1
        return s.sample().map(\.name) == ["b", "a"]
    }
    check("live: reads own process with a footprint") {
        ProcessSampler.read(getpid()).map { $0.footprint > 0 && $0.path == Bundle.main.executableURL?.resolvingSymlinksInPath().path } ?? false
    }
    let start = Date()
    let all = ProcessSampler.readAll()
    print(String(format: "  process read cost: %.1f ms for %d processes", Date().timeIntervalSince(start) * 1000, all.count))
    check("live: sees more than a handful of processes") { all.count > 10 }
}

func runHelperProcessChecks() {
    check("protocol: PROCS round-trips and takes no arguments") {
        HelperCommand(line: HelperCommand.processes.line) == .processes && HelperCommand(line: "PROCS 1") == nil
    }
    check("protocol: only PROCS gets the large reply limit") {
        HelperConstants.replyLimit(for: .processes) > 1 << 20 && HelperConstants.replyLimit(for: .ping) == 512
    }
    check("engine: PROCS answers with the processes as JSON") {
        let engine = HelperEngine(hardware: SimulatedFans()) { 0 }
        let list = [proc(1, "/usr/sbin/a b", cpu: 5, mem: 7), proc(2, "/x/Y.app/Contents/MacOS/Y", cpu: 9)]
        engine.readProcesses = { list }
        let reply = engine.execute(.processes)
        let decoded = try? JSONDecoder().decode([ProcessRaw].self, from: Data(reply.utf8.dropFirst(3)))
        return reply.hasPrefix("OK [") && decoded == list && !reply.contains("\n")
    }
    check("sampler: a list from the helper replaces the local read") {
        var localReads = 0
        let s = ProcessSampler(reader: { localReads += 1; return [] }, clock: { 1 })
        let apps = s.sample(processes: [proc(1, "/usr/libexec/WindowServer", cpu: 0)])
        return localReads == 0 && apps.map(\.name) == ["WindowServer"]
    }
    check("socket: readLine reassembles a line far larger than one read") {
        var fds: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return false }
        defer { close(fds[0]) }
        let payload = String(repeating: "x", count: 300_000)
        let writer = Thread {
            let bytes = Array((payload + "\n").utf8)
            var sent = 0
            while sent < bytes.count {
                let n = bytes.withUnsafeBufferPointer { write(fds[1], $0.baseAddress! + sent, $0.count - sent) }
                if n <= 0 { break }
                sent += n
            }
            close(fds[1])
        }
        writer.start()
        return HelperSocket.readLine(fds[0], limit: 1 << 20) == payload
    }
}

/// Runs against the scratch daemon started by runHelperDaemonChecks.
func runDaemonProcessChecks(socket path: String) {
    setenv("LEDS_HELPER_SOCKET", path, 1)
    defer { unsetenv("LEDS_HELPER_SOCKET") }
    let list = HelperManager.processes()
    check("helper: daemon sends the full process list in one reply") {
        guard let list else { return false }
        return list.count > 10 && list.contains { $0.pid == getpid() }
    }
}
