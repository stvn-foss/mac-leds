import Foundation
import LedsCore

// Runs the LedsHelper binary built next to the tests as a child process.
// The daemon listens on a scratch socket (LEDS_HELPER_SOCKET) so no root
// is needed; fan writes then fail with ERR, which is the unprivileged path.

private final class BundleMarker {}

/// LedsHelper (a test dependency) is built into the products folder that
/// holds LedsCoreTests.xctest.
let helperBinary = Bundle(for: BundleMarker.self).bundleURL
    .deletingLastPathComponent().appending(path: "LedsHelper")

struct ChildResult {
    var status: Int32
    var stdout: String
    var stderr: String
}

@discardableResult
func runHelper(_ args: [String], env: [String: String] = [:]) -> ChildResult {
    let p = Process()
    p.executableURL = helperBinary
    p.arguments = args
    // An empty value removes the variable from the child's environment.
    p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }.filter { !$0.value.isEmpty }
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    guard (try? p.run()) != nil else { return ChildResult(status: -1, stdout: "", stderr: "launch failed") }
    let o = out.fileHandleForReading.readDataToEndOfFile()
    let e = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return ChildResult(status: p.terminationStatus, stdout: String(decoding: o, as: UTF8.self), stderr: String(decoding: e, as: UTF8.self))
}

/// Sends one raw line to a Unix socket and returns the reply line.
func socketRequest(_ path: String, _ line: String?) -> String? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for (i, b) in bytes.enumerated() { buf[i] = b }
        buf[bytes.count] = 0
    }
    let ok = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard ok == 0 else { return nil }
    if let line {
        let data = Array(line.utf8)
        _ = data.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
    }
    var buffer = [UInt8](repeating: 0, count: 512)
    let n = read(fd, &buffer, buffer.count)
    guard n > 0 else { return nil }
    return String(decoding: buffer.prefix(n), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Starts the daemon on a scratch socket, waits until it accepts connections.
func startDaemon(uid: String, socket path: String) -> Process? {
    let p = Process()
    p.executableURL = helperBinary
    p.arguments = ["daemon", "--uid", uid]
    p.environment = ProcessInfo.processInfo.environment.merging(["LEDS_HELPER_SOCKET": path]) { $1 }
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
        // The socket file appears at bind(), before listen(): wait for a reply.
        if socketRequest(path, "PING\n") != nil { return p }
        usleep(20_000)
    }
    p.terminate()
    return nil
}

func scratchSocket() -> String {
    // sun_path is 104 bytes; keep the path short.
    "/tmp/leds-\(UInt32.random(in: 0...UInt32.max)).sock"
}

func runHelperDaemonChecks() {
    guard FileManager.default.isExecutableFile(atPath: helperBinary.path) else {
        check("helper binary is built next to the tests") { false }
        return
    }
    let me = String(getuid())

    check("helper: no subcommand prints usage and exits 64") {
        let r = runHelper([])
        return r.status == 64 && r.stdout.contains("usage: LedsHelper")
    }
    check("helper: probe dumps fans, groups and sensors") {
        let r = runHelper(["probe"])
        return r.status == 0 && r.stdout.contains("Fans:") && r.stdout.contains("Groups:") && r.stdout.contains("Sensors:")
    }
    check("helper: probe fails cleanly without an SMC") {
        let r = runHelper(["probe"], env: ["LEDS_SMC_SERVICE": "NoSuchService"])
        return r.status == 1 && r.stderr.contains("probe failed")
    }
    check("helper: daemon refuses to run unprivileged without a test socket") {
        let r = runHelper(["daemon", "--uid", me], env: ["LEDS_HELPER_SOCKET": ""])
        return getuid() == 0 || (r.status == 1 && r.stderr.contains("must run as root"))
    }
    check("helper: daemon rejects malformed arguments") {
        let r = runHelper(["daemon", "--uid", "x"], env: ["LEDS_HELPER_SOCKET": scratchSocket()])
        return r.status == 64 && r.stderr.contains("usage: LedsHelper daemon")
    }
    check("helper: daemon exits when the SMC cannot be opened") {
        let r = runHelper(["daemon", "--uid", me], env: ["LEDS_HELPER_SOCKET": scratchSocket(), "LEDS_SMC_SERVICE": "NoSuchService"])
        return r.status == 1 && r.stderr.contains("cannot open SMC")
    }
    check("helper: daemon rejects a socket path that is too long") {
        let r = runHelper(["daemon", "--uid", me], env: ["LEDS_HELPER_SOCKET": "/tmp/" + String(repeating: "x", count: 200)])
        return r.status == 1 && r.stderr.contains("socket path too long")
    }
    check("helper: daemon reports a bind failure") {
        let r = runHelper(["daemon", "--uid", me], env: ["LEDS_HELPER_SOCKET": "/nonexistent-dir/leds.sock"])
        return r.status == 1 && r.stderr.contains("bind() failed")
    }

    let path = scratchSocket()
    guard let daemon = startDaemon(uid: me, socket: path) else {
        check("helper: daemon starts on a scratch socket") { false }
        return
    }
    check("helper: daemon answers PING with its version") { socketRequest(path, "PING\n") == "OK \(HelperConstants.version)" }
    runDaemonProcessChecks(socket: path)
    check("helper: daemon rejects an unknown command") { socketRequest(path, "RM -rf /\n") == "ERR bad command" }
    check("helper: daemon rejects an empty request") { socketRequest(path, nil) == "ERR bad command" }
    check("helper: daemon reports fan writes it cannot make") {
        // Unprivileged SMC writes are refused, so the engine answers ERR.
        // With every fan in auto and no `Ftst` override (M1) there is
        // nothing to write, and the answer is OK.
        let writes = (try? SMC()).map { smc in (try? smc.read("Ftst")) != nil || smc.fans().contains { $0.isManual } } ?? false
        return socketRequest(path, "FAN_AUTO_ALL\n")?.hasPrefix(getuid() == 0 || !writes ? "OK" : "ERR") ?? false
    }
    check("helper: daemon runs purge and reports its exit status") {
        // Unprivileged, /usr/sbin/purge refuses and exits non-zero.
        socketRequest(path, "PURGE\n")?.hasPrefix(getuid() == 0 ? "OK" : "ERR purge exited") ?? false
    }
    check("helper: daemon watchdog fires without fans to restore") {
        // The watchdog timer first fires 10 s after start; the daemon must survive it.
        Thread.sleep(forTimeInterval: 10.5)
        return socketRequest(path, "PING\n") == "OK \(HelperConstants.version)"
    }
    check("helper: daemon shuts down on SIGTERM and removes its socket") {
        daemon.terminate()
        daemon.waitUntilExit()
        return daemon.terminationStatus == 0 && !FileManager.default.fileExists(atPath: path)
    }

    let strangerPath = scratchSocket()
    if let stranger = startDaemon(uid: String(getuid() &+ 4242), socket: strangerPath) {
        check("helper: daemon refuses peers other than the allowed uid") {
            getuid() == 0 || socketRequest(strangerPath, "PING\n") == "ERR unauthorized"
        }
        kill(stranger.processIdentifier, SIGINT)
        stranger.waitUntilExit()
    } else {
        check("helper: second daemon starts") { false }
    }
}
