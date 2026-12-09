import Foundation
import LedsCore

// LedsHelper runs as a root LaunchDaemon and performs the few operations
// that need root: SMC fan writes and `purge`. It also has a `probe`
// subcommand to dump sensors for diagnostics.

let arguments = Array(CommandLine.arguments.dropFirst())

func log(_ message: String) {
    FileHandle.standardError.write(Data("[LedsHelper] \(message)\n".utf8))
}

func probe() -> Never {
    do {
        let smc = try SMC(serviceName: ProcessInfo.processInfo.environment["LEDS_SMC_SERVICE"] ?? "AppleSMC")
        print("Fans:")
        for f in smc.fans() {
            print("  fan\(f.id) current=\(Int(f.current)) min=\(Int(f.minimum)) max=\(Int(f.maximum)) target=\(Int(f.target)) manual=\(f.isManual)")
        }
        let reading = TemperatureReader(smc: smc).read(includeAllSensors: true)
        print("Groups:")
        for g in TemperatureGroup.allCases {
            print("  \(g.title): \(reading.probeValue(g))")
        }
        print("Sensors: \(reading.sensors.count)")
        for s in reading.sensors { print("  \(s.name) = \(String(format: "%.1f", s.value))") }
        exit(0)
    } catch {
        log("probe failed: \(error)")
        exit(1)
    }
}

final class Daemon {
    private let allowedUID: uid_t
    private let engine: HelperEngine
    private var watchdog: DispatchSourceTimer?

    init(allowedUID: uid_t) throws {
        self.allowedUID = allowedUID
        // LEDS_SMC_SERVICE, like LEDS_HELPER_SOCKET, exists only for unprivileged
        // testing; launchd starts the real daemon with an empty environment.
        let service = ProcessInfo.processInfo.environment["LEDS_SMC_SERVICE"] ?? "AppleSMC"
        let marker = HelperConstants.forcedMarkerPath
        let forcedAtStart = FileManager.default.fileExists(atPath: marker)
        if forcedAtStart { log("previous instance left fans forced; watchdog armed") }
        self.engine = HelperEngine(
            hardware: try SMC(serviceName: service), log: log, forcedAtStart: forcedAtStart,
            persistForced: { forced in
                if forced {
                    FileManager.default.createFile(atPath: marker, contents: nil, attributes: [.posixPermissions: 0o600])
                } else {
                    unlink(marker)
                }
            }
        ) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/purge")
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
    }

    func run() -> Never {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        require(fd >= 0, "socket() failed: \(errno)")
        unlink(HelperConstants.socketPath)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(HelperConstants.socketPath.utf8)
        require(pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path), "socket path too long")
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in pathBytes.enumerated() { buf[i] = b }
            buf[pathBytes.count] = 0
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        require(bound == 0, "bind() failed: \(errno)")
        // Only the installing user (and root) may connect; the peer UID is
        // checked again per connection in case the file mode is changed.
        chown(HelperConstants.socketPath, allowedUID, 0)
        chmod(HelperConstants.socketPath, 0o600)
        require(listen(fd, 8) == 0, "listen() failed: \(errno)")

        startWatchdog()
        installSignalHandlers()
        log("listening on \(HelperConstants.socketPath) for uid \(allowedUID)")

        while true {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            // A client that hangs up before the reply must not kill the daemon.
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            // Connections are served concurrently so a slow fan set or purge
            // never delays a PING. The cap bounds threads a local client can
            // tie up; past it the connection is refused immediately.
            guard connectionSlots.wait(timeout: .now()) == .success else {
                reply(client, "ERR busy")
                close(client)
                continue
            }
            connections.async { [self] in
                defer { connectionSlots.signal() }
                handle(client)
                close(client)
            }
        }
    }

    private let connections = DispatchQueue(label: "leds.helper.connections", attributes: .concurrent)
    private let connectionSlots = DispatchSemaphore(value: Daemon.maxConnections)
    static let maxConnections = 8

    /// Message is built eagerly (not an autoclosure): these run once at startup.
    private func require(_ ok: Bool, _ message: String) {
        guard !ok else { return }
        log(message)
        exit(1)
    }

    private func handle(_ client: Int32) {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == allowedUID || uid == 0 else {
            reply(client, "ERR unauthorized")
            return
        }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var buffer = [UInt8](repeating: 0, count: 256)
        let n = read(client, &buffer, buffer.count - 1)
        guard n > 0, let line = String(bytes: buffer.prefix(n), encoding: .utf8),
              let command = HelperCommand(line: line) else {
            reply(client, "ERR bad command")
            return
        }
        reply(client, engine.execute(command))
    }

    private func reply(_ client: Int32, _ text: String) {
        let data = Array((text + "\n").utf8)
        _ = data.withUnsafeBufferPointer { write(client, $0.baseAddress, $0.count) }
    }

    /// Hands fans back to the firmware if the app vanished while they were forced.
    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [engine] in engine.watchdogTick() }
        timer.resume()
        watchdog = timer
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { [weak self] in
                self?.engine.shutdown()
                unlink(HelperConstants.socketPath)
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }
}

nonisolated(unsafe) var signalSources: [DispatchSourceSignal] = []

switch arguments.first {
case "probe":
    probe()
case "daemon":
    let testSocket = ProcessInfo.processInfo.environment["LEDS_HELPER_SOCKET"] != nil
    guard getuid() == 0 || testSocket else { log("daemon must run as root"); exit(1) }
    guard arguments.count == 3, arguments[1] == "--uid", let uid = UInt32(arguments[2]) else {
        log("usage: LedsHelper daemon --uid <uid>")
        exit(64)
    }
    do {
        try Daemon(allowedUID: uid).run()
    } catch {
        log("cannot open SMC: \(error)")
        exit(1)
    }
default:
    print("usage: LedsHelper probe | daemon --uid <uid>")
    exit(64)
}
