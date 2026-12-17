import AppKit
import LedsCore
import LedsTestSupport
import ServiceManagement

/// `Leds --selftest` drives the same model calls the dropdown and settings
/// controls make (fan modes, Free up RAM, automation, launch at login),
/// prints PASS/FAIL lines and quits. User settings changed for the test are
/// restored afterwards. Run disk automation only with LEDS_CLEANUP_ROOT set
/// to a scratch folder; without it that step is skipped.
@MainActor
enum SelfTest {
    static var requested: Bool { CommandLine.arguments.contains("--selftest") }

    private(set) static var failures = 0

    private static func report(_ ok: Bool, _ name: String, _ detail: String) {
        if !ok { failures += 1 }
        print("\(ok ? "PASS" : "FAIL") \(name): \(detail)")
        fflush(stdout)
    }

    private static func fanLine(_ fans: [FanInfo]) -> String {
        fans.map { "fan\($0.id) \(Int($0.current))rpm target=\(Int($0.target)) manual=\($0.isManual)" }.joined(separator: ", ")
    }

    /// Polls `condition` every 0.5 s until it holds or `timeout` passes.
    private static func wait(_ timeout: TimeInterval, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return condition()
    }

    static func run(model: AppModel) {
        Task { @MainActor in
            let m = model.monitor
            let p = model.preferences
            _ = await wait(10) { model.helper.state != .unknown && !m.fans.isEmpty }
            report(model.helper.isReady, "helper", model.helper.state.title)

            // Fan modes, exactly as the dropdown segmented control calls them.
            if model.helper.isReady, let fan = m.fans.first {
                let boostTarget = fan.minimum + (fan.maximum - fan.minimum) * p.fanBoostPercent / 100
                for (mode, target) in [(FanMode.boost, boostTarget), (.max, fan.maximum)] {
                    await model.fans.apply(mode, fans: m.fans, boostPercent: p.fanBoostPercent)
                    let reached = await wait(20) {
                        m.fans.allSatisfy { $0.isManual && abs($0.current - target) < 150 }
                    }
                    report(reached && model.fans.mode == mode, "fans \(mode.title)",
                           "target \(Int(target)) rpm → \(fanLine(m.fans))\(model.fans.lastError.map { " error: \($0)" } ?? "")")
                }
                await model.fans.apply(.auto, fans: m.fans, boostPercent: p.fanBoostPercent)
                let auto = await wait(10) { m.fans.allSatisfy { !$0.isManual } }
                report(auto && model.fans.mode == .auto, "fans Auto", fanLine(m.fans))

                // Temperature trigger: a threshold below the current CPU
                // reading must engage Boost; one far above must release it.
                let saved = (p.fanTriggerEnabled, p.fanTriggerSensor, p.fanTriggerThreshold, p.fanTriggerMode)
                let savedHold = model.fanTriggerMinimumHold
                model.fanTriggerMinimumHold = 0
                p.fanTriggerSensor = .cpu
                p.fanTriggerMode = .boost
                p.fanTriggerThreshold = 20
                p.fanTriggerEnabled = true
                let cpu = m.temperatures.groups[.cpu] ?? 0
                let engaged = await wait(40) {
                    model.fanTriggerEngaged && model.fans.mode == .boost && m.fans.allSatisfy { $0.isManual }
                }
                report(engaged, "fan trigger engages", "CPU \(Int(cpu))°C ≥ 20°C → mode \(model.fans.mode.title), \(fanLine(m.fans))")
                p.fanTriggerThreshold = 120
                let released = await wait(30) {
                    !model.fanTriggerEngaged && model.fans.mode == .auto && m.fans.allSatisfy { !$0.isManual }
                }
                report(released, "fan trigger releases", "threshold 120°C → mode \(model.fans.mode.title), \(fanLine(m.fans))")
                (p.fanTriggerEnabled, p.fanTriggerSensor, p.fanTriggerThreshold, p.fanTriggerMode) = saved
                model.fanTriggerMinimumHold = savedHold
            }

            // Free up RAM button.
            let freeBefore = m.memory.free
            let cleaned = await model.memoryCleaner.clean(interactive: false)
            report(cleaned, "Free up RAM", "\(model.memoryCleaner.lastResult ?? "-") (free before \(Format.memory(freeBefore)))")

            // Automatic RAM cleanup: enable with a threshold the current usage exceeds.
            let savedMem = (p.autoMemoryClean, p.autoMemoryTrigger, p.autoMemoryThreshold)
            p.autoMemoryTrigger = .usage
            p.autoMemoryThreshold = 1
            p.autoMemoryClean = true
            let autoMem = await wait(20) { model.automationLog.contains { $0.message.hasPrefix("Auto RAM cleanup") } }
            (p.autoMemoryClean, p.autoMemoryTrigger, p.autoMemoryThreshold) = savedMem
            report(autoMem, "auto RAM cleanup", model.automationLog.first { $0.message.hasPrefix("Auto RAM") }?.message ?? "did not fire")

            // Automatic disk cleanup against the scratch root.
            if let root = ProcessInfo.processInfo.environment["LEDS_CLEANUP_ROOT"] {
                let caches = URL(fileURLWithPath: root).appending(path: "Library/Caches")
                let before = (try? FileManager.default.contentsOfDirectory(atPath: caches.path))?.count ?? 0
                let savedDisk = (p.autoDiskClean, p.autoDiskThresholdGB, p.autoDiskCategories)
                p.autoDiskCategories = [.userCaches, .logs]
                p.autoDiskThresholdGB = 100_000 // far above free space, so it triggers now
                p.autoDiskClean = true
                let autoDisk = await wait(30) { model.automationLog.contains { $0.message.hasPrefix("Auto disk cleanup") } }
                (p.autoDiskClean, p.autoDiskThresholdGB, p.autoDiskCategories) = savedDisk
                let after = (try? FileManager.default.contentsOfDirectory(atPath: caches.path))?.count ?? -1
                report(autoDisk && before > 0 && after == 0, "auto disk cleanup",
                       "\(model.automationLog.first { $0.message.hasPrefix("Auto disk") }?.message ?? "did not fire"); scratch cache items \(before) → \(after)")
            } else {
                print("SKIP auto disk cleanup: LEDS_CLEANUP_ROOT not set")
            }

            // Launch at login: register, confirm, then return to the prior state.
            let wasEnabled = model.launchAtLogin
            model.setLaunchAtLogin(true)
            let status = SMAppService.mainApp.status
            // Fake-system runs keep login items in memory; check the model instead.
            let registered = RunnerOptions.fakeSystem ? model.launchAtLogin : status == .enabled || status == .requiresApproval
            if !wasEnabled { model.setLaunchAtLogin(false) }
            report(registered, "launch at login", "status after register: \(status == .enabled ? "enabled" : status == .requiresApproval ? "requires approval" : "\(status.rawValue)")\(model.launchAtLoginError.map { " error: \($0)" } ?? ""); restored to \(wasEnabled ? "on" : "off") → now \(SMAppService.mainApp.status == .enabled ? "on" : "off")")

            print("SELFTEST \(failures == 0 ? "OK" : "FAILED (\(failures))")")
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }
}
