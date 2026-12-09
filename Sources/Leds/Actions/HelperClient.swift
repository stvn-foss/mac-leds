import Foundation
import Observation
import LedsCore

enum HelperError: LocalizedError {
    case notRunning
    case io(String)
    case rejected(String)
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .notRunning: return "The privileged helper is not installed or not running."
        case .io(let s): return "Helper communication failed: \(s)"
        case .rejected(let s): return "Helper refused the request: \(s)"
        case .installFailed(let s): return s
        }
    }
}

/// Blocking Unix-socket client for LedsHelper. Call off the main thread.
enum HelperSocket {
    static func send(_ command: HelperCommand, timeout: Int = 5) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HelperError.io("socket() errno \(errno)") }
        defer { close(fd) }

        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(HelperConstants.socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in path.enumerated() { buf[i] = b }
            buf[path.count] = 0
        }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw HelperError.notRunning }

        let line = Array((command.line + "\n").utf8)
        guard line.withUnsafeBufferPointer({ write(fd, $0.baseAddress, $0.count) }) == line.count else {
            throw HelperError.io("write errno \(errno)")
        }
        var buffer = [UInt8](repeating: 0, count: 512)
        let n = read(fd, &buffer, buffer.count)
        guard n > 0, let reply = String(bytes: buffer.prefix(n), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw HelperError.io("no reply")
        }
        guard reply.hasPrefix("OK") else {
            throw HelperError.rejected(String(reply.dropFirst(4)))
        }
        return reply
    }
}

enum HelperState: Equatable {
    case unknown
    case notInstalled
    case outdated(installed: Int)
    case running

    var title: String {
        switch self {
        case .unknown: return "Checking…"
        case .notInstalled: return "Not installed"
        case .outdated(let v): return "Outdated (v\(v))"
        case .running: return "Running"
        }
    }
}

/// Tracks, installs and talks to the root helper.
@MainActor
@Observable
final class HelperManager {
    private(set) var state: HelperState = .unknown
    private(set) var busy = false
    var lastError: String?

    var isReady: Bool { state == .running }

    func refresh() {
        Task {
            let result = await Task.detached { () -> HelperState in
                do {
                    let reply = try HelperSocket.send(.ping, timeout: 2)
                    let version = Int(reply.split(separator: " ").last ?? "") ?? 0
                    return version == HelperConstants.version ? .running : .outdated(installed: version)
                } catch {
                    return .notInstalled
                }
            }.value
            state = result
        }
    }

    func send(_ command: HelperCommand, timeout: Int = 5) async throws -> String {
        try await Task.detached { try HelperSocket.send(command, timeout: timeout) }.value
    }

    /// Helper binary shipped inside the app bundle.
    private var bundledHelper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/LedsHelper")
    }

    func install() async {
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
            try await AdminShell.run(script, prompt: "Leds needs to install a helper to control fans and free memory.")
            try? FileManager.default.removeItem(at: plistURL)
            lastError = nil
            try await Task.sleep(for: .milliseconds(600))
            refresh()
        } catch {
            lastError = error.localizedDescription
            refresh()
        }
    }

    func uninstall() async {
        busy = true
        defer { busy = false }
        _ = try? await send(.fanAutoAll)
        let script = """
        /bin/launchctl bootout system/\(HelperConstants.label) 2>/dev/null; \
        /bin/rm -f \(HelperConstants.launchdPlist) \(HelperConstants.installedBinary) \(HelperConstants.defaultSocketPath)
        """
        do {
            try await AdminShell.run(script, prompt: "Leds will remove its helper.")
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }
}

func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Runs a shell command as root through the standard macOS admin prompt.
enum AdminShell {
    static func run(_ command: String, prompt: String) async throws {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let promptEscaped = prompt.replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with prompt \"\(promptEscaped)\" with administrator privileges"
        try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", source]
            let err = Pipe()
            p.standardError = err
            p.standardOutput = Pipe()
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                let message = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if message.contains("-128") { throw HelperError.installFailed("Cancelled.") }
                throw HelperError.installFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }.value
    }
}
