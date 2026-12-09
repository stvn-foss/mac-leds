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
                p.autoDiskCategories = [.logs]
                m.start()
                let ran = pump(20) { m.automationLog.contains { $0.message.hasPrefix("Auto disk cleanup") } }
                let logsLeft = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Library/Logs").path))?.count
                return ran && logsLeft == 0
            }
        }
    }
}
