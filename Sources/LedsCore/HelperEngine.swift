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
/// sockets and timers. Thread-safe: the daemon calls it concurrently from
/// its connection handlers, watchdog timer and signal handler.
///
/// Locking: `stateLock` guards `lastContact` and `forcedByUs` and is only
/// held for field access, so `PING` never waits behind hardware.
/// `hardwareLock` serializes SMC work (a fan set may retry for 20 s).
/// `purgeLock` lets one purge run at a time without blocking fan commands.
/// Order when nested: hardwareLock, then stateLock.
public final class HelperEngine: @unchecked Sendable {
    private let hardware: FanHardware
    private let purge: () throws -> Int32
    private let log: (String) -> Void
    private let persistForced: (Bool) -> Void
    private let stateLock = NSLock()
    private let hardwareLock = NSLock()
    private let purgeLock = NSLock()
    private var lastContact: Date
    /// Replaced by the checks with a fixed list.
    public var readProcesses: () -> [ProcessRaw] = ProcessSampler.readAll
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
        stateLock.withLock { forcedByUs }
    }

    public func execute(_ command: HelperCommand, now: Date = Date()) -> String {
        stateLock.withLock { lastContact = max(lastContact, now) }
        do {
            switch command {
            case .ping:
                return "OK \(HelperConstants.version)"
            case .processes:
                // Reads libproc only: no lock, so it never waits behind fans or purge.
                let json = try JSONEncoder().encode(readProcesses())
                return "OK " + String(decoding: json, as: UTF8.self)
            case .purge:
                guard purgeLock.try() else { return "ERR purge already running" }
                defer { purgeLock.unlock() }
                let status = try purge()
                return status == 0 ? "OK" : "ERR purge exited \(status)"
            case .fanSet(let id, let rpm):
                return try withHardware {
                    try hardware.setFan(id, rpm: rpm)
                    setForced(true)
                }
            case .fanAuto(let id):
                return try withHardware {
                    try hardware.setFanAuto(id)
                    let anyManual = hardware.fans().contains { $0.isManual }
                    setForced(fansForcedByUs && anyManual)
                }
            case .fanAutoAll:
                return try withHardware {
                    try hardware.setAllFansAuto()
                    setForced(false)
                }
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
        hardwareLock.lock(); defer { hardwareLock.unlock() }
        // Checked after taking hardwareLock: a fan command that finished
        // while we waited has refreshed lastContact.
        let expired = stateLock.withLock {
            forcedByUs && now.timeIntervalSince(lastContact) > HelperConstants.watchdogSeconds
        }
        guard expired else { return false }
        try? hardware.setAllFansAuto()
        setForced(false)
        log("app stopped checking in; restored automatic fan control")
        return true
    }

    /// Called on SIGTERM/SIGINT (uninstall, launchd stop).
    public func shutdown() {
        hardwareLock.lock(); defer { hardwareLock.unlock() }
        if fansForcedByUs { try? hardware.setAllFansAuto() }
        setForced(false)
    }

    private func withHardware(_ body: () throws -> Void) throws -> String {
        hardwareLock.lock(); defer { hardwareLock.unlock() }
        try body()
        return "OK"
    }

    private func setForced(_ value: Bool) {
        stateLock.withLock { forcedByUs = value }
    }
}
