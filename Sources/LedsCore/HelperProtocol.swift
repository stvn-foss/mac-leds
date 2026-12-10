import Foundation

/// Line-based protocol between the app and the root helper daemon.
/// The vocabulary is deliberately closed: the daemon never executes
/// arbitrary input, only these commands with numeric arguments.
public enum HelperCommand: Equatable, Sendable {
    case ping
    case fanSet(id: Int, rpm: Double)
    case fanAuto(id: Int)
    case fanAutoAll
    case purge
    /// Every process's CPU, memory and disk counters, read as root so
    /// processes of other users (WindowServer, kernel_task) are included.
    case processes

    public var line: String {
        switch self {
        case .ping: return "PING"
        case .fanSet(let id, let rpm): return "FAN_SET \(id) \(Int(rpm.rounded()))"
        case .fanAuto(let id): return "FAN_AUTO \(id)"
        case .fanAutoAll: return "FAN_AUTO_ALL"
        case .purge: return "PURGE"
        case .processes: return "PROCS"
        }
    }

    public init?(line: String) {
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
        guard let verb = parts.first else { return nil }
        switch (verb, parts.count) {
        case ("PING", 1): self = .ping
        case ("FAN_AUTO_ALL", 1): self = .fanAutoAll
        case ("PURGE", 1): self = .purge
        case ("PROCS", 1): self = .processes
        case ("FAN_AUTO", 2):
            guard let id = Int(parts[1]), (0..<16).contains(id) else { return nil }
            self = .fanAuto(id: id)
        case ("FAN_SET", 3):
            guard let id = Int(parts[1]), (0..<16).contains(id),
                  let rpm = Double(parts[2]), rpm.isFinite, (0...20_000).contains(rpm) else { return nil }
            self = .fanSet(id: id, rpm: rpm)
        default:
            return nil
        }
    }
}

public enum HelperConstants {
    public static let label = "stvn.foss.leds.helper"
    /// Bumped whenever the daemon's behavior changes so the app can offer a reinstall.
    public static let version = 4
    public static let defaultSocketPath = "/var/run/stvn.foss.leds.helper.sock"
    /// `LEDS_HELPER_SOCKET` exists only for testing the daemon unprivileged;
    /// launchd starts the real daemon with an empty environment.
    public static var socketPath: String {
        ProcessInfo.processInfo.environment["LEDS_HELPER_SOCKET"] ?? defaultSocketPath
    }
    /// Exists while fans forced by the daemon are still forced. Under
    /// /var/run, so a reboot (which also resets the SMC) clears it.
    public static var forcedMarkerPath: String { socketPath + ".forced" }
    /// Longest reply the app accepts. PROCS answers with one JSON line of
    /// roughly 150 bytes per process; everything else fits in a short line.
    public static func replyLimit(for command: HelperCommand) -> Int {
        command == .processes ? 4 << 20 : 512
    }
    public static let installedBinary = "/Library/PrivilegedHelperTools/stvn.foss.leds.helper"
    public static let launchdPlist = "/Library/LaunchDaemons/stvn.foss.leds.helper.plist"
    /// Manual fan modes revert to firmware control when the app stops
    /// checking in for this long (crash, force quit).
    public static let watchdogSeconds: TimeInterval = 45
}
