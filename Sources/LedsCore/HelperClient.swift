import Foundation
import Observation


/// Blocking Unix-socket client for LedsHelper. Call off the main thread.
public enum HelperSocket {
    /// - Parameters:
    ///   - makeSocket: injected so the checks can simulate socket() failing.
    ///   - writeBytes: injected so the checks can simulate a short write.
    public static func send(
        _ command: HelperCommand, timeout: Int = 5,
        makeSocket: () -> Int32 = { socket(AF_UNIX, SOCK_STREAM, 0) },
        writeBytes: (Int32, [UInt8]) -> Int = { fd, bytes in bytes.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) } }
    ) throws -> String {
        if let transport = SystemHooks.helperTransport { return try transport(command, timeout) }
        let fd = makeSocket()
        guard fd >= 0 else { throw HelperError.io("socket() errno \(errno)") }
        defer { close(fd) }

        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        guard var addr = address(HelperConstants.socketPath) else { throw HelperError.io("socket path too long") }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw HelperError.notRunning }

        let line = Array((command.line + "\n").utf8)
        guard writeBytes(fd, line) == line.count else {
            throw HelperError.io("write errno \(errno)")
        }
        guard let reply = readLine(fd, limit: HelperConstants.replyLimit(for: command))?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw HelperError.io("no reply")
        }
        guard reply.hasPrefix("OK") else {
            throw HelperError.rejected(String(reply.dropFirst(4)))
        }
        return reply
    }
}


extension HelperSocket {
    /// A Unix socket address for `path`; nil when the path does not fit
    /// `sun_path` (104 bytes on macOS) with its terminating NUL.
    public static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        return addr
    }

    /// Reads one newline-terminated line. A stream socket may deliver a
    /// line in several pieces, so one `read` is not enough. Returns nil on
    /// error, timeout, EOF before any byte, invalid UTF-8, or a line longer
    /// than `limit` bytes; a final line without a newline is accepted.
    public static func readLine(_ fd: Int32, limit: Int) -> String? {
        var line: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: limit > 4096 ? 65536 : 128)
        while line.count <= limit {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 { return nil }
            if n == 0 { break }
            if let end = chunk.prefix(n).firstIndex(of: UInt8(ascii: "\n")) {
                line += chunk[..<end]
                return line.count <= limit ? String(bytes: line, encoding: .utf8) : nil
            }
            line += chunk.prefix(n)
        }
        guard !line.isEmpty, line.count <= limit else { return nil }
        return String(bytes: line, encoding: .utf8)
    }
}


/// Tracks, installs and talks to the root helper.
@MainActor
@Observable
public final class HelperManager {
    /// Root-read process list, or nil when the helper cannot answer (not
    /// installed, an older version without PROCS, or a malformed reply).
    nonisolated public static let processes: @Sendable () -> [ProcessRaw]? = {
        guard let reply = try? HelperSocket.send(.processes, timeout: 2), reply.hasPrefix("OK ") else { return nil }
        return try? JSONDecoder().decode([ProcessRaw].self, from: Data(reply.utf8.dropFirst(3)))
    }


    public private(set) var state: HelperState = .unknown
    public private(set) var busy = false
    public var lastError: String?

    public var isReady: Bool { state == .running }

    @ObservationIgnored private var refreshGeneration = 0

    public func refresh() {
        refreshGeneration += 1
        let generation = refreshGeneration
        let previous = state
        Task {
            let result = await Task.detached { Self.probe(previous: previous) }.value
            // Only the newest refresh decides; an older, slower probe is stale.
            guard generation == refreshGeneration else { return }
            state = result
        }
    }

    /// Maps a PING outcome to a state. Only a refused connection means the
    /// helper is absent; a timeout means it is busy or hung, and a helper
    /// that was running stays running through one slow answer.
    nonisolated static func probe(previous: HelperState) -> HelperState {
        do {
            let reply = try HelperSocket.send(.ping, timeout: 2)
            let version = reply.split(separator: " ").last.flatMap { Int($0) } ?? 0
            return version == HelperConstants.version ? .running : .outdated(installed: version)
        } catch HelperError.notRunning {
            return .notInstalled
        } catch {
            return previous == .running ? .running : .unresponsive
        }
    }

    public func send(_ command: HelperCommand, timeout: Int = 5) async throws -> String {
        try await Task.detached { try HelperSocket.send(command, timeout: timeout) }.value
    }

    /// Helper binary shipped inside the app bundle.
    private var bundledHelper: URL {
        SystemHooks.bundledHelper ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/LedsHelper")
    }

    public func install() async {
        guard FileManager.default.isExecutableFile(atPath: bundledHelper.path) else {
            lastError = "LedsHelper is missing from the app bundle. Build with scripts/bundle.sh."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let plistURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(HelperConstants.label).plist")
            let plist: [String: Any] = [
                "Label": HelperConstants.label,
                "ProgramArguments": [HelperConstants.installedBinary, "daemon", "--uid", String(getuid())],
                "RunAtLoad": true,
                "KeepAlive": true,
                // A daemon that exits at startup (no SMC, bad socket) is not
                // respawned in a tight loop that floods its log.
                "ThrottleInterval": 30,
                "StandardErrorPath": "/var/log/\(HelperConstants.label).log",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)

            let script = """
            /bin/launchctl bootout system/\(HelperConstants.label) 2>/dev/null; \
            /bin/mkdir -p /Library/PrivilegedHelperTools && \
            /usr/bin/install -m 755 -o root -g wheel \(shellQuote(bundledHelper.path)) \(HelperConstants.installedBinary) && \
            /usr/bin/install -m 644 -o root -g wheel \(shellQuote(plistURL.path)) \(HelperConstants.launchdPlist) && \
            /bin/launchctl bootstrap system \(HelperConstants.launchdPlist)
            """
            try await AdminShell.run(script, prompt: "Mac Leds needs to install a helper to control fans and free memory.")
            try? FileManager.default.removeItem(at: plistURL)
            lastError = nil
            await waitForHelper()
        } catch {
            lastError = error.localizedDescription
            refresh()
        }
    }

    /// launchd starts the daemon asynchronously after bootstrap; poll until
    /// it answers instead of guessing how long that takes.
    private func waitForHelper(timeout: Duration = .seconds(5)) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        repeat {
            let probed = await Task.detached { Self.probe(previous: .unknown) }.value
            if probed != .notInstalled || clock.now >= deadline {
                refreshGeneration += 1
                state = probed
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
        } while true
    }

    public func uninstall() async {
        busy = true
        defer { busy = false }
        _ = try? await send(.fanAutoAll)
        let script = """
        /bin/launchctl bootout system/\(HelperConstants.label) 2>/dev/null; \
        /bin/rm -f \(HelperConstants.launchdPlist) \(HelperConstants.installedBinary) \(HelperConstants.defaultSocketPath)
        """
        do {
            try await AdminShell.run(script, prompt: "Mac Leds will remove its helper.")
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }
}


/// Runs a shell command as root through the standard macOS admin prompt.
public enum AdminShell {
    /// AppleScript that runs `command` as root after asking with `prompt`.
    static func source(_ command: String, prompt: String) -> String {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let promptEscaped = prompt
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escaped)\" with prompt \"\(promptEscaped)\" with administrator privileges"
    }

    public static func run(_ command: String, prompt: String) async throws {
        guard let result = await SystemHooks.appleScript(source(command, prompt: prompt)) else {
            throw HelperError.installFailed("Could not run osascript.")
        }
        guard result.status == 0 else {
            if result.stderr.contains("-128") { throw HelperError.installFailed("Cancelled.") }
            throw HelperError.installFailed(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
