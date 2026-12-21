import Foundation
import Observation
import ServiceManagement

public enum SettingsTab: String, Hashable, Sendable, CaseIterable {
    case general, menuBar, fans, cleanup, sensors, about
}

public struct AutomationEvent: Identifiable, Equatable {
    public let id: UUID
    public let date: Date
    public let message: String

    public init(date: Date, message: String) {
        id = UUID()
        self.date = date
        self.message = message
    }
}

/// Root object shared by the menu bar, popover and settings window.
@MainActor
@Observable
public final class AppModel {
    public let preferences: Preferences
    public let monitor = SystemMonitor()
    public let helper = HelperManager()
    public let fans: FanController
    public let memoryCleaner: MemoryCleaner
    public let diskCleaner = DiskCleaner()

    public private(set) var automationLog: [AutomationEvent] = []

    // View state lives here: the CLT toolchain lacks the SwiftUI macro
    // plugin that `@State` needs on the macOS 27 SDK.
    public var showCleanupInPopover = false
    /// Top consumers list: false sorts by CPU, true by memory.
    public var sortProcessesByMemory = true
    public var settingsTab: SettingsTab = .general
    public private(set) var launchAtLogin = SystemHooks.loginItem.isEnabled()
    public var launchAtLoginError: String?

    /// True while the temperature trigger holds the fans in its mode.
    public private(set) var fanTriggerEngaged = false
    @ObservationIgnored private var fanTriggerEngagedAt = Date.distantPast
    /// Fans stay boosted at least this long once the trigger fires; the
    /// self-test shortens it.
    @ObservationIgnored public var fanTriggerMinimumHold: TimeInterval = 60
    /// Wait after a failed engage, so a helper that keeps refusing is not
    /// asked again (and the log not appended to) on every sample.
    @ObservationIgnored public var fanTriggerRetryDelay: TimeInterval = 60
    @ObservationIgnored private var fanTriggerRetryAfter = Date.distantPast

    @ObservationIgnored private var lastAutoMemory = Date.distantPast
    @ObservationIgnored private var lastAutoDisk = Date.distantPast
    @ObservationIgnored private var appliedInterval: Double = 0

    public convenience init() {
        self.init(preferences: Preferences())
    }

    /// - Parameter preferences: the tests pass a scratch store so the user's settings stay untouched.
    public init(preferences: Preferences) {
        self.preferences = preferences
        fans = FanController(helper: helper)
        memoryCleaner = MemoryCleaner(helper: helper)
        diskCleaner.minimumAge = { [preferences] in preferences.minimumAge(for: $0) }
        monitor.onSample = { [weak self] in self?.afterSample() }
    }

    public func start() {
        helper.refresh()
        applyInterval()
    }

    public func applyInterval() {
        monitor.includeAllSensors = preferences.monitorAllSensors
        monitor.temperatureGroups = Self.backgroundTemperatureGroups(preferences)
        let viaHelper = helper.isReady
        if viaHelper != (monitor.processSource != nil) {
            monitor.processSource = viaHelper ? HelperManager.processes : nil
        }
        guard appliedInterval != preferences.refreshInterval else { return }
        appliedInterval = preferences.refreshInterval
        monitor.start(interval: preferences.refreshInterval)
    }

    /// Groups needed with no window open: the menu bar item and the fan trigger.
    static func backgroundTemperatureGroups(_ p: Preferences) -> Set<TemperatureGroup> {
        var groups: Set<TemperatureGroup> = []
        if p.showTemperature { groups.insert(p.menuBarTemperature) }
        if p.fanTriggerEnabled { groups.insert(p.fanTriggerSensor) }
        return groups
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try SystemHooks.loginItem.setEnabled(enabled)
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        launchAtLogin = SystemHooks.loginItem.isEnabled()
    }

    /// Records an automation event (newest first, last 20 kept).
    public func log(_ message: String) {
        automationLog.insert(AutomationEvent(date: Date(), message: message), at: 0)
        if automationLog.count > 20 { automationLog.removeLast() }
    }

    private func afterSample() {
        applyInterval()
        fans.heartbeat()
        runFanTrigger()
        runMemoryAutomation()
        runDiskAutomation()
    }

    private func runFanTrigger() {
        let p = preferences
        // The user picked another mode while the trigger held the fans (or
        // the trigger's own command failed): the trigger lets go silently.
        if fanTriggerEngaged, !fans.applying, fans.mode != p.fanTriggerMode {
            fanTriggerEngaged = false
            return
        }
        let temperature = monitor.temperatures.groups[p.fanTriggerSensor]
        let input = AutomationRules.FanTriggerInput(
            enabled: p.fanTriggerEnabled, helperReady: helper.isReady, applying: fans.applying,
            engaged: fanTriggerEngaged, engagedAt: fanTriggerEngagedAt, userManualMode: fans.mode != .auto,
            temperature: temperature, thresholdCelsius: p.fanTriggerThreshold, minimumHold: fanTriggerMinimumHold,
            retryAfter: fanTriggerRetryAfter
        )
        let reading = Format.temperature(temperature, unit: p.temperatureUnit)
        switch AutomationRules.fanTrigger(input) {
        case .none:
            return
        case .engage:
            fanTriggerEngaged = true
            fanTriggerEngagedAt = Date()
            let mode = p.fanTriggerMode
            log("Fans \(mode.title): \(p.fanTriggerSensor.title) at \(reading)")
            Task {
                await fans.apply(mode, fans: monitor.fans, boostPercent: p.fanBoostPercent)
                guard fans.mode != mode else { return }
                // The next sample lets go (mode differs); hold off re-engaging.
                fanTriggerRetryAfter = Date().addingTimeInterval(fanTriggerRetryDelay)
                log("Fans \(mode.title) failed: \(fans.lastError ?? "unknown error"); retrying in \(Int(fanTriggerRetryDelay)) s")
            }
        case .release:
            fanTriggerEngaged = false
            log("Fans Auto: \(p.fanTriggerSensor.title) back to \(reading)")
            let mode = p.fanTriggerMode
            Task {
                await fans.apply(.auto, fans: monitor.fans, boostPercent: p.fanBoostPercent)
                guard fans.mode == mode else { return }
                // Still boosted: keep owning the fans and retry the release
                // once the minimum hold has passed again.
                fanTriggerEngaged = true
                fanTriggerEngagedAt = Date()
                log("Fans Auto failed: \(fans.lastError ?? "unknown error"); retrying")
            }
        }
    }

    private func runMemoryAutomation() {
        let p = preferences
        let m = monitor.memory
        let input = AutomationRules.MemoryInput(
            enabled: p.autoMemoryClean, helperReady: helper.isReady, alreadyRunning: memoryCleaner.running,
            lastRun: lastAutoMemory, cooldown: p.autoMemoryCooldownMinutes * 60,
            triggerOnPressure: p.autoMemoryTrigger == .pressure, pressureLevel: m.pressure.rawValue,
            usedPercent: m.usedFraction * 100, thresholdPercent: p.autoMemoryThreshold
        )
        guard AutomationRules.shouldCleanMemory(input) else { return }
        lastAutoMemory = Date()
        Task {
            if await memoryCleaner.clean(interactive: false) {
                // A successful clean always records its result.
                memoryCleaner.lastResult.map { log("Auto RAM cleanup: \($0)") }
            }
        }
    }

    private func runDiskAutomation() {
        let p = preferences
        let disk = monitor.disk
        let input = AutomationRules.DiskInput(
            enabled: p.autoDiskClean, alreadyRunning: diskCleaner.cleaning, hasCategories: !p.autoDiskCategories.isEmpty,
            totalBytes: disk.total, availableBytes: disk.available, thresholdGB: p.autoDiskThresholdGB, lastRun: lastAutoDisk
        )
        guard AutomationRules.shouldCleanDisk(input) else { return }
        lastAutoDisk = Date()
        Task {
            // Emptying the Trash is permanent; only a person may ask for it.
            let freed = await diskCleaner.clean(p.autoDiskCategories.subtracting([.trash]))
            monitor.refreshDiskCapacity()
            log("Auto disk cleanup (free space below \(Int(p.autoDiskThresholdGB)) GB): freed \(Format.file(freed))")
        }
    }
}
