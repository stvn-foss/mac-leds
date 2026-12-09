import Foundation

/// The fan operations the helper needs. `SMC` is the real implementation;
/// the checks substitute a recording fake so the helper's state machine can
/// be verified without root.
public protocol FanHardware: AnyObject {
    func fans() -> [FanInfo]
    func setFan(_ id: Int, rpm: Double) throws
    func setFanAuto(_ id: Int) throws
    func setAllFansAuto() throws
}

extension SMC: FanHardware {}

/// Command handling and fan-safety state for LedsHelper, independent of
/// sockets and timers. Thread-safe: the daemon calls it from its accept loop,
/// watchdog timer and signal handler.
public final class HelperEngine: @unchecked Sendable {
    private let hardware: FanHardware
    private let purge: () throws -> Int32
    private let log: (String) -> Void
    private let lock = NSLock()
    private var lastContact: Date
    private let persistForced: (Bool) -> Void
    /// Persisted through `persistForced` so a restarted daemon still knows
    /// the fans it left forced and the watchdog can hand them back.
    private var forcedByUs: Bool {
        didSet { if forcedByUs != oldValue { persistForced(forcedByUs) } }
    }

    /// - Parameter purge: runs `/usr/sbin/purge` and returns its exit status.
    /// - Parameter log: receives a line when the watchdog restores fan control.
    /// - Parameter forcedAtStart: a previous daemon instance exited while fans
    ///   it forced were still forced; the watchdog clock starts at `now`.
    /// - Parameter persistForced: records each change of the forced state.
    public init(
        hardware: FanHardware, now: Date = Date(), log: @escaping (String) -> Void = { _ in },
        forcedAtStart: Bool = false, persistForced: @escaping (Bool) -> Void = { _ in },
        purge: @escaping () throws -> Int32
    ) {
        self.hardware = hardware
        self.forcedByUs = forcedAtStart
        self.persistForced = persistForced
        self.log = log
        self.purge = purge
        self.lastContact = now
    }

    /// True while a fan speed set through this helper is still in effect.
    public var fansForcedByUs: Bool {
        lock.lock(); defer { lock.unlock() }
        return forcedByUs
    }

    public func execute(_ command: HelperCommand, now: Date = Date()) -> String {
        lock.lock(); defer { lock.unlock() }
        lastContact = now
        do {
            switch command {
            case .ping:
                return "OK \(HelperConstants.version)"
            case .fanSet(let id, let rpm):
                try hardware.setFan(id, rpm: rpm)
                forcedByUs = true
                return "OK"
            case .fanAuto(let id):
                try hardware.setFanAuto(id)
                forcedByUs = forcedByUs && hardware.fans().contains { $0.isManual }
                return "OK"
            case .fanAutoAll:
                try hardware.setAllFansAuto()
                forcedByUs = false
                return "OK"
            case .purge:
                let status = try purge()
                return status == 0 ? "OK" : "ERR purge exited \(status)"
            }
        } catch {
            return "ERR \(error)"
        }
    }

    /// Watchdog step. Restores firmware fan control when the app has not
    /// checked in for `HelperConstants.watchdogSeconds` while fans are forced.
    /// Returns true when it restored.
    @discardableResult
    public func watchdogTick(now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard forcedByUs, now.timeIntervalSince(lastContact) > HelperConstants.watchdogSeconds else { return false }
        try? hardware.setAllFansAuto()
        forcedByUs = false
        log("app stopped checking in; restored automatic fan control")
        return true
    }

    /// Called on SIGTERM/SIGINT (uninstall, launchd stop).
    public func shutdown() {
        lock.lock(); defer { lock.unlock() }
        if forcedByUs { try? hardware.setAllFansAuto() }
        forcedByUs = false
    }
}
