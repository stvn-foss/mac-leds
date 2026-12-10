import Foundation
import IOKit

/// Errors surfaced by the AppleSMC user client.
public enum SMCError: Error, CustomStringConvertible {
    case serviceNotFound
    case openFailed(kern_return_t)
    case callFailed(kern_return_t)
    case smcResult(key: String, code: UInt8)
    case keyNotFound(String)
    case unsupportedType(String)

    public var description: String {
        switch self {
        case .serviceNotFound: return "AppleSMC service not found"
        case .openFailed(let kr): return "IOServiceOpen failed (\(String(format: "0x%08x", kr)))"
        case .callFailed(let kr): return "SMC call failed (\(String(format: "0x%08x", kr)))"
        case .smcResult(let key, let code): return "SMC returned \(code) for \(key)"
        case .keyNotFound(let key): return "SMC key \(key) not found"
        case .unsupportedType(let t): return "Unsupported SMC data type \(t)"
        }
    }
}

/// Mirrors the kernel's SMCKeyData_t (80 bytes). Swift places the next field
/// right after a nested struct's *size* (not stride), so explicit padding keeps
/// offsets identical to the C layout.
struct SMCKeyData {
    typealias Bytes = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    )
    struct Vers { var major: UInt8 = 0; var minor: UInt8 = 0; var build: UInt8 = 0; var reserved: UInt8 = 0; var release: UInt16 = 0 }
    struct PLimit { var version: UInt16 = 0; var length: UInt16 = 0; var cpu: UInt32 = 0; var gpu: UInt32 = 0; var mem: UInt32 = 0 }
    struct KeyInfo { var dataSize: UInt32 = 0; var dataType: UInt32 = 0; var dataAttributes: UInt8 = 0 }

    var key: UInt32 = 0
    var vers = Vers()
    var pLimit = PLimit()
    var keyInfo = KeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: Bytes = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

enum SMCCommand: UInt8 {
    case readKey = 5
    case writeKey = 6
    case keyFromIndex = 8
    case keyInfo = 9
}

/// Raw value read from an SMC key.
public struct SMCValue {
    public let key: String
    public let type: String
    public let bytes: [UInt8]

    public init(key: String, type: String, bytes: [UInt8]) {
        self.key = key
        self.type = type
        self.bytes = bytes
    }

    /// Decodes the numeric types used for temperatures, fans and counters.
    public var doubleValue: Double? {
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            return Double(Float(bitPattern: bits))
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256.0
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4.0
        case "ui8 ", "si8 ":
            guard let b = bytes.first else { return nil }
            return type == "ui8 " ? Double(b) : Double(Int8(bitPattern: b))
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            return Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        default:
            return nil
        }
    }
}

public func fourCC(_ s: String) -> UInt32 {
    s.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
}

public func fourCCString(_ v: UInt32) -> String {
    let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((v >> UInt32($0)) & 0xFF))) }
    return String(chars)
}

/// Thin, synchronous wrapper over the AppleSMC IOKit user client.
/// Reads work unprivileged; writes (fan control) require root.
public final class SMC: @unchecked Sendable {
    /// One struct-method round trip to the SMC user client. Injected so the
    /// checks can emulate the kernel side, including writes that need root.
    typealias Transport = (inout SMCKeyData) throws -> SMCKeyData

    private let connection: io_connect_t
    private let transport: Transport
    private var infoCache: [UInt32: SMCKeyData.KeyInfo] = [:]
    private let lock = NSLock()
    /// Fan index to its mode key name, which differs by firmware. Found
    /// keys are cached; a miss is probed again next time.
    private var modeKeys: [Int: String] = [:]

    func cachedModeKey(_ id: Int) -> String? { lock.withLock { modeKeys[id] } }
    func cacheModeKey(_ id: Int, _ key: String) { lock.withLock { modeKeys[id] = key } }

    public convenience init() throws {
        try self.init(serviceName: "AppleSMC")
    }

    public convenience init(serviceName: String) throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(serviceName))
        guard service != 0 else { throw SMCError.serviceNotFound }
        defer { IOObjectRelease(service) }
        let connection = try Self.open(service)
        self.init(connection: connection) { input in try Self.callKernel(connection, &input) }
    }

    init(connection: io_connect_t = 0, transport: @escaping Transport) {
        self.connection = connection
        self.transport = transport
    }

    deinit {
        IOServiceClose(connection)
    }

    static func open(_ service: io_service_t) throws -> io_connect_t {
        var connection: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard kr == kIOReturnSuccess else { throw SMCError.openFailed(kr) }
        return connection
    }

    static func callKernel(_ connection: io_connect_t, _ input: inout SMCKeyData) throws -> SMCKeyData {
        var output = SMCKeyData()
        var outSize = MemoryLayout<SMCKeyData>.stride
        let kr = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<SMCKeyData>.stride, &output, &outSize)
        guard kr == kIOReturnSuccess else { throw SMCError.callFailed(kr) }
        return output
    }

    /// Exposed for the layout check; must equal the kernel's 80 bytes.
    public static var keyDataStride: Int { MemoryLayout<SMCKeyData>.stride }

    private func call(_ input: inout SMCKeyData) throws -> SMCKeyData {
        try transport(&input)
    }

    private func keyInfo(_ key: UInt32) throws -> SMCKeyData.KeyInfo {
        if let cached = infoCache[key] { return cached }
        var input = SMCKeyData()
        input.key = key
        input.data8 = SMCCommand.keyInfo.rawValue
        let out = try call(&input)
        guard out.result == 0 else {
            if out.result == 132 { throw SMCError.keyNotFound(fourCCString(key)) }
            throw SMCError.smcResult(key: fourCCString(key), code: out.result)
        }
        infoCache[key] = out.keyInfo
        return out.keyInfo
    }

    public func read(_ key: String) throws -> SMCValue {
        lock.lock(); defer { lock.unlock() }
        let k = fourCC(key)
        let info = try keyInfo(k)
        var input = SMCKeyData()
        input.key = k
        input.keyInfo.dataSize = info.dataSize
        input.data8 = SMCCommand.readKey.rawValue
        let out = try call(&input)
        guard out.result == 0 else { throw SMCError.smcResult(key: key, code: out.result) }
        let size = Int(min(info.dataSize, 32))
        let bytes = withUnsafeBytes(of: out.bytes) { Array($0.prefix(size)) }
        return SMCValue(key: key, type: fourCCString(info.dataType), bytes: bytes)
    }

    public func readDouble(_ key: String) -> Double? {
        (try? read(key))?.doubleValue
    }

    public func write(_ key: String, bytes: [UInt8]) throws {
        lock.lock(); defer { lock.unlock() }
        let k = fourCC(key)
        let info = try keyInfo(k)
        var input = SMCKeyData()
        input.key = k
        input.keyInfo.dataSize = info.dataSize
        input.data8 = SMCCommand.writeKey.rawValue
        withUnsafeMutableBytes(of: &input.bytes) { buf in
            for (i, b) in bytes.prefix(Int(info.dataSize)).enumerated() { buf[i] = b }
        }
        let out = try call(&input)
        guard out.result == 0 else { throw SMCError.smcResult(key: key, code: out.result) }
    }

    /// Encodes a number into the key's native type, then writes it.
    public func write(_ key: String, value: Double) throws {
        let type = try read(key).type
        let bytes: [UInt8]
        switch type {
        case "flt ":
            let bits = Float(value).bitPattern
            bytes = [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24 & 0xFF)]
        case "fpe2":
            let raw = UInt16(max(0, min(value, 16383)) * 4)
            bytes = [UInt8(raw >> 8), UInt8(raw & 0xFF)]
        case "ui8 ":
            bytes = [UInt8(max(0, min(value, 255)))]
        default:
            throw SMCError.unsupportedType(type)
        }
        try write(key, bytes: bytes)
    }

    public func keyCount() -> Int {
        (try? read("#KEY"))?.doubleValue.map(Int.init) ?? 0
    }

    /// Enumerates every key the SMC exposes (used for temperature discovery).
    public func allKeys() -> [String] {
        let count = keyCount()
        var keys: [String] = []
        keys.reserveCapacity(count)
        lock.lock(); defer { lock.unlock() }
        for i in 0..<count {
            var input = SMCKeyData()
            input.data8 = SMCCommand.keyFromIndex.rawValue
            input.data32 = UInt32(i)
            guard let out = try? call(&input), out.result == 0 else { continue }
            keys.append(fourCCString(out.key))
        }
        return keys
    }
}
