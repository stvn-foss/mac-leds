import Foundation
@testable import LedsCore

@MainActor
func makeModel() -> AppModel {
    let p = Preferences(defaults: scratchDefaults())
    p.refreshInterval = 0.5
    return AppModel(preferences: p)
}

/// Login items that only record what the model asked for.
final class FakeLoginItem: @unchecked Sendable {
    var enabled = false
    var fail = false
    var control: LoginItemControl {
        LoginItemControl(isEnabled: { [self] in enabled }, setEnabled: { [self] on in
            struct Refused: LocalizedError { var errorDescription: String? { "refused" } }
            if fail { throw Refused() }
            enabled = on
        })
    }
}

func runAppModelChecks() {
    MainActor.assumeIsolated {
        check("AppModel turns launch at login on and off, and reports errors") {
            let login = FakeLoginItem()
            SystemHooks.loginItem = login.control
            defer { SystemHooks.loginItem = .mainApp }
            let m = makeModel()
            m.setLaunchAtLogin(true)
            let on = m.launchAtLogin && m.launchAtLoginError == nil
            login.fail = true
            m.setLaunchAtLogin(false)
            return on && m.launchAtLogin && m.launchAtLoginError == "refused"
        }
        check("AppModel default init reads the user's settings without changing them") {
            AppModel().preferences.refreshInterval > 0
        }
        check("AppModel keeps the newest 20 automation events") {
            let m = makeModel()
            for i in 0..<25 { m.log("event \(i)") }
            return m.automationLog.count == 20 && m.automationLog.first?.message == "event 24"
        }
        check("AppModel applies the refresh interval once and follows the sensor setting") {
            let m = makeModel()
            m.preferences.monitorAllSensors = true
            m.applyInterval()
            m.applyInterval()  // same interval: the monitor is not restarted
            return m.monitor.includeAllSensors
        }

        let server = okHelper()
        defer { server.stop() }

        check("AppModel engages the fan trigger when hot and releases it when cool") {
            let m = makeModel()
            let p = m.preferences
            p.fanTriggerEnabled = true
            p.fanTriggerThreshold = 1  // any real reading is hotter
            m.fanTriggerMinimumHold = 0
            m.start()
            let engaged = pump(15) { m.fanTriggerEngaged && m.fans.mode == .boost }
            p.fanTriggerThreshold = 200
            let released = pump(15) { !m.fanTriggerEngaged && m.fans.mode == .auto }
            return engaged && released && m.automationLog.contains { $0.message.hasPrefix("Fans Boost") }
                && m.automationLog.contains { $0.message.hasPrefix("Fans Auto") }
        }
        check("AppModel lets go of the trigger when the user picks another mode") {
            let m = makeModel()
            let p = m.preferences
            p.fanTriggerEnabled = true
            p.fanTriggerThreshold = 1
            m.start()
            pump(15) { m.fanTriggerEngaged && m.fans.mode == .boost }
            _ = runAsync { await m.fans.apply(.max, fans: [], boostPercent: 50) }
            return pump(15) { !m.fanTriggerEngaged } && m.fans.mode == .max
        }
        check("AppModel backs off after the fan trigger fails to engage") {
            let refusing = FakeHelperServer { $0 == "PING" ? "OK \(HelperConstants.version)" : $0.hasPrefix("FAN_SET") ? "ERR busy" : "OK" }
            defer { refusing.stop(); setenv("LEDS_HELPER_SOCKET", server.path, 1) }
            let m = makeModel()
            let p = m.preferences
            p.fanTriggerEnabled = true
            p.fanTriggerThreshold = 1
            m.start()
            let failed = pump(15) { m.automationLog.contains { $0.message.contains("failed") } }
            pump(3) { false }  // about six samples at 0.5 s
            let sets = refusing.requests.filter { $0.hasPrefix("FAN_SET") }.count
            let attempts = m.automationLog.filter { $0.message.hasPrefix("Fans Boost:") }.count
            // The first refused fan stops the apply, which then rolls back.
            return failed && attempts == 1 && sets == 1 && refusing.requests.last == "FAN_AUTO_ALL" && !m.fanTriggerEngaged
        }
        check("AppModel keeps the trigger engaged when releasing the fans fails") {
            let refusing = FakeHelperServer { $0 == "PING" ? "OK \(HelperConstants.version)" : $0 == "FAN_AUTO_ALL" ? "ERR busy" : "OK" }
            defer { refusing.stop(); setenv("LEDS_HELPER_SOCKET", server.path, 1) }
            let m = makeModel()
            let p = m.preferences
            p.fanTriggerEnabled = true
            p.fanTriggerThreshold = 1
            m.fanTriggerMinimumHold = 0
            m.start()
            let engaged = pump(15) { m.fanTriggerEngaged && m.fans.mode == .boost }
            p.fanTriggerThreshold = 200
            let retried = pump(15) { m.automationLog.contains { $0.message.hasPrefix("Fans Auto failed") } }
            return engaged && retried && m.fanTriggerEngaged && m.fans.mode == .boost
        }
        check("AppModel runs automatic memory cleanup") {
            let m = makeModel()
            let p = m.preferences
            p.autoMemoryClean = true
            p.autoMemoryTrigger = .usage
            p.autoMemoryThreshold = 0
            m.start()
            return pump(20) { m.automationLog.contains { $0.message.hasPrefix("Auto RAM cleanup") } }
        }
        check("AppModel logs nothing when automatic memory cleanup fails") {
            let failing = FakeHelperServer { $0 == "PURGE" ? "ERR purge exited 1" : "OK \(HelperConstants.version)" }
            defer { failing.stop(); setenv("LEDS_HELPER_SOCKET", server.path, 1) }
            let m = makeModel()
            let p = m.preferences
            p.autoMemoryClean = true
            p.autoMemoryTrigger = .usage
            p.autoMemoryThreshold = 0
            m.start()
            let attempted = pump(20) { failing.requests.contains("PURGE") && !m.memoryCleaner.running }
            pump(0.5) { false }
            return attempted && m.memoryCleaner.lastResult?.contains("purge exited 1") == true
                && !m.automationLog.contains { $0.message.hasPrefix("Auto RAM cleanup") }
        }
        check("AppModel runs automatic disk cleanup in the scratch root") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let m = makeModel()
                let p = m.preferences
                p.autoDiskClean = true
                p.autoDiskThresholdGB = 1_000_000  // free space is always below this
                p.autoDiskCategories = [.logs, .trash]  // .trash only reachable by code, never the UI
                let rec = ScriptRecorder(ScriptResult(status: 0, stderr: ""))
                rec.install()
                defer { SystemHooks.appleScript = { await AppleScript.execute($0) } }
                m.start()
                let ran = pump(20) { m.automationLog.contains { $0.message.hasPrefix("Auto disk cleanup") } }
                let logsLeft = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Library/Logs").path))?.count
                return ran && logsLeft == 0 && !rec.sources.contains { $0.contains("empty trash") }
            }
        }
        check("AppModel applies the age from Preferences to manual and automatic cleanup") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let logs = root.appending(path: "Library/Logs")
            let caches = root.appending(path: "Library/Caches")
            seedAgedItem(in: logs, name: "stale", days: 20)
            seedAgedItem(in: caches, name: "stale", days: 20)
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let m = makeModel()
                let p = m.preferences
                p.cleanupMinimumAges[.logs] = .weeks2
                p.cleanupMinimumAges[.userCaches] = .weeks2
                _ = runAsync { await m.diskCleaner.scan() }
                let counted = m.diskCleaner.scans[.userCaches]?.items
                _ = runAsync { await m.diskCleaner.clean([.userCaches]) }
                let cachesLeft = try? FileManager.default.contentsOfDirectory(atPath: caches.path)
                p.autoDiskClean = true
                p.autoDiskThresholdGB = 1_000_000  // free space is always below this
                p.autoDiskCategories = [.logs]
                m.start()
                let ran = pump(20) { m.automationLog.contains { $0.message.hasPrefix("Auto disk cleanup") } }
                let logsLeft = try? FileManager.default.contentsOfDirectory(atPath: logs.path)
                return counted == 1 && cachesLeft == ["demo"] && ran && logsLeft == ["demo"]
            }
        }
    }
}

func runSimulatedFanChecks() {
    check("simulated fans clamp, force and release individually") {
        let f = SimulatedFans(count: 2, minimum: 1000, maximum: 5000)
        try? f.setFan(0, rpm: 9000)
        try? f.setFan(1, rpm: 3000)
        let forced = f.fans().map(\.current) == [5000, 3000] && f.fans().allSatisfy(\.isManual)
        try? f.setFanAuto(0)
        let single = !f.fans()[0].isManual && f.fans()[0].current == 1000 && f.fans()[1].isManual
        try? f.setAllFansAuto()
        return forced && single && f.fans().allSatisfy { !$0.isManual }
    }
    check("simulated fans reject unknown fan ids") {
        let f = SimulatedFans()
        let set = (try? f.setFan(5, rpm: 1)) == nil
        let auto = (try? f.setFanAuto(-1)) == nil
        return set && auto && f.fans().count == 2
    }
    check("fake system reads LEDS_FAKE_SYSTEM") {
        withEnv(["LEDS_FAKE_SYSTEM": "1"]) { FakeSystem.requested } && withEnv(["LEDS_FAKE_SYSTEM": nil]) { !FakeSystem.requested }
    }
    check("fake system installs stand-ins and restores nothing real") {
        let saved = (SystemHooks.appleScript, SystemHooks.loginItem, SystemHooks.bundledHelper, SystemHooks.helperTransport)
        defer {
            (SystemHooks.appleScript, SystemHooks.loginItem, SystemHooks.bundledHelper, SystemHooks.helperTransport) = saved
        }
        return withEnv(["LEDS_CLEANUP_ROOT": nil]) {
            let defaults = FakeSystem.install()
            let root = ProcessInfo.processInfo.environment["LEDS_CLEANUP_ROOT"]
            defer { root.map { try? FileManager.default.removeItem(atPath: $0) } }
            let pong = try? HelperSocket.send(.ping)
            let rejected = (try? HelperSocket.send(.fanSet(id: 9, rpm: 2000))) == nil
            let script = runAsync { await SystemHooks.appleScript("return 1") }
            try? SystemHooks.loginItem.setEnabled(true)
            return pong == "OK \(HelperConstants.version)" && rejected && script??.status == 0
                && FakeSystem.scripts.last == "return 1" && SystemHooks.loginItem.isEnabled()
                && root?.contains("leds-fake-") == true && defaults !== UserDefaults.standard
        }
    }
}
