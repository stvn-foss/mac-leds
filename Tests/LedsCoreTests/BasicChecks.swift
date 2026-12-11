import Foundation
@testable import LedsCore

/// A check that failed, with where it is written.
struct FailedCheck: Sendable {
    var name: String
    var fileID: String
    var filePath: String
    var line: Int
    var column: Int
}

/// Failed checks since the last `takeFailedChecks()`. Checks run from a main
/// run-loop block, outside the test's task, so failures are collected here
/// (main thread only) and recorded by the test itself.
nonisolated(unsafe) private var failedChecks: [FailedCheck] = []

/// One behavior, arranged/acted/asserted inline.
func check(_ name: String, fileID: String = #fileID, filePath: String = #filePath,
           line: Int = #line, column: Int = #column, _ body: () -> Bool) {
    if !body() {
        failedChecks.append(FailedCheck(name: name, fileID: fileID, filePath: filePath, line: line, column: column))
    }
}

func takeFailedChecks() -> [FailedCheck] {
    defer { failedChecks = [] }
    return failedChecks
}

func floatBytes(_ v: Float) -> [UInt8] {
    let bits = v.bitPattern
    return [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24)]
}

// MARK: HelperCommand


// MARK: SMCValue decoding


// MARK: Layout and helpers



// MARK: FileCleanup (scratch directory only)

func makeFixture() -> (root: URL, cache: URL, outside: URL) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "leds-checks-\(UUID().uuidString)")
    let cache = root.appending(path: "cache")
    let outside = root.appending(path: "outside")
    try? fm.createDirectory(at: cache.appending(path: "app/nested"), withIntermediateDirectories: true)
    try? fm.createDirectory(at: outside, withIntermediateDirectories: true)
    fm.createFile(atPath: cache.appending(path: "app/nested/blob.bin").path, contents: Data(count: 200_000))
    fm.createFile(atPath: cache.appending(path: "old.log").path, contents: Data(count: 50_000))
    fm.createFile(atPath: cache.appending(path: "keep-me").path, contents: Data(count: 10))
    fm.createFile(atPath: outside.appending(path: "precious.txt").path, contents: Data(count: 1_000))
    try? fm.createSymbolicLink(at: cache.appending(path: "link-to-outside"), withDestinationURL: outside)
    let old = Date().addingTimeInterval(-10 * 86_400)
    try? fm.setAttributes([.modificationDate: old], ofItemAtPath: cache.appending(path: "old.log").path)
    return (root, cache, outside)
}

func duBytes(_ url: URL) -> Int64 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
    p.arguments = ["-sk", url.path]
    let out = Pipe()
    p.standardOutput = out
    try? p.run()
    p.waitUntilExit()
    let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (Int64(text.split(separator: "\t").first ?? "") ?? 0) * 1024
}






// MARK: HelperEngine (fake fan hardware)

final class FakeFans: FanHardware {
    var state: [FanInfo] = [
        FanInfo(id: 0, current: 0, minimum: 2317, maximum: 6800, target: 0, isManual: false),
        FanInfo(id: 1, current: 0, minimum: 2317, maximum: 6800, target: 0, isManual: false),
    ]
    var calls: [String] = []
    var failWrites = false

    func fans() -> [FanInfo] { state }
    func setFan(_ id: Int, rpm: Double) throws {
        if failWrites { throw FanError.writeRejected("fake") }
        calls.append("set \(id) \(Int(rpm))")
        state[id].isManual = true
        state[id].target = rpm
    }
    func setFanAuto(_ id: Int) throws {
        calls.append("auto \(id)")
        state[id].isManual = false
    }
    func setAllFansAuto() throws {
        calls.append("autoAll")
        for i in state.indices { state[i].isManual = false }
    }
}

let t0 = Date(timeIntervalSince1970: 1_000_000)










/// Blocks `setFan` until released, to hold the engine's hardware lock.
final class SlowFans: FanHardware, @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    func fans() -> [FanInfo] { [] }
    func setFan(_ id: Int, rpm: Double) throws { entered.signal(); release.wait() }
    func setFanAuto(_ id: Int) throws {}
    func setAllFansAuto() throws {}
}




// MARK: AutomationRules

func memInput(pressure: Int = 1, used: Double = 50, onPressure: Bool = true, lastRun: Date = .distantPast,
              helper: Bool = true, running: Bool = false) -> AutomationRules.MemoryInput {
    .init(enabled: true, helperReady: helper, alreadyRunning: running, lastRun: lastRun, cooldown: 900,
          triggerOnPressure: onPressure, pressureLevel: pressure, usedPercent: used, thresholdPercent: 85)
}


func diskInput(availableGB: Double, total: Int64 = 494_000_000_000, lastRun: Date = .distantPast) -> AutomationRules.DiskInput {
    .init(enabled: true, alreadyRunning: false, hasCategories: true, totalBytes: total,
          availableBytes: Int64(availableGB * 1e9), thresholdGB: 15, lastRun: lastRun)
}


// MARK: Live hardware (skipped where unavailable)


func trigger(enabled: Bool = true, engaged: Bool = false, since: TimeInterval = 600, user: Bool = false,
             temp: Double?, threshold: Double = 80, applying: Bool = false) -> AutomationRules.FanTriggerAction {
    AutomationRules.fanTrigger(.init(
        enabled: enabled, helperReady: true, applying: applying, engaged: engaged,
        engagedAt: Date().addingTimeInterval(-since), userManualMode: user, temperature: temp,
        thresholdCelsius: threshold, minimumHold: 60
    ))
}





func runHelperCommandChecks() {
    check("HelperCommand round-trips every command") {
        let commands: [HelperCommand] = [.ping, .fanSet(id: 1, rpm: 4200), .fanAuto(id: 0), .fanAutoAll, .purge]
        let parsed = commands.map { HelperCommand(line: $0.line) }
        return parsed == commands.map(Optional.some)
    }
    check("HelperCommand rejects unknown verbs") { HelperCommand(line: "RM -rf /") == nil }
    check("HelperCommand rejects extra arguments") { HelperCommand(line: "PURGE now") == nil }
    check("HelperCommand rejects out-of-range fan id") { HelperCommand(line: "FAN_SET 99 3000") == nil }
    check("HelperCommand rejects non-finite rpm") { HelperCommand(line: "FAN_SET 0 nan") == nil }
    check("HelperCommand rejects negative rpm") { HelperCommand(line: "FAN_SET 0 -100") == nil }
}

func runSMCValueDecodingChecks() {
    check("decodes little-endian flt") {
        SMCValue(key: "F0Ac", type: "flt ", bytes: floatBytes(4200)).doubleValue == 4200
    }
    check("decodes signed fixed-point sp78") {
        SMCValue(key: "TC0P", type: "sp78", bytes: [0x2D, 0x80]).doubleValue == 45.5
    }
    check("decodes fpe2 fan speed") {
        SMCValue(key: "F0Ac", type: "fpe2", bytes: [0x41, 0xA0]).doubleValue == 4200
    }
    check("decodes big-endian ui16") {
        SMCValue(key: "F0Fc", type: "ui16", bytes: [0x01, 0x02]).doubleValue == 258
    }
    check("returns nil for unknown type") {
        SMCValue(key: "XXXX", type: "{rev", bytes: [1, 2, 3]).doubleValue == nil
    }
}

func runLayoutAndHelpersChecks() {
    check("fourCC round-trips") { fourCCString(fourCC("F0Md")) == "F0Md" }
    check("SMCKeyData matches kernel struct size (80 bytes)") { SMC.keyDataStride == 80 }
    check("FanInfo fraction is position within range") {
        let fan = FanInfo(id: 0, current: 4558.5, minimum: 2317, maximum: 6800, target: 0, isManual: false)
        return abs(fan.fraction - 0.5) < 0.001
    }
    check("FanInfo fraction clamps below minimum") {
        FanInfo(id: 0, current: 0, minimum: 2317, maximum: 6800, target: 0, isManual: false).fraction == 0
    }
}

func runFileCleanupChecks() {
    check("FileCleanup measure matches du for a directory tree") {
        let f = makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let measured = FileCleanup.allocatedSize(of: f.cache.appending(path: "app"))
        return measured == duBytes(f.cache.appending(path: "app"))
    }
    check("FileCleanup minimumAge counts only old items") {
        let f = makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let m = FileCleanup.measure([f.cache], minimumAge: 3 * 86_400)
        return m.items == 1 && m.readable
    }
    check("FileCleanup removes contents, keeps the directory and excluded names") {
        let f = makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let r = FileCleanup.removeContents(of: [f.cache], minimumAge: 0, excluding: ["keep-me"])
        let left = (try? FileManager.default.contentsOfDirectory(atPath: f.cache.path)) ?? []
        return r.failed == 0 && r.bytes > 250_000 && left == ["keep-me"]
    }
    check("FileCleanup deletes a symlink without touching its target") {
        let f = makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        _ = FileCleanup.removeContents(of: [f.cache], minimumAge: 0)
        return FileManager.default.fileExists(atPath: f.outside.appending(path: "precious.txt").path)
    }
    check("FileCleanup ignores a missing directory") {
        let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        let m = FileCleanup.measure([missing], minimumAge: 0)
        return m.bytes == 0 && m.items == 0 && m.readable
    }
}

func runHelperEngineChecks() {
    check("engine: FAN_SET writes and marks fans forced") {
        let hw = FakeFans()
        let engine = HelperEngine(hardware: hw, now: t0) { 0 }
        let reply = engine.execute(.fanSet(id: 0, rpm: 5450), now: t0)
        return reply == "OK" && engine.fansForcedByUs && hw.calls == ["set 0 5450"]
    }
    check("engine: failed write reports ERR and leaves fans unforced") {
        let hw = FakeFans()
        hw.failWrites = true
        let engine = HelperEngine(hardware: hw, now: t0) { 0 }
        return engine.execute(.fanSet(id: 0, rpm: 5000), now: t0).hasPrefix("ERR") && !engine.fansForcedByUs
    }
    check("engine: watchdog restores auto after silence beyond the limit") {
        let hw = FakeFans()
        var logged: [String] = []
        let engine = HelperEngine(hardware: hw, now: t0, log: { logged.append($0) }) { 0 }
        _ = engine.execute(.fanSet(id: 0, rpm: 6800), now: t0)
        let restored = engine.watchdogTick(now: t0.addingTimeInterval(HelperConstants.watchdogSeconds + 1))
        return restored && !engine.fansForcedByUs && hw.calls.last == "autoAll" && !hw.state[0].isManual
            && logged == ["app stopped checking in; restored automatic fan control"]
    }
    check("engine: watchdog leaves fans alone while the app keeps pinging") {
        let hw = FakeFans()
        let engine = HelperEngine(hardware: hw, now: t0) { 0 }
        _ = engine.execute(.fanSet(id: 0, rpm: 6800), now: t0)
        _ = engine.execute(.ping, now: t0.addingTimeInterval(40))
        let restored = engine.watchdogTick(now: t0.addingTimeInterval(80))
        return !restored && engine.fansForcedByUs && hw.calls == ["set 0 6800"]
    }
    check("engine: watchdog never touches fans another app forced") {
        let hw = FakeFans()
        hw.state[0].isManual = true  // set by e.g. Macs Fan Control, not by us
        let engine = HelperEngine(hardware: hw, now: t0) { 0 }
        return !engine.watchdogTick(now: t0.addingTimeInterval(3600)) && hw.calls.isEmpty
    }
    check("engine: FAN_AUTO on one of two forced fans keeps forced state") {
        let hw = FakeFans()
        let engine = HelperEngine(hardware: hw, now: t0) { 0 }
        _ = engine.execute(.fanSet(id: 0, rpm: 5000), now: t0)
        _ = engine.execute(.fanSet(id: 1, rpm: 5000), now: t0)
        _ = engine.execute(.fanAuto(id: 0), now: t0)
        let stillForced = engine.fansForcedByUs
        _ = engine.execute(.fanAuto(id: 1), now: t0)
        return stillForced && !engine.fansForcedByUs
    }
    check("engine: shutdown restores auto only if we forced fans") {
        let hw = FakeFans()
        let engine = HelperEngine(hardware: hw, now: t0) { 0 }
        engine.shutdown()
        let untouched = hw.calls.isEmpty
        _ = engine.execute(.fanSet(id: 1, rpm: 4000), now: t0)
        engine.shutdown()
        return untouched && hw.calls.last == "autoAll"
    }
    check("engine: forced state is persisted on each change") {
        let hw = FakeFans()
        var persisted: [Bool] = []
        let engine = HelperEngine(hardware: hw, now: t0, persistForced: { persisted.append($0) }) { 0 }
        _ = engine.execute(.fanSet(id: 0, rpm: 5000), now: t0)
        _ = engine.execute(.fanSet(id: 1, rpm: 5000), now: t0)
        _ = engine.execute(.fanAutoAll, now: t0)
        return persisted == [true, false]
    }
    check("engine: restart with fans left forced arms the watchdog") {
        let hw = FakeFans()
        hw.state[0].isManual = true
        let engine = HelperEngine(hardware: hw, now: t0, forcedAtStart: true) { 0 }
        let early = engine.watchdogTick(now: t0.addingTimeInterval(10))
        let late = engine.watchdogTick(now: t0.addingTimeInterval(HelperConstants.watchdogSeconds + 1))
        return !early && late && !hw.state[0].isManual
    }
    check("engine: PING answers while a fan write holds the hardware") {
        let hw = SlowFans()
        let engine = HelperEngine(hardware: hw, now: t0) { 0 }
        DispatchQueue.global().async { _ = engine.execute(.fanSet(id: 0, rpm: 3000), now: t0) }
        hw.entered.wait()
        let answered = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { _ = engine.execute(.ping, now: t0); answered.signal() }
        let ok = answered.wait(timeout: .now() + 1) == .success
        hw.release.signal()
        return ok
    }
    check("engine: a second PURGE is refused while one runs") {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let blockOnce = NSLock()  // held only by the first purge
        var blocked = false
        let engine = HelperEngine(hardware: FakeFans(), now: t0) {
            let first = blockOnce.withLock { defer { blocked = true }; return !blocked }
            if first { entered.signal(); release.wait() }
            return 0
        }
        let first = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { _ = engine.execute(.purge, now: t0); first.signal() }
        entered.wait()
        let second = engine.execute(.purge, now: t0)
        release.signal()
        first.wait()
        return second == "ERR purge already running" && engine.execute(.purge, now: t0) == "OK"
    }
    check("engine: PURGE maps exit status to OK / ERR") {
        let ok = HelperEngine(hardware: FakeFans(), now: t0) { 0 }.execute(.purge, now: t0)
        let bad = HelperEngine(hardware: FakeFans(), now: t0) { 3 }.execute(.purge, now: t0)
        return ok == "OK" && bad == "ERR purge exited 3"
    }
}

func runAutomationRulesChecks() {
    check("rules: memory cleans on pressure Warning") { AutomationRules.shouldCleanMemory(memInput(pressure: 2), now: t0) }
    check("rules: memory idle at Normal pressure") { !AutomationRules.shouldCleanMemory(memInput(pressure: 1), now: t0) }
    check("rules: memory usage trigger fires at threshold") {
        AutomationRules.shouldCleanMemory(memInput(used: 85, onPressure: false), now: t0)
    }
    check("rules: memory usage trigger idle below threshold") {
        !AutomationRules.shouldCleanMemory(memInput(used: 84.9, onPressure: false), now: t0)
    }
    check("rules: memory respects cooldown") {
        !AutomationRules.shouldCleanMemory(memInput(pressure: 4, lastRun: t0.addingTimeInterval(-899)), now: t0)
    }
    check("rules: memory needs the helper") { !AutomationRules.shouldCleanMemory(memInput(pressure: 4, helper: false), now: t0) }
    check("rules: memory never overlaps a running cleanup") {
        !AutomationRules.shouldCleanMemory(memInput(pressure: 4, running: true), now: t0)
    }
    check("rules: disk cleans below threshold") { AutomationRules.shouldCleanDisk(diskInput(availableGB: 14.9), now: t0) }
    check("rules: disk idle at threshold") { !AutomationRules.shouldCleanDisk(diskInput(availableGB: 15), now: t0) }
    check("rules: disk waits 6 h between runs") {
        !AutomationRules.shouldCleanDisk(diskInput(availableGB: 1, lastRun: t0.addingTimeInterval(-6 * 3600 + 1)), now: t0)
    }
    check("rules: disk ignores unread capacity") { !AutomationRules.shouldCleanDisk(diskInput(availableGB: 0, total: 0), now: t0) }
}

func runLiveHardwareChecks() {
    check("DockerSize parses decimal units") { DockerSize.parse("1.5GB") == 1_500_000_000 }
    check("DockerSize parses kB") { DockerSize.parse("512kB") == 512_000 }
    check("DockerSize parses zero") { DockerSize.parse("0B") == 0 }
    check("DockerSize ignores trailing percentage") { DockerSize.parse("2.1GB (45%)") == 2_100_000_000 }
    check("DockerSize rejects garbage") { DockerSize.parse("lots") == nil }
    check("summary sensors keep SoC dies") { TemperatureReader.isSummarySensor("PMU tdie3") }
    check("summary sensors keep NAND") { TemperatureReader.isSummarySensor("NAND CH0 temp") }
    check("summary sensors drop other die sensors") { !TemperatureReader.isSummarySensor("PMU tdev1") }
    check("fan trigger engages at the threshold") { trigger(temp: 80) == .engage }
    check("fan trigger stays idle below the threshold") { trigger(temp: 79) == .none }
    check("fan trigger never overrides a mode the user picked") { trigger(user: true, temp: 95) == .none }
    check("fan trigger waits while a fan command is in flight") { trigger(temp: 95, applying: true) == .none }
    check("fan trigger ignores a missing sensor") { trigger(temp: nil) == .none }
    check("fan trigger holds inside the hysteresis band") { trigger(engaged: true, temp: 76) == .none }
    check("fan trigger releases below threshold minus hysteresis") { trigger(engaged: true, temp: 75) == .release }
    check("fan trigger holds for the minimum time") { trigger(engaged: true, since: 30, temp: 40) == .none }
    check("fan trigger waits out the retry delay after a failed engage") {
        let input = { (retry: TimeInterval) in AutomationRules.FanTriggerInput(
            enabled: true, helperReady: true, applying: false, engaged: false, engagedAt: .distantPast,
            userManualMode: false, temperature: 95, thresholdCelsius: 80, minimumHold: 60,
            retryAfter: Date().addingTimeInterval(retry)
        ) }
        return AutomationRules.fanTrigger(input(30)) == .none && AutomationRules.fanTrigger(input(-1)) == .engage
    }
    check("fan trigger releases when switched off") { trigger(enabled: false, engaged: true, temp: 95) == .release }
    if let smc = try? SMC() {
        check("live: SMC enumerates keys") { smc.keyCount() > 0 }
        let fans = smc.fans()
        if !fans.isEmpty {
            check("live: fan ranges are sane") { fans.allSatisfy { $0.minimum > 0 && $0.maximum > $0.minimum } }
        }
        let reader = TemperatureReader(smc: smc)
        let reading = reader.read(includeAllSensors: false)
        let full = reader.read(includeAllSensors: true)
        func cost(_ all: Bool) -> Double {
            let start = Date()
            for _ in 0..<20 { _ = reader.read(includeAllSensors: all) }
            return Date().timeIntervalSince(start) / 20 * 1000
        }
        print(String(format: "  sensor read cost: summary %.2f ms, all %.2f ms (%d sensors)", cost(false), cost(true), full.sensors.count))
        check("live: summary-only read yields the same groups as a full read") {
            Set(reading.groups.keys) == Set(full.groups.keys) && reading.sensors.isEmpty && !full.sensors.isEmpty
        }
        check("live: CPU temperature within 10–110 °C") {
            guard let t = reading.groups[.cpu] else { return false }
            return (10...110).contains(t)
        }
    }
}
