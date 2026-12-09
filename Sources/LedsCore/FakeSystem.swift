import Foundation

/// Two fans that follow commands instantly, for runs that must not move
/// the real fans. Thread-safe: the helper engine and the monitor share it.
public final class SimulatedFans: FanHardware, @unchecked Sendable {
    private let lock = NSLock()
    private var state: [FanInfo]

    public init(count: Int = 2, minimum: Double = 1200, maximum: Double = 6000) {
        state = (0..<count).map { FanInfo(id: $0, current: minimum, minimum: minimum, maximum: maximum, target: minimum, isManual: false) }
    }

    public func fans() -> [FanInfo] {
        lock.lock(); defer { lock.unlock() }
        return state
    }

    public func setFan(_ id: Int, rpm: Double) throws {
        lock.lock(); defer { lock.unlock() }
        guard state.indices.contains(id) else { throw FanError.noSuchFan(id) }
        let rpm = max(state[id].minimum, min(state[id].maximum, rpm))
        state[id].target = rpm
        state[id].current = rpm
        state[id].isManual = true
    }

    public func setFanAuto(_ id: Int) throws {
        lock.lock(); defer { lock.unlock() }
        guard state.indices.contains(id) else { throw FanError.noSuchFan(id) }
        reset(id)
    }

    public func setAllFansAuto() throws {
        lock.lock(); defer { lock.unlock() }
        state.indices.forEach(reset)
    }

    private func reset(_ id: Int) {
        state[id].isManual = false
        state[id].target = state[id].minimum
        state[id].current = state[id].minimum
    }
}

/// `LEDS_FAKE_SYSTEM=1` runs the app against stand-ins for everything
/// outside it: an in-process helper with simulated fans, a successful
/// AppleScript runner (no admin prompt, no Finder), in-memory login items,
/// a scratch settings store and a scratch cleanup folder. `--selftest` and
/// `--uitest` use it so they can press every control without touching the Mac.
public enum FakeSystem {
    public static var requested: Bool { ProcessInfo.processInfo.environment["LEDS_FAKE_SYSTEM"] == "1" }

    public static let fans = SimulatedFans()

    /// AppleScript sources the app asked to run, newest last.
    nonisolated(unsafe) public static private(set) var scripts: [String] = []
    nonisolated(unsafe) private static var loginItemEnabled = false

    /// Installs every stand-in and returns the scratch settings store.
    public static func install() -> UserDefaults {
        let engine = HelperEngine(hardware: fans) { 0 }
        SystemHooks.helperTransport = { command, _ in
            let reply = engine.execute(command)
            guard reply.hasPrefix("OK") else { throw HelperError.rejected(String(reply.dropFirst(4))) }
            return reply
        }
        SystemHooks.appleScript = { source in
            scripts.append(source)
            return ScriptResult(status: 0, stderr: "")
        }
        SystemHooks.loginItem = LoginItemControl(isEnabled: { loginItemEnabled }, setEnabled: { loginItemEnabled = $0 })
        // Any executable stands in for the bundled helper; the install script never runs.
        SystemHooks.bundledHelper = URL(fileURLWithPath: "/usr/bin/true")
        if ProcessInfo.processInfo.environment["LEDS_CLEANUP_ROOT"] == nil {
            let root = FileManager.default.temporaryDirectory.appending(path: "leds-fake-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            setenv("LEDS_CLEANUP_ROOT", root.path, 1)
        }
        let suite = "leds-fake-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
