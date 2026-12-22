import Foundation
import IOKit
@testable import LedsCore

// Checks that drive LedsCore through injected seams (emulated SMC kernel,
// fake HID API) so hardware-only and root-only paths run unprivileged.

/// Emulates the AppleSMC user client: key info, read, write and key-by-index.
final class FakeSMCKernel {
    var keys: [String: (type: String, bytes: [UInt8])] = [:]
    var order: [String] = []
    /// Key-info result codes to return instead of success (e.g. 7 = error).
    var infoResult: [String: UInt8] = [:]
    var readResult: [String: UInt8] = [:]
    /// Remaining number of writes to reject per key; -1 rejects forever.
    var rejectWrites: [String: Int] = [:]
    var failIndex: Set<Int> = []
    var writes: [String] = []
    var reads: [String] = []
    var infoCalls = 0

    func set(_ key: String, _ type: String, _ bytes: [UInt8]) {
        if keys[key] == nil { order.append(key) }
        keys[key] = (type, bytes)
    }

    func remove(_ key: String) {
        keys[key] = nil
        order.removeAll { $0 == key }
    }

    func bytes(_ key: String) -> [UInt8]? { keys[key]?.bytes }

    func handle(_ input: inout SMCKeyData) throws -> SMCKeyData {
        var out = SMCKeyData()
        let key = fourCCString(input.key)
        switch input.data8 {
        case SMCCommand.keyInfo.rawValue:
            infoCalls += 1
            if let code = infoResult[key] { out.result = code; return out }
            guard let entry = keys[key] else { out.result = 132; return out }
            out.keyInfo.dataSize = UInt32(entry.bytes.count)
            out.keyInfo.dataType = fourCC(entry.type)
        case SMCCommand.readKey.rawValue:
            reads.append(key)
            if let code = readResult[key] { out.result = code; return out }
            let src = keys[key]?.bytes ?? []
            withUnsafeMutableBytes(of: &out.bytes) { buf in
                for (i, b) in src.enumerated() { buf[i] = b }
            }
        case SMCCommand.writeKey.rawValue:
            if let left = rejectWrites[key], left != 0 {
                rejectWrites[key] = left - 1
                out.result = 130
                return out
            }
            let size = Int(input.keyInfo.dataSize)
            let written = withUnsafeBytes(of: input.bytes) { Array($0.prefix(size)) }
            keys[key]?.bytes = written
            writes.append("\(key)=\(written.map(String.init).joined(separator: ","))")
        case SMCCommand.keyFromIndex.rawValue:
            let i = Int(input.data32)
            if failIndex.contains(i) { throw SMCError.callFailed(-1) }
            out.key = fourCC(order[i])
        default:
            out.result = 255
        }
        return out
    }

    func smc() -> SMC { SMC { input in try self.handle(&input) } }
}

func fltBytes(_ v: Float) -> [UInt8] {
    let bits = v.bitPattern
    return [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24)]
}

func ui32Bytes(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

/// Two fans: fan 0 uses `F0Md`, fan 1 the newer `F1md`; `Ftst` override present.
func twoFanKernel(manual0: Bool = false, manual1: Bool = false, override: Bool = true) -> FakeSMCKernel {
    let k = FakeSMCKernel()
    k.set("FNum", "ui8 ", [2])
    for (i, mode, manual) in [(0, "F0Md", manual0), (1, "F1md", manual1)] {
        k.set("F\(i)Ac", "flt ", fltBytes(3000))
        k.set("F\(i)Mn", "flt ", fltBytes(2000))
        k.set("F\(i)Mx", "flt ", fltBytes(6000))
        k.set("F\(i)Tg", "flt ", fltBytes(0))
        k.set(mode, "ui8 ", [manual ? 1 : 0])
    }
    if override { k.set("Ftst", "ui8 ", [0]) }
    return k
}

func throwsError(_ body: () throws -> Void, _ match: (Error) -> Bool) -> Bool {
    do { try body(); return false } catch { return match(error) }
}

// MARK: Fake HID API

func fakeHID(
    services: [String?]?, readings: [String: Double] = [:], createFails: Bool = false
) -> HIDTemperatureSensors? {
    // Each service ref is an NSArray [index, name?] so unnamed sensors stay distinct.
    let refs: [CFTypeRef]? = services.map { names in
        names.enumerated().map { i, name in [i, name ?? NSNull()] as NSArray }
    }
    let api = HIDTemperatureSensors.API(
        createClient: { createFails ? nil : "client" as NSString },
        setMatching: { _, _ in },
        copyServices: { _ in refs },
        productName: { ($0 as? NSArray)?[1] as? String },
        copyEvent: { ref in
            let name = (ref as? NSArray)?[1] as? String ?? "Unknown"
            return readings[name].map { NSNumber(value: $0) }
        },
        temperature: { ($0 as? NSNumber)?.doubleValue ?? 0 }
    )
    return HIDTemperatureSensors(api: api)
}

func runCoreCoverageChecks() {
    // MARK: SMCError

    check("SMCError describes every case") {
        let cases: [SMCError] = [
            .serviceNotFound, .openFailed(1), .callFailed(2), .smcResult(key: "F0Md", code: 130),
            .keyNotFound("ZZZZ"), .unsupportedType("{rev"),
        ]
        return cases.map(\.description) == [
            "AppleSMC service not found", "IOServiceOpen failed (0x00000001)", "SMC call failed (0x00000002)",
            "SMC returned 130 for F0Md", "SMC key ZZZZ not found", "Unsupported SMC data type {rev",
        ]
    }

    // MARK: SMCValue decoding edge cases

    check("SMCValue rejects short buffers for every sized type") {
        ["flt ", "sp78", "fpe2", "ui8 ", "si8 ", "ui16", "ui32"].allSatisfy {
            SMCValue(key: "XXXX", type: $0, bytes: []).doubleValue == nil
        }
    }
    check("SMCValue decodes signed si8") { SMCValue(key: "X", type: "si8 ", bytes: [0xFE]).doubleValue == -2 }
    check("SMCValue decodes unsigned ui8") { SMCValue(key: "X", type: "ui8 ", bytes: [0xFE]).doubleValue == 254 }
    check("SMCValue decodes big-endian ui32") {
        SMCValue(key: "X", type: "ui32", bytes: ui32Bytes(0x0102_0304)).doubleValue == 0x0102_0304
    }

    // MARK: SMC opening

    check("SMC init throws serviceNotFound for a missing service") {
        throwsError({ _ = try SMC(serviceName: "NoSuchService-\(UUID().uuidString)") }) {
            if case SMCError.serviceNotFound = $0 { return true } else { return false }
        }
    }
    check("SMC open throws openFailed for an invalid service") {
        throwsError({ _ = try SMC.open(0) }) {
            if case SMCError.openFailed = $0 { return true } else { return false }
        }
    }
    check("SMC kernel call throws callFailed on an invalid connection") {
        var input = SMCKeyData()
        return throwsError({ _ = try SMC.callKernel(0, &input) }) {
            if case SMCError.callFailed = $0 { return true } else { return false }
        }
    }

    // MARK: SMC read / write through the emulated kernel

    check("SMC read maps result 132 to keyNotFound") {
        let smc = FakeSMCKernel().smc()
        return throwsError({ _ = try smc.read("ZZZZ") }) {
            if case SMCError.keyNotFound("ZZZZ") = $0 { return true } else { return false }
        }
    }
    check("SMC read maps other key-info results to smcResult") {
        let k = FakeSMCKernel()
        k.set("TC0P", "sp78", [0x2D, 0])
        k.infoResult["TC0P"] = 7
        let smc = k.smc()
        return throwsError({ _ = try smc.read("TC0P") }) {
            if case SMCError.smcResult(key: "TC0P", code: 7) = $0 { return true } else { return false }
        }
    }
    check("SMC read surfaces a failed read result") {
        let k = FakeSMCKernel()
        k.set("TC0P", "sp78", [0x2D, 0])
        k.readResult["TC0P"] = 9
        let smc = k.smc()
        return throwsError({ _ = try smc.read("TC0P") }) {
            if case SMCError.smcResult(key: "TC0P", code: 9) = $0 { return true } else { return false }
        }
    }
    check("SMC caches key info across reads") {
        let k = FakeSMCKernel()
        k.set("TC0P", "sp78", [0x2D, 0x80])
        let smc = k.smc()
        let first = smc.readDouble("TC0P")
        let second = smc.readDouble("TC0P")
        return first == 45.5 && second == 45.5 && k.infoCalls == 1
    }
    check("SMC write sends bytes truncated to the key size") {
        let k = FakeSMCKernel()
        k.set("Ftst", "ui8 ", [0])
        try? k.smc().write("Ftst", bytes: [1, 9, 9])
        return k.writes == ["Ftst=1"]
    }
    check("SMC write surfaces a rejected write") {
        let k = FakeSMCKernel()
        k.set("Ftst", "ui8 ", [0])
        k.rejectWrites["Ftst"] = -1
        let smc = k.smc()
        return throwsError({ try smc.write("Ftst", bytes: [1]) }) {
            if case SMCError.smcResult(key: "Ftst", code: 130) = $0 { return true } else { return false }
        }
    }
    check("SMC write(value:) encodes flt") {
        let k = FakeSMCKernel()
        k.set("F0Tg", "flt ", fltBytes(0))
        let smc = k.smc()
        try? smc.write("F0Tg", value: 4200)
        return smc.readDouble("F0Tg") == 4200
    }
    check("SMC write(value:) encodes and clamps fpe2") {
        let k = FakeSMCKernel()
        k.set("F0Tg", "fpe2", [0, 0])
        let smc = k.smc()
        try? smc.write("F0Tg", value: 4200)
        let normal = smc.readDouble("F0Tg")
        try? smc.write("F0Tg", value: 99_999)
        return normal == 4200 && smc.readDouble("F0Tg") == 16383
    }
    check("SMC write(value:) encodes and clamps ui8") {
        let k = FakeSMCKernel()
        k.set("F0Md", "ui8 ", [0])
        let smc = k.smc()
        try? smc.write("F0Md", value: 300)
        let high = smc.readDouble("F0Md")
        try? smc.write("F0Md", value: -5)
        return high == 255 && smc.readDouble("F0Md") == 0
    }
    check("SMC write(value:) rejects unsupported types") {
        let k = FakeSMCKernel()
        k.set("REV ", "{rev", [1, 2, 3])
        let smc = k.smc()
        return throwsError({ try smc.write("REV ", value: 1) }) {
            if case SMCError.unsupportedType("{rev") = $0 { return true } else { return false }
        }
    }
    check("SMC allKeys skips indices the kernel fails on") {
        let k = FakeSMCKernel()
        k.set("#KEY", "ui32", ui32Bytes(3))
        k.set("TC0P", "sp78", [0, 0])
        k.set("F0Ac", "flt ", fltBytes(0))
        k.failIndex = [1]
        let smc = k.smc()
        return smc.keyCount() == 3 && smc.allKeys() == ["#KEY", "F0Ac"]
    }
    check("SMC fanCount is zero without FNum") { FakeSMCKernel().smc().fanCount() == 0 }
    check("SMC keyCount is zero without #KEY") { FakeSMCKernel().smc().keyCount() == 0 }

    // MARK: Fans

    check("FanError describes both cases") {
        FanError.noSuchFan(3).description == "Fan 3 does not exist"
            && FanError.writeRejected("x").description == "SMC rejected fan write: x"
    }
    check("fans() reads both mode-key spellings") {
        let k = twoFanKernel(manual1: true)
        let fans = k.smc().fans()
        return fans.count == 2 && !fans[0].isManual && fans[1].isManual && fans[0].maximum == 6000
    }
    check("fans() drops a fan without a speed and defaults missing limits") {
        let k = twoFanKernel()
        k.remove("F0Ac")
        ["F1Mn", "F1Mx", "F1Tg", "F1md"].forEach(k.remove)
        let fans = k.smc().fans()
        return fans == [FanInfo(id: 1, current: 3000, minimum: 0, maximum: 0, target: 0, isManual: false)]
    }
    check("FanInfo fraction is zero for an empty range") {
        FanInfo(id: 0, current: 10, minimum: 5, maximum: 5, target: 0, isManual: false).fraction == 0
    }
    check("setFan rejects a fan id out of range") {
        let smc = twoFanKernel().smc()
        return throwsError({ try smc.setFan(2, rpm: 3000) }) {
            if case FanError.noSuchFan(2) = $0 { return true } else { return false }
        } && throwsError({ try smc.setFan(-1, rpm: 3000) }) { $0 is FanError }
    }
    check("setFan fails without a mode key") {
        let k = twoFanKernel()
        k.remove("F0Md")
        let smc = k.smc()
        return throwsError({ try smc.setFan(0, rpm: 3000) }) {
            if case FanError.writeRejected("no mode key for fan 0") = $0 { return true } else { return false }
        }
    }
    check("setFan raises the override, forces the mode and clamps to max") {
        let k = twoFanKernel()
        try? k.smc().setFan(0, rpm: 9000, timeout: 1, retryDelay: 0)
        return k.writes == ["Ftst=1", "F0Md=1", "F0Tg=\(fltBytes(6000).map(String.init).joined(separator: ","))"]
    }
    check("fan mode key is probed once, then cached") {
        let k = twoFanKernel()
        k.remove("F0Md")
        k.set("F0md", "ui8 ", [0])
        let smc = k.smc()
        _ = smc.fans()
        k.reads.removeAll()
        _ = smc.fans()
        // Second pass reads each mode key once to get its value, never probes F0Md again.
        return smc.modeKey(0) == "F0md" && !k.reads.contains("F0Md") && k.reads.filter { $0 == "F0md" }.count == 1
    }
    check("setFan refuses without readable limits and writes nothing") {
        let k = twoFanKernel(override: false)
        k.remove("F0Mn")
        k.remove("F0Mx")
        let threw = (try? k.smc().setFan(0, rpm: 0, timeout: 1, retryDelay: 0)) == nil
        return threw && k.writes.isEmpty
    }
    check("setFan clamps up to the firmware minimum") {
        let k = twoFanKernel()
        let smc = k.smc()
        try? smc.setFan(0, rpm: 100, timeout: 1, retryDelay: 0)
        return smc.readDouble("F0Tg") == 2000
    }
    check("setFan retries while the SMC refuses the mode hand-over") {
        let k = twoFanKernel()
        k.rejectWrites["F0Md"] = 2
        let smc = k.smc()
        let ok = (try? smc.setFan(0, rpm: 3000, timeout: 5, retryDelay: 0)) != nil
        return ok && smc.readDouble("F0Md") == 1
    }
    check("setFan gives up after the timeout and lowers the override") {
        let k = twoFanKernel()
        k.rejectWrites["F0Md"] = -1
        let smc = k.smc()
        let threw = throwsError({ try smc.setFan(0, rpm: 3000, timeout: 0, retryDelay: 0) }) {
            if case FanError.writeRejected = $0 { return true } else { return false }
        }
        return threw && k.writes == ["Ftst=1", "Ftst=0"]
    }
    check("setFan keeps the override raised when another fan is manual") {
        let k = twoFanKernel(manual1: true)
        k.rejectWrites["F0Md"] = -1
        _ = try? k.smc().setFan(0, rpm: 3000, timeout: 0, retryDelay: 0)
        return k.writes == ["Ftst=1"]
    }
    check("public setFan forwards with the default timeout") {
        let k = twoFanKernel()
        try? k.smc().setFan(0, rpm: 3000)
        return k.writes.contains("F0Md=1")
    }
    check("setFanAuto rejects a fan id out of range") {
        let smc = twoFanKernel().smc()
        return throwsError({ try smc.setFanAuto(5) }) { $0 is FanError }
            && throwsError({ try smc.setFanAuto(-1) }) { $0 is FanError }
    }
    check("setFanAuto releases a manual fan and the override") {
        let k = twoFanKernel(manual0: true)
        try? k.smc().setFanAuto(0)
        return k.writes == ["F0Md=0", "Ftst=0"]
    }
    check("setFanAuto skips the mode write for a fan already in auto") {
        let k = twoFanKernel(manual1: true)
        try? k.smc().setFanAuto(0)
        return k.writes.isEmpty
    }
    check("setFanAuto works without an override key or mode key") {
        let k = twoFanKernel(manual0: true, override: false)
        try? k.smc().setFanAuto(0)
        k.remove("F1md")
        try? k.smc().setFanAuto(1)
        return k.writes == ["F0Md=0"]
    }
    check("setAllFansAuto releases every manual fan and the override") {
        let k = twoFanKernel(manual0: true, manual1: true)
        try? k.smc().setAllFansAuto()
        return k.writes == ["F0Md=0", "F1md=0", "Ftst=0"]
    }
    check("setAllFansAuto skips fans without a mode key and needs no override") {
        let k = twoFanKernel(manual1: true, override: false)
        k.remove("F0Md")
        try? k.smc().setAllFansAuto()
        return k.writes == ["F1md=0"]
    }
    check("setAllFansAuto rethrows when a fan stays manual") {
        let k = twoFanKernel(manual0: true, manual1: true)
        k.rejectWrites["F0Md"] = -1
        k.rejectWrites["F1md"] = -1
        let smc = k.smc()
        let threw = throwsError({ try smc.setAllFansAuto() }) {
            if case SMCError.smcResult(key: "F0Md", code: 130) = $0 { return true } else { return false }
        }
        return threw && k.writes == ["Ftst=0"]
    }
    check("setAllFansAuto tolerates a failed write once no fan reads as manual") {
        let k = twoFanKernel(manual0: true)
        k.rejectWrites["F0Md"] = -1
        k.remove("F0Ac")  // fan 0 no longer reports a speed, so fans() lists nothing manual
        let ok = (try? k.smc().setAllFansAuto()) != nil
        return ok && k.writes == ["Ftst=0"]
    }

    // MARK: HelperProtocol / HelperEngine

    check("HelperConstants socketPath honors the test override") {
        unsetenv("LEDS_HELPER_SOCKET")
        let fallback = HelperConstants.socketPath
        setenv("LEDS_HELPER_SOCKET", "/tmp/leds-test.sock", 1)
        defer { unsetenv("LEDS_HELPER_SOCKET") }
        return fallback == HelperConstants.defaultSocketPath && HelperConstants.socketPath == "/tmp/leds-test.sock"
    }
    check("HelperCommand rejects an empty line") { HelperCommand(line: "  ") == nil }
    check("HelperCommand rejects a bad FAN_AUTO id") {
        HelperCommand(line: "FAN_AUTO x") == nil && HelperCommand(line: "FAN_AUTO 16") == nil
    }
    check("HelperCommand rejects a non-numeric FAN_SET") {
        HelperCommand(line: "FAN_SET a 1") == nil && HelperCommand(line: "FAN_SET 0 b") == nil
            && HelperCommand(line: "FAN_SET 0 20001") == nil
    }
    check("engine: FAN_AUTO_ALL clears the forced state") {
        let hw = FakeFans()
        let engine = HelperEngine(hardware: hw, now: t0) { 0 }
        _ = engine.execute(.fanSet(id: 0, rpm: 5000), now: t0)
        let reply = engine.execute(.fanAutoAll, now: t0)
        return reply == "OK" && !engine.fansForcedByUs && hw.calls.last == "autoAll"
    }
    check("engine: a throwing purge reports ERR") {
        struct Boom: Error {}
        return HelperEngine(hardware: FakeFans(), now: t0) { throw Boom() }.execute(.purge, now: t0).hasPrefix("ERR")
    }
    check("engine: default clocks are usable") {
        let engine = HelperEngine(hardware: FakeFans()) { 0 }
        return engine.execute(.ping) == "OK \(HelperConstants.version)" && !engine.watchdogTick()
    }
    check("SMC conforms to FanHardware") { (twoFanKernel().smc() as FanHardware).fans().count == 2 }

    // MARK: DockerSize

    check("DockerSize rejects empty text") { DockerSize.parse("") == nil }
    check("DockerSize rejects a non-numeric size") { DockerSize.parse("abcGB") == nil }
    check("DockerSize rejects a negative size") { DockerSize.parse("-1GB") == nil }
    check("DockerSize parses every unit") {
        DockerSize.parse("2TB") == 2_000_000_000_000 && DockerSize.parse("3MB") == 3_000_000
            && DockerSize.parse("4KB") == 4_000 && DockerSize.parse("7B") == 7
    }

    // MARK: Temperatures

    check("TemperatureGroup ids and titles") {
        TemperatureGroup.allCases.map(\.id) == ["cpu", "gpu", "soc", "ssd", "battery"]
            && TemperatureGroup.allCases.map(\.title) == ["CPU", "GPU", "SoC die", "SSD", "Battery"]
    }
    check("TemperatureReading equality compares groups, max and sensors") {
        var a = TemperatureReading()
        a.groups[.cpu] = 50
        a.sensors = [("x", 1)]
        var b = a
        let equal = a == b
        b.sensors = [("x", 2)]
        let valueDiffers = a != b
        b = a
        b.sensors = [("y", 1)]
        let nameDiffers = a != b
        b = a
        b.cpuMax = 60
        return equal && valueDiffers && nameDiffers && a != b
    }
    check("probeValue formats present groups and dashes missing ones") {
        var r = TemperatureReading()
        r.groups[.cpu] = 45.25
        return r.probeValue(.cpu) == "45.2" || r.probeValue(.cpu) == "45.3" ? r.probeValue(.gpu) == "-" : false
    }
    check("engine: watchdog restore works with the default logger") {
        let engine = HelperEngine(hardware: FakeFans(), now: t0) { 0 }
        _ = engine.execute(.fanSet(id: 0, rpm: 5000), now: t0)
        return engine.watchdogTick(now: t0.addingTimeInterval(HelperConstants.watchdogSeconds + 1))
    }
    check("summary sensors keep battery") { TemperatureReader.isSummarySensor("gas gauge battery") }

    check("reader groups Apple Silicon keys and filters invalid values") {
        let k = FakeSMCKernel()
        k.set("#KEY", "ui32", ui32Bytes(6))
        k.set("Tp01", "flt ", fltBytes(50))
        k.set("Te05", "flt ", fltBytes(70))
        k.set("Tg0f", "flt ", fltBytes(40))
        k.set("TB0T", "flt ", fltBytes(30))
        k.set("Tp09", "flt ", fltBytes(0))  // powered-down core: dropped
        let reader = TemperatureReader(smc: k.smc(), hid: nil)
        let summary = reader.read(includeAllSensors: false)
        let full = reader.read(includeAllSensors: true)
        return summary.groups == [.cpu: 60, .gpu: 40, .battery: 30] && summary.cpuMax == 70
            && summary.sensors.isEmpty && full.sensors.map(\.name) == ["SMC Tp01", "SMC Te05", "SMC Tg0f", "SMC TB0T"]
    }
    check("reader groups Intel keys") {
        let k = FakeSMCKernel()
        k.set("#KEY", "ui32", ui32Bytes(5))
        k.set("TC0P", "sp78", [60, 0])
        k.set("TC2C", "sp78", [80, 0])
        k.set("TG0P", "sp78", [55, 0])
        k.set("TA0P", "sp78", [30, 0])  // ambient: neither CPU nor GPU
        k.set("TB0T", "sp78", [200, 0])  // out of range: dropped
        let r = TemperatureReader(smc: k.smc(), hid: nil).read(includeAllSensors: false)
        return r.groups == [.cpu: 70, .gpu: 55] && r.cpuMax == 80
    }
    check("reader with no sources is empty") {
        TemperatureReader(smc: nil, hid: nil).read(includeAllSensors: true) == TemperatureReading()
    }
    check("reader takes SoC, SSD and battery from HID, overriding SMC battery") {
        let k = FakeSMCKernel()
        k.set("#KEY", "ui32", ui32Bytes(2))
        k.set("TB0T", "flt ", fltBytes(30))
        let hid = fakeHID(
            services: ["PMU tdie1", "PMU tdie2", "NAND CH0 temp", "gas gauge battery", "PMU tdev1"],
            readings: ["PMU tdie1": 45, "PMU tdie2": 52, "NAND CH0 temp": 38, "gas gauge battery": 31, "PMU tdev1": 40]
        )
        let reader = TemperatureReader(smc: k.smc(), hid: hid)
        let summary = reader.read(includeAllSensors: false)
        let full = reader.read(includeAllSensors: true)
        return summary.groups[.soc] == 52 && summary.groups[.ssd] == 38 && summary.groups[.battery] == 31
            && summary.sensors.isEmpty
            && full.sensors.map(\.name) == ["gas gauge battery", "NAND CH0 temp", "PMU tdev1", "PMU tdie1", "PMU tdie2", "SMC TB0T"]
    }
    check("reader limited to groups reads only those groups") {
        let k = FakeSMCKernel()
        k.set("#KEY", "ui32", ui32Bytes(1))
        k.set("TB0T", "flt ", fltBytes(30))
        let hid = fakeHID(
            services: ["PMU tdie1", "NAND CH0 temp", "gas gauge battery"],
            readings: ["PMU tdie1": 45, "NAND CH0 temp": 38, "gas gauge battery": 31]
        )
        let r = TemperatureReader(smc: k.smc(), hid: hid).read(includeAllSensors: false, groups: [.ssd])
        return r.groups == [.ssd: 38] && r.cpuMax == nil
    }
    check("reader leaves SSD and battery unset when HID lacks them") {
        let r = TemperatureReader(smc: nil, hid: fakeHID(services: ["PMU tdie1"], readings: ["PMU tdie1": 45]))
            .read(includeAllSensors: false)
        return r.groups == [.soc: 45]
    }
    check("public reader init wires the real HID sensors") {
        TemperatureReader(smc: nil).read(includeAllSensors: false).groups[.cpu] == nil
    }

    // MARK: HID sensors

    check("HID loadAPI fails for a library without the symbols") {
        HIDTemperatureSensors.loadAPI(library: "/nonexistent/\(UUID().uuidString)") == nil
            && HIDTemperatureSensors.loadAPI(library: "/usr/lib/libSystem.B.dylib") == nil
    }
    check("HID init fails for a library without the symbols") {
        HIDTemperatureSensors(library: "/nonexistent/\(UUID().uuidString)") == nil
    }
    check("HID init fails when no client can be created") { fakeHID(services: [], createFails: true) == nil }
    check("HID without a service list reads nothing") { fakeHID(services: nil)?.read() == [:] }
    check("HID names unnamed sensors Unknown") {
        fakeHID(services: [nil], readings: ["Unknown": 40])?.read() == ["Unknown": 40]
    }
    check("HID averages duplicates and drops silent or bogus sensors") {
        let hid = fakeHID(
            services: ["die", "die", "off", "hot", "gone"],
            readings: ["die": 40, "off": 0.5, "hot": 200]
        )
        return hid?.read() == ["die": 40]
    }
    check("HID read applies the name filter") {
        let hid = fakeHID(services: ["a", "b"], readings: ["a": 10, "b": 20])
        return hid?.read(where: { $0 == "b" }) == ["b": 20]
    }

    // MARK: FileCleanup failure paths

    check("FileCleanup measure flags an unlistable directory") {
        let f = makeFixture()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.cache.path)
            try? FileManager.default.removeItem(at: f.root)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: f.cache.path)
        let m = FileCleanup.measure([f.cache], minimumAge: 0)
        let r = FileCleanup.removeContents(of: [f.cache], minimumAge: 0)
        return !m.readable && r == FileCleanup.Removal(bytes: 0, failed: 0)
    }
    check("FileCleanup counts a partially removed directory as failed") {
        let f = makeFixture()
        let locked = f.cache.appending(path: "app/nested")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: f.root)
        }
        FileManager.default.createFile(atPath: f.cache.appending(path: "app/loose.bin").path, contents: Data(count: 100_000))
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let before = FileCleanup.allocatedSize(of: f.cache.appending(path: "app"))
        let r = FileCleanup.removeContents(of: [f.cache], minimumAge: 0)
        let after = FileCleanup.allocatedSize(of: f.cache.appending(path: "app"))
        return r.failed == 1 && after > 0 && after < before
    }
    check("FileCleanup counts a vanished item as fully freed") {
        let f = makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        // A dangling symlink cannot be measured but is still listed and removed.
        try? FileManager.default.createSymbolicLink(atPath: f.cache.appending(path: "dangling").path, withDestinationPath: "/nonexistent")
        return FileCleanup.allocatedSize(of: f.cache.appending(path: "dangling")) == 0
            && FileCleanup.allocatedSize(of: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")) == 0
    }
    check("FileCleanup sizes a tree with an unreadable subdirectory") {
        let f = makeFixture()
        let locked = f.cache.appending(path: "app/nested")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: f.root)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        return FileCleanup.allocatedSize(of: f.cache.appending(path: "app")) >= 0
    }
    check("FileCleanup sizes a device node as zero") { FileCleanup.allocatedSize(of: URL(fileURLWithPath: "/dev/null")) == 0 }
    check("FileCleanup keeps an old folder that holds a recent file") {
        let dir = FileManager.default.temporaryDirectory.appending(path: "leds-age-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = Date().addingTimeInterval(-10 * 86_400)
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appending(path: "stale/deep"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: dir.appending(path: "live/deep"), withIntermediateDirectories: true)
        fm.createFile(atPath: dir.appending(path: "stale/deep/a").path, contents: Data("x".utf8))
        fm.createFile(atPath: dir.appending(path: "live/deep/a").path, contents: Data("x".utf8))
        // Age everything except the file inside "live", children before parents.
        for path in ["stale/deep/a", "stale/deep", "stale", "live/deep", "live"] {
            try? fm.setAttributes([.modificationDate: old], ofItemAtPath: dir.appending(path: path).path)
        }
        let r = FileCleanup.removeContents(of: [dir], minimumAge: 3 * 86_400)
        return r.failed == 0 && !fm.fileExists(atPath: dir.appending(path: "stale").path)
            && fm.fileExists(atPath: dir.appending(path: "live/deep/a").path)
    }
    check("FileCleanup age walk does not follow a symbolic link to a recent folder") {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "leds-link-\(UUID().uuidString)")
        let outside = fm.temporaryDirectory.appending(path: "leds-link-target-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: dir)
            try? fm.removeItem(at: outside)
        }
        try? fm.createDirectory(at: dir.appending(path: "stale"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: outside, withIntermediateDirectories: true)
        fm.createFile(atPath: outside.appending(path: "fresh").path, contents: Data("x".utf8))
        let link = dir.appending(path: "stale/link")
        try? fm.createSymbolicLink(at: link, withDestinationURL: outside)
        // setAttributes follows links, so the link's own date needs lutimes.
        let old = Date().addingTimeInterval(-10 * 86_400).timeIntervalSince1970
        var times = [timeval(tv_sec: Int(old), tv_usec: 0), timeval(tv_sec: Int(old), tv_usec: 0)]
        let aged = lutimes(link.path, &times) == 0
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: old)], ofItemAtPath: dir.appending(path: "stale").path)
        let r = FileCleanup.removeContents(of: [dir], minimumAge: 3 * 86_400)
        return aged && r.failed == 0 && !fm.fileExists(atPath: dir.appending(path: "stale").path)
            && fm.fileExists(atPath: outside.appending(path: "fresh").path)
    }
    check("FileCleanup treats an item without a date as old") {
        FileCleanup.eligible(URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), minimumAge: 1, now: Date())
    }
}

func runFormatChecks() {
    check("Format percent rounds") { Format.percent(0.456) == "46%" }
    check("Format memory uses binary units") {
        Format.memory(512) == "512 B" && Format.memory(1536) == "1.5 KB" && Format.memory(Int64(200) << 30) == "200 GB"
    }
    check("Format file uses decimal units and caps at TB") {
        Format.file(13_900_000_000) == "13.9 GB" && Format.file(Int64(5_000_000_000_000_000)) == "5000 TB"
    }
    check("Format rate and compactBytes") {
        Format.rate(1_400_000) == "1.4 MB/s" && Format.compactBytes(-5, decimals: true) == "0 B"
            && Format.compactBytes(12_400_000, decimals: true) == "12 MB" && Format.compactBytes(1_400_000, decimals: false) == "1 MB"
            && Format.compactBytes(5e18, decimals: true) == "5000000 TB"
    }
    check("Format menuRate") {
        Format.menuRate(812_000) == "812K" && Format.menuRate(1_400_000) == "1.4M" && Format.menuRate(12_000_000) == "12M"
            && Format.menuRate(5e15) == "5000000G"
    }
    check("Format temperature in both units") {
        Format.temperature(nil, unit: .celsius) == "—" && Format.temperature(45.4, unit: .celsius) == "45°C"
            && Format.temperature(100, unit: .fahrenheit) == "212°F" && Format.temperature(45, unit: .fahrenheit, withUnit: false) == "113°"
    }
    check("TemperatureUnit ids and symbols") {
        TemperatureUnit.allCases.map(\.id) == ["celsius", "fahrenheit"] && TemperatureUnit.allCases.map(\.symbol) == ["°C", "°F"]
    }
    check("Format fan speeds") { Format.fanSpeed(0.5) == "Off" && Format.fanSpeed(2317.4) == "2317 rpm" }
    check("Format time is non-empty") { !Format.time(Date(timeIntervalSince1970: 0)).isEmpty }
}

func runAppValueChecks() {
    check("CPUState matches Darwin CPU_STATE_*") {
        [CPUState.user, CPUState.system, CPUState.idle, CPUState.nice]
            == [Int(CPU_STATE_USER), Int(CPU_STATE_SYSTEM), Int(CPU_STATE_IDLE), Int(CPU_STATE_NICE)]
    }
    check("CPU ticks give per-core and total usage, across a counter wrap") {
        var s = CPUSample()
        s.applyTicks(current: [[30, 10, 60, 0], [5, 0, 0, 5]], previous: [[0, 0, 0, 0], [UInt32.max - 4, 0, 0, 0]])
        return s.perCore == [0.4, 1] && abs(s.user - 45.0 / 115) < 1e-9 && abs(s.system - 10.0 / 115) < 1e-9
            && abs(s.total - 55.0 / 115) < 1e-9
    }
    check("CPU ticks ignore a core-count change and idle intervals") {
        var changed = CPUSample()
        changed.applyTicks(current: [[1, 1, 1, 1]], previous: [])
        var idle = CPUSample()
        idle.applyTicks(current: [[0, 0, 0, 0]], previous: [[0, 0, 0, 0]])
        return changed == CPUSample() && idle.perCore == [0] && idle.user == 0
    }
    check("CPU total is capped at 1") {
        var s = CPUSample()
        s.user = 0.8
        s.system = 0.5
        return s.total == 1 && s.load1 == 0 && s.load5 == 0 && s.load15 == 0
    }
    check("MemoryPressure titles") {
        [MemoryPressure.normal, .warning, .critical].map(\.title) == ["Normal", "Warning", "Critical"]
    }
    check("MemorySample used and fraction") {
        var m = MemorySample()
        let empty = m.usedFraction == 0
        m.total = 100
        m.app = 20; m.wired = 10; m.compressed = 20; m.cached = 5; m.free = 5; m.swapUsed = 1; m.swapTotal = 2
        return empty && m.used == 50 && m.usedFraction == 0.5 && m.pressure == .normal
    }
    check("DiskSample used never goes negative") {
        var d = DiskSample(total: 100, available: 25)
        d.readRate = 1; d.writeRate = 2
        return d.used == 75 && d.usedFraction == 0.75 && DiskSample(total: 0, available: 5).used == 0
            && DiskSample().usedFraction == 0
    }
    check("NetworkSample defaults") {
        var n = NetworkSample()
        n.downRate = 1; n.upRate = 2; n.totalDown = 3; n.totalUp = 4; n.interfaces = ["en0"]
        return n != NetworkSample()
    }
    check("History keeps the newest values up to capacity") {
        var h = History(capacity: 3)
        for v in 1...5 { h.append(Double(v)) }
        return h.values == [3, 4, 5] && h.capacity == 3 && History().capacity == 60
    }
    check("HelperError descriptions") {
        [HelperError.notRunning, .io("x"), .rejected("y"), .installFailed("z")].map(\.errorDescription) == [
            "The privileged helper is not installed or not running.", "Helper communication failed: x",
            "Helper refused the request: y", "z",
        ]
    }
    check("HelperState titles") {
        [HelperState.unknown, .notInstalled, .outdated(installed: 1), .running, .unresponsive].map(\.title)
            == ["Checking…", "Not installed", "Outdated (v1)", "Running", "Not responding"]
    }
    check("shellQuote escapes single quotes") { shellQuote("it's") == #"'it'\''s'"# }
    check("FanMode ids and titles") {
        FanMode.allCases.map(\.id) == ["auto", "boost", "max", "custom"]
            && FanMode.allCases.map(\.title) == ["Auto", "Boost", "Max", "Custom"]
    }
    check("FanMode target RPM per mode") {
        let fan = FanInfo(id: 0, current: 0, minimum: 2000, maximum: 6000, target: 2500, isManual: false)
        return FanMode.allCases.map { $0.targetRPM(for: fan, boostPercent: 50, customRPM: 4321) } == [2500, 4000, 6000, 4321]
    }
    check("Docker reclaimable sums build cache and dangling images") {
        let r = DockerSize.reclaimable(df: "Images\t1GB\nBuild Cache\t2.5GB (40%)", dangling: "100MB\n200MB\n")
        return r.bytes == 2_800_000_000 && r.items == 2
    }
    check("Docker reclaimable is zero without a build cache line") {
        DockerSize.reclaimable(df: "Images\t1GB", dangling: "").bytes == 0
    }
}
