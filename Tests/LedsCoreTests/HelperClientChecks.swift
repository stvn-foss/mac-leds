import Foundation
@testable import LedsCore

/// In-process stand-in for LedsHelper on a scratch Unix socket. `reply`
/// maps each request line to a reply line; nil closes without replying.
final class FakeHelperServer: @unchecked Sendable {
    let path = "/tmp/leds-fake-\(UInt32.random(in: 0...UInt32.max)).sock"
    private let fd: Int32
    private let lock = NSLock()
    private var _requests: [String] = []
    var reply: @Sendable (String) -> String?

    var requests: [String] { lock.lock(); defer { lock.unlock() }; return _requests }

    init(reply: @escaping @Sendable (String) -> String?) {
        self.reply = reply
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        _ = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        listen(fd, 8)
        let thread = Thread { [self] in serve() }
        thread.start()
        setenv("LEDS_HELPER_SOCKET", path, 1)
    }

    private func serve() {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { return }
            var buffer = [UInt8](repeating: 0, count: 256)
            let n = read(client, &buffer, buffer.count)
            let line = String(decoding: buffer.prefix(max(0, n)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            lock.lock(); _requests.append(line); lock.unlock()
            if let answer = reply(line) {
                let data = Array((answer + "\n").utf8)
                _ = data.withUnsafeBufferPointer { write(client, $0.baseAddress, $0.count) }
            }
            close(client)
        }
    }

    func stop() {
        shutdown(fd, SHUT_RDWR)
        close(fd)
        unlink(path)
        unsetenv("LEDS_HELPER_SOCKET")
    }
}

/// Records AppleScript sources and answers with a fixed result.
final class ScriptRecorder: @unchecked Sendable {
    var sources: [String] = []
    var result: ScriptResult?

    init(_ result: ScriptResult?) { self.result = result }

    func install() {
        SystemHooks.appleScript = { [self] source in
            sources.append(source)
            return result
        }
    }
}

func okHelper() -> FakeHelperServer {
    FakeHelperServer { $0 == "PING" ? "OK \(HelperConstants.version)" : "OK" }
}

func runHelperClientChecks() {
    // MARK: AppleScript / AdminShell

    check("default AppleScript hook runs osascript") {
        runAsync { await SystemHooks.appleScript("return 1") }??.status == 0
    }
    check("login item control: state, apply and a harmless unregister") {
        var calls: [String] = []
        try? LoginItemControl.apply(true, register: { calls.append("on") }, unregister: { calls.append("off") })
        try? LoginItemControl.apply(false, register: { calls.append("on") }, unregister: { calls.append("off") })
        // Unregistering a login item that is not registered changes nothing (it throws).
        let enabled = LoginItemControl.mainApp.isEnabled()
        if !enabled { try? LoginItemControl.mainApp.setEnabled(false) }
        return calls == ["on", "off"] && LoginItemControl.mainApp.isEnabled() == enabled
    }
    check("AppleScript runs osascript and reports status and stderr") {
        let ok = runAsync { await AppleScript.execute("return 1") }
        let bad = runAsync { await AppleScript.execute("error \"boom\" number 7") }
        let missing = runAsync { await AppleScript.execute("return 1", osascript: URL(fileURLWithPath: "/nonexistent")) }
        return ok??.status == 0 && bad??.status != 0 && (bad??.stderr.contains("boom") ?? false) && missing! == nil
    }
    check("AdminShell escapes quotes and backslashes into the admin prompt script") {
        AdminShell.source(#"echo "a\b""#, prompt: #"say "hi" C:\x"#)
            == #"do shell script "echo \"a\\b\"" with prompt "say \"hi\" C:\\x" with administrator privileges"#
    }
    check("AdminShell maps cancel, failure and launch errors") {
        let rec = ScriptRecorder(ScriptResult(status: 1, stderr: "execution error: User canceled. (-128)"))
        rec.install()
        let cancelled = runAsync { () async -> String? in
            do { try await AdminShell.run("true", prompt: "p"); return nil } catch { return error.localizedDescription }
        }
        rec.result = ScriptResult(status: 1, stderr: "  denied \n")
        let failed = runAsync { () async -> String? in
            do { try await AdminShell.run("true", prompt: "p"); return nil } catch { return error.localizedDescription }
        }
        rec.result = nil
        let unlaunched = runAsync { () async -> String? in
            do { try await AdminShell.run("true", prompt: "p"); return nil } catch { return error.localizedDescription }
        }
        rec.result = ScriptResult(status: 0, stderr: "")
        let ok = runAsync { () async -> String? in
            do { try await AdminShell.run("true", prompt: "p"); return "ok" } catch { return error.localizedDescription }
        }
        return cancelled == "Cancelled." && failed == "denied" && unlaunched == "Could not run osascript." && ok == "ok"
    }

    // MARK: HelperSocket

    /// Writes `pieces` to one end of a socket pair, then closes it, and reads a line from the other.
    func readLine(_ pieces: [String], limit: Int = 255) -> String? {
        var fds: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return nil }
        defer { close(fds[0]) }
        for piece in pieces { _ = Array(piece.utf8).withUnsafeBufferPointer { write(fds[1], $0.baseAddress, $0.count) } }
        close(fds[1])
        return HelperSocket.readLine(fds[0], limit: limit)
    }
    check("readLine joins a line delivered in pieces and stops at the newline") {
        readLine(["FAN_", "SET 0 ", "3000\nignored"]) == "FAN_SET 0 3000"
    }
    check("readLine accepts a last line without a newline and rejects an empty stream") {
        readLine(["PING"]) == "PING" && readLine([]) == nil
    }
    check("readLine rejects a line over the limit") {
        readLine([String(repeating: "A", count: 300) + "\n"]) == nil
            && readLine([String(repeating: "A", count: 300)]) == nil
            && readLine([String(repeating: "A", count: 255) + "\n"])?.count == 255
    }
    check("HelperSocket refuses a socket path longer than sun_path") {
        HelperSocket.address(String(repeating: "a", count: 104)) == nil
            && HelperSocket.address(String(repeating: "a", count: 103)) != nil
    }
    check("HelperSocket reports a too-long socket path as an I/O error") {
        withEnv(["LEDS_HELPER_SOCKET": "/tmp/" + String(repeating: "a", count: 200)]) {
            do { _ = try HelperSocket.send(.ping); return false } catch HelperError.io(let m) { return m == "socket path too long" } catch { return false }
        }
    }
    check("HelperSocket reports notRunning without a helper") {
        setenv("LEDS_HELPER_SOCKET", "/tmp/leds-none-\(UUID().uuidString.prefix(8)).sock", 1)
        defer { unsetenv("LEDS_HELPER_SOCKET") }
        do { _ = try HelperSocket.send(.ping); return false } catch HelperError.notRunning { return true } catch { return false }
    }
    check("HelperSocket reports io when socket() fails") {
        do { _ = try HelperSocket.send(.ping, makeSocket: { -1 }); return false } catch HelperError.io(let s) { return s.hasPrefix("socket()") } catch { return false }
    }
    check("HelperSocket reports io on a short write") {
        let server = okHelper()
        defer { server.stop() }
        do { _ = try HelperSocket.send(.ping, writeBytes: { _, _ in -1 }); return false } catch HelperError.io(let s) { return s.hasPrefix("write") } catch { return false }
    }
    check("HelperSocket returns OK replies and maps ERR to rejected") {
        let server = FakeHelperServer { $0 == "PING" ? "OK 2" : "ERR nope" }
        defer { server.stop() }
        let pong = try? HelperSocket.send(.ping)
        var rejected = ""
        do { _ = try HelperSocket.send(.purge) } catch HelperError.rejected(let why) { rejected = why } catch {}
        return pong == "OK 2" && rejected == "nope" && server.requests == ["PING", "PURGE"]
    }
    check("HelperSocket reports io when the helper closes without replying") {
        let server = FakeHelperServer { _ in nil }
        defer { server.stop() }
        do { _ = try HelperSocket.send(.ping, timeout: 1); return false } catch HelperError.io(let s) { return s == "no reply" } catch { return false }
    }

    MainActor.assumeIsolated {
        // MARK: HelperManager

        check("HelperManager detects running, outdated and missing helpers") {
            let running = okHelper()
            let m = HelperManager()
            m.refresh()
            let ready = pump { m.state == .running } && m.isReady
            running.stop()
            let old = FakeHelperServer { _ in "OK 1" }
            m.refresh()
            let outdated = pump { m.state == .outdated(installed: 1) }
            old.stop()
            let unversioned = FakeHelperServer { _ in "OK" }
            m.refresh()
            let noVersion = pump { m.state == .outdated(installed: 0) }
            unversioned.stop()
            // Point at an empty path: the real helper may be installed at the default socket.
            setenv("LEDS_HELPER_SOCKET", "/tmp/leds-none-\(UUID().uuidString.prefix(8)).sock", 1)
            defer { unsetenv("LEDS_HELPER_SOCKET") }
            m.refresh()
            let missing = pump { m.state == .notInstalled }
            return ready && outdated && noVersion && missing
        }
        check("HelperManager probe: no answer is unresponsive, not missing") {
            let silent = FakeHelperServer { _ in nil }
            defer { silent.stop() }
            return HelperManager.probe(previous: .unknown) == .unresponsive
                && HelperManager.probe(previous: .notInstalled) == .unresponsive
        }
        check("HelperManager probe: a running helper survives one slow answer") {
            let silent = FakeHelperServer { _ in nil }
            defer { silent.stop() }
            return HelperManager.probe(previous: .running) == .running
        }
        check("HelperManager ignores a refresh that finishes after a newer one") {
            let slow = FakeHelperServer { _ in Thread.sleep(forTimeInterval: 0.5); return "OK 1" }
            let m = HelperManager()
            m.refresh()
            Thread.sleep(forTimeInterval: 0.1)  // the slow probe is now in flight
            slow.stop()
            let fast = okHelper()
            defer { fast.stop() }
            m.refresh()
            let running = pump { m.state == .running }
            Thread.sleep(forTimeInterval: 0.6)
            _ = pump(0.2) { false }
            return running && m.state == .running
        }
        check("HelperManager install reports a missing bundled helper") {
            // The test runner is not an app bundle, so the default location has no helper.
            SystemHooks.bundledHelper = nil
            let m = HelperManager()
            _ = runAsync { await m.install() }
            return m.lastError?.contains("missing from the app bundle") == true && !m.busy
        }
        check("HelperManager install runs the admin script and refreshes") {
            SystemHooks.bundledHelper = helperBinary
            defer { SystemHooks.bundledHelper = nil }
            let rec = ScriptRecorder(ScriptResult(status: 0, stderr: ""))
            rec.install()
            let server = okHelper()
            defer { server.stop() }
            let m = HelperManager()
            _ = runAsync { await m.install() }
            let refreshed = pump { m.state == .running }
            let script = rec.sources.first ?? ""
            return m.lastError == nil && refreshed && script.contains("launchctl bootstrap system")
                && script.contains("with administrator privileges") && script.contains(helperBinary.path)
        }
        check("HelperManager install surfaces a cancelled prompt") {
            SystemHooks.bundledHelper = helperBinary
            defer { SystemHooks.bundledHelper = nil }
            ScriptRecorder(ScriptResult(status: 1, stderr: "(-128)")).install()
            let m = HelperManager()
            _ = runAsync { await m.install() }
            return m.lastError == "Cancelled."
        }
        check("HelperManager uninstall restores fans, removes files and reports errors") {
            let rec = ScriptRecorder(ScriptResult(status: 0, stderr: ""))
            rec.install()
            let server = okHelper()
            defer { server.stop() }
            let m = HelperManager()
            _ = runAsync { await m.uninstall() }
            let okRun = m.lastError == nil && server.requests.first == "FAN_AUTO_ALL" && (rec.sources.first?.contains("/bin/rm -f") ?? false)
            rec.result = ScriptResult(status: 1, stderr: "nope")
            _ = runAsync { await m.uninstall() }
            return okRun && m.lastError == "nope" && !m.busy
        }

        // MARK: FanController

        check("FanController refuses to apply without a ready helper") {
            let f = FanController(helper: HelperManager())
            _ = runAsync { await f.apply(.max, fans: [], boostPercent: 70) }
            return f.lastError == HelperError.notRunning.localizedDescription && f.mode == .auto
        }
        check("FanController applies modes, heartbeats and restores auto") {
            let server = okHelper()
            defer { server.stop() }
            let helper = HelperManager()
            helper.refresh()
            pump { helper.isReady }
            let f = FanController(helper: helper)
            let fan = FanInfo(id: 0, current: 0, minimum: 2000, maximum: 6000, target: 0, isManual: false)
            f.customRPM = 3333
            _ = runAsync { await f.apply(.custom, fans: [fan], boostPercent: 50) }
            let custom = f.mode == .custom && f.lastError == nil && f.targetRPM(for: .boost, fan: fan, boostPercent: 50) == 4000
            f.heartbeat()  // just applied: within 10 s, no ping
            pump(0.3) { false }
            let pingsBefore = server.requests.filter { $0 == "PING" }.count
            f.restoreAutoBlocking()
            f.restoreAutoBlocking()  // already auto: no second request
            _ = runAsync { await f.apply(.auto, fans: [fan], boostPercent: 50) }
            return custom && pingsBefore == 1 && f.mode == .auto
                && server.requests == ["PING", "FAN_SET 0 3333", "FAN_AUTO_ALL", "FAN_AUTO_ALL"]
        }
        check("FanController heartbeat pings once the last contact is stale") {
            let server = okHelper()
            defer { server.stop() }
            let helper = HelperManager()
            helper.refresh()
            pump { helper.isReady }
            let f = FanController(helper: helper)
            _ = runAsync { await f.apply(.max, fans: [], boostPercent: 50) }
            f.heartbeat(now: Date().addingTimeInterval(11))
            return pump { server.requests.filter { $0 == "PING" }.count == 2 }
        }
        check("FanController reports a helper error") {
            let server = FakeHelperServer { $0 == "PING" ? "OK \(HelperConstants.version)" : "ERR busy" }
            defer { server.stop() }
            let helper = HelperManager()
            helper.refresh()
            pump { helper.isReady }
            let f = FanController(helper: helper)
            let fan = FanInfo(id: 0, current: 0, minimum: 2000, maximum: 6000, target: 0, isManual: false)
            _ = runAsync { await f.apply(.max, fans: [fan], boostPercent: 50) }
            return f.lastError == "Helper refused the request: busy" && f.mode == .auto
        }

        check("FanController rolls back a manual mode that failed part-way") {
            let server = FakeHelperServer { $0 == "FAN_SET 1 6000" ? "ERR busy" : $0 == "PING" ? "OK \(HelperConstants.version)" : "OK" }
            defer { server.stop() }
            let helper = HelperManager()
            helper.refresh()
            pump { helper.isReady }
            let f = FanController(helper: helper)
            let fans = [0, 1].map { FanInfo(id: $0, current: 0, minimum: 2000, maximum: 6000, target: 0, isManual: false) }
            _ = runAsync { await f.apply(.max, fans: fans, boostPercent: 50) }
            return f.mode == .auto && !f.mayBeForced && f.lastError == "Helper refused the request: busy"
                && server.requests == ["PING", "FAN_SET 0 6000", "FAN_SET 1 6000", "FAN_AUTO_ALL"]
        }
        check("FanController still restores on quit when the rollback failed") {
            let server = FakeHelperServer { $0 == "PING" ? "OK \(HelperConstants.version)" : "ERR busy" }
            defer { server.stop() }
            let helper = HelperManager()
            helper.refresh()
            pump { helper.isReady }
            let f = FanController(helper: helper)
            let fan = FanInfo(id: 0, current: 0, minimum: 2000, maximum: 6000, target: 0, isManual: false)
            _ = runAsync { await f.apply(.max, fans: [fan], boostPercent: 50) }
            let flagged = f.mode == .auto && f.mayBeForced
            f.restoreAutoBlocking()
            return flagged && server.requests.last == "FAN_AUTO_ALL" && server.requests.filter { $0 == "FAN_AUTO_ALL" }.count == 2
        }

        // MARK: MemoryCleaner

        check("MemoryCleaner purges through a ready helper") {
            let server = okHelper()
            defer { server.stop() }
            let helper = HelperManager()
            helper.refresh()
            pump { helper.isReady }
            let c = MemoryCleaner(helper: helper)
            let ok = runAsync { await c.clean(interactive: false) }
            return ok == true && c.lastRun != nil && (c.lastResult?.hasPrefix("Freed") ?? false) && server.requests.last == "PURGE"
        }
        check("MemoryCleaner reports freed memory, never negative") {
            let server = okHelper()
            defer { server.stop() }
            let helper = HelperManager()
            helper.refresh()
            pump { helper.isReady }
            var frees: [UInt32] = [100, 300, 300, 100]
            let sampler = MemorySampler(vmStatistics: { stats in
                stats.free_count = frees.removeFirst()
                return KERN_SUCCESS
            }, sysctlByName: { _, _, _ in -1 })
            let c = MemoryCleaner(helper: helper, sampler: sampler)
            _ = runAsync { await c.clean(interactive: false) }
            let grew = c.lastResult
            _ = runAsync { await c.clean(interactive: false) }
            return grew != "Freed 0 B of cached memory" && c.lastResult == "Freed 0 B of cached memory"
        }
        check("MemoryCleaner skips automatic runs without the helper") {
            let c = MemoryCleaner(helper: HelperManager())
            return runAsync { await c.clean(interactive: false) } == false && c.lastRun == nil
        }
        check("MemoryCleaner falls back to the admin prompt when interactive") {
            let rec = ScriptRecorder(ScriptResult(status: 0, stderr: ""))
            rec.install()
            let c = MemoryCleaner(helper: HelperManager())
            let ok = runAsync { await c.clean(interactive: true) }
            rec.result = ScriptResult(status: 1, stderr: "(-128)")
            let cancelled = runAsync { await c.clean(interactive: true) }
            return ok == true && cancelled == false && c.lastResult == "Cancelled." && rec.sources.first?.contains("/usr/sbin/purge") == true
        }
        check("MemoryCleaner ignores a second run while one is in flight") {
            let server = FakeHelperServer { line in
                if line == "PURGE" { usleep(300_000) }
                return "OK \(HelperConstants.version)"
            }
            defer { server.stop() }
            let helper = HelperManager()
            helper.refresh()
            pump { helper.isReady }
            let c = MemoryCleaner(helper: helper)
            let first = AsyncBox<Bool>()
            Task { @MainActor in first.value = await c.clean(interactive: false) }
            pump { c.running }
            let second = runAsync { await c.clean(interactive: false) }
            pump { first.value != nil }
            return second == false && first.value == true
        }
    }
}
