import Foundation
import ServiceManagement

/// Outcome of running an AppleScript through osascript.
public struct ScriptResult: Equatable, Sendable {
    public var status: Int32
    public var stderr: String

    public init(status: Int32, stderr: String) {
        self.status = status
        self.stderr = stderr
    }
}

/// Runs AppleScript source through /usr/bin/osascript.
public enum AppleScript {
    /// nil when osascript cannot be launched.
    public static func execute(_ source: String, osascript: URL = URL(fileURLWithPath: "/usr/bin/osascript")) async -> ScriptResult? {
        await Task.detached {
            let p = Process()
            p.executableURL = osascript
            p.arguments = ["-e", source]
            let err = Pipe()
            p.standardError = err
            p.standardOutput = Pipe()
            do { try p.run() } catch { return nil }
            p.waitUntilExit()
            let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return ScriptResult(status: p.terminationStatus, stderr: message)
        }.value
    }
}

/// Login-item registration for the app (SMAppService.mainApp).
public struct LoginItemControl: Sendable {
    public var isEnabled: @Sendable () -> Bool
    public var setEnabled: @Sendable (Bool) throws -> Void

    public init(isEnabled: @escaping @Sendable () -> Bool, setEnabled: @escaping @Sendable (Bool) throws -> Void) {
        self.isEnabled = isEnabled
        self.setEnabled = setEnabled
    }

    public static let mainApp = LoginItemControl(
        isEnabled: { SMAppService.mainApp.status == .enabled },
        setEnabled: { try apply($0, register: SMAppService.mainApp.register, unregister: SMAppService.mainApp.unregister) }
    )

    static func apply(_ on: Bool, register: () throws -> Void, unregister: () throws -> Void) throws {
        if on { try register() } else { try unregister() }
    }
}

/// Effects outside the app (admin prompts, Finder, login items, the Docker
/// and pnpm CLIs, the bundled helper). The tests swap these for recording fakes so
/// the services that call them run without touching the Mac.
public enum SystemHooks {
    nonisolated(unsafe) public static var appleScript: (String) async -> ScriptResult? = { await AppleScript.execute($0) }
    nonisolated(unsafe) public static var loginItem = LoginItemControl.mainApp
    /// Where to look for the Docker CLI; nil uses the standard install locations.
    nonisolated(unsafe) public static var dockerCandidates: [String]?
    /// Seconds a Docker CLI call may run.
    nonisolated(unsafe) public static var dockerTimeout: TimeInterval = 30
    /// Where to look for the pnpm CLI; nil uses the standard install locations.
    nonisolated(unsafe) public static var pnpmCandidates: [String]?
    /// Seconds `pnpm store path` may run; `store prune` has no limit.
    nonisolated(unsafe) public static var pnpmTimeout: TimeInterval = 30
    /// Free bytes on the volume holding a path, as macOS offers it for
    /// important data; nil when unknown.
    nonisolated(unsafe) public static var volumeAvailable: @Sendable (URL) -> Int64? = {
        try? $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }
    /// Replaces the helper socket when set (fake-system runs).
    nonisolated(unsafe) public static var helperTransport: ((HelperCommand, Int) throws -> String)?
    /// LedsHelper binary to install; nil uses the one inside the app bundle.
    nonisolated(unsafe) public static var bundledHelper: URL?
}
