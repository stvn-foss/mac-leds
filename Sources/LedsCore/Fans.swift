import Foundation

public struct FanInfo: Identifiable, Equatable, Sendable {
    public let id: Int
    public var current: Double
    public var minimum: Double
    public var maximum: Double
    public var target: Double
    public var isManual: Bool

    public init(id: Int, current: Double, minimum: Double, maximum: Double, target: Double, isManual: Bool) {
        self.id = id
        self.current = current
        self.minimum = minimum
        self.maximum = maximum
        self.target = target
        self.isManual = isManual
    }

    /// 0...1 position of the current speed between min and max.
    public var fraction: Double {
        guard maximum > minimum else { return 0 }
        return max(0, min(1, (current - minimum) / (maximum - minimum)))
    }
}

public enum FanError: Error, CustomStringConvertible {
    case noSuchFan(Int)
    case writeRejected(String)

    public var description: String {
        switch self {
        case .noSuchFan(let id): return "Fan \(id) does not exist"
        case .writeRejected(let detail): return "SMC rejected fan write: \(detail)"
        }
    }
}

extension SMC {
    /// Mode key is `F0Md` on most machines, `F0md` on some newer firmware.
    func modeKey(_ id: Int) -> String? {
        if let key = cachedModeKey(id) { return key }
        for key in ["F\(id)Md", "F\(id)md"] where (try? read(key)) != nil {
            cacheModeKey(id, key)
            return key
        }
        return nil
    }

    public func fanCount() -> Int {
        Int(readDouble("FNum") ?? 0)
    }

    public func fans() -> [FanInfo] {
        (0..<fanCount()).compactMap { i in
            guard let current = readDouble("F\(i)Ac") else { return nil }
            let mode = modeKey(i).flatMap { readDouble($0) } ?? 0
            return FanInfo(
                id: i,
                current: max(0, current),
                minimum: readDouble("F\(i)Mn") ?? 0,
                maximum: readDouble("F\(i)Mx") ?? 0,
                target: readDouble("F\(i)Tg") ?? 0,
                isManual: mode == 1
            )
        }
    }

    /// Measured on an M3 Pro (macOS 27.2): after `Ftst` is raised the SMC
    /// rejects mode writes (result 130) for 5–11 s while thermalmonitord
    /// hands over. Allow comfortably more than that.
    public static let fanUnlockTimeout: TimeInterval = 20

    /// Forces a fan to a fixed RPM, clamped to the firmware min/max; refuses
    /// when those limits cannot be read. Root only.
    public func setFan(_ id: Int, rpm: Double) throws {
        try setFan(id, rpm: rpm, timeout: Self.fanUnlockTimeout, retryDelay: 200_000)
    }

    func setFan(_ id: Int, rpm: Double, timeout: TimeInterval, retryDelay: useconds_t) throws {
        guard id >= 0, id < fanCount() else { throw FanError.noSuchFan(id) }
        // Fail closed: without readable firmware limits the requested rpm
        // could be anything the protocol allows, down to 0 (fan stopped).
        guard let lo = readDouble("F\(id)Mn"), let hi = readDouble("F\(id)Mx"), lo > 0, hi > lo else {
            throw FanError.writeRejected("unreadable min/max for fan \(id)")
        }
        let clamped = max(lo, min(hi, rpm))
        guard let mode = modeKey(id) else { throw FanError.writeRejected("no mode key for fan \(id)") }

        // Apple Silicon: thermalmonitord owns the fans until the `Ftst`
        // override is raised, and keeps refusing the mode write until the
        // hand-over completes, so retry instead of failing on the first attempt.
        let hasOverride = (try? read("Ftst")) != nil
        if hasOverride { try write("Ftst", bytes: [1]) }
        let deadline = Date().addingTimeInterval(timeout)
        var lastError: Error = FanError.noSuchFan(id)
        repeat {
            do {
                try write(mode, bytes: [1])
                try write("F\(id)Tg", value: clamped)
                return
            } catch {
                lastError = error
                usleep(retryDelay)
            }
        } while Date() < deadline
        // Do not leave the override raised with no fan actually forced.
        if hasOverride, !fans().contains(where: { $0.isManual }) { try? write("Ftst", bytes: [0]) }
        throw FanError.writeRejected(String(describing: lastError))
    }

    /// Returns a fan to firmware control; drops the global override when no
    /// fan remains in manual mode. A fan already in auto is not an error:
    /// the SMC rejects mode writes (130) while the override is down.
    public func setFanAuto(_ id: Int) throws {
        guard id >= 0, id < fanCount() else { throw FanError.noSuchFan(id) }
        if let mode = modeKey(id), readDouble(mode) != 0 { try write(mode, bytes: [0]) }
        let anyManual = fans().contains { $0.isManual }
        if !anyManual, (try? read("Ftst")) != nil {
            try write("Ftst", bytes: [0])
        }
    }

    public func setAllFansAuto() throws {
        var firstError: Error?
        for i in 0..<fanCount() {
            guard let mode = modeKey(i), readDouble(mode) != 0 else { continue }
            do { try write(mode, bytes: [0]) } catch { firstError = firstError ?? error }
        }
        // Lowering the override hands every fan back to thermalmonitord even
        // if an individual mode write failed, so always attempt it.
        if (try? read("Ftst")) != nil { try write("Ftst", bytes: [0]) }
        if let firstError, fans().contains(where: { $0.isManual }) { throw firstError }
    }
}
