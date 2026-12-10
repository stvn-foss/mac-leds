import Foundation
@testable import LedsCore

func scratchDefaults() -> UserDefaults {
    let name = "leds-checks-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

func runPreferencesChecks() {
    MainActor.assumeIsolated {
        check("Preferences clamps hand-edited values to the ranges Settings offers") {
            let d = scratchDefaults()
            d.set(0.0, forKey: "fanTriggerThreshold"); d.set(500.0, forKey: "fanBoostPercent")
            d.set(0.0, forKey: "autoMemoryThreshold"); d.set(0.0, forKey: "autoMemoryCooldownMinutes")
            d.set(Double.nan, forKey: "autoDiskThresholdGB")
            let p = Preferences(defaults: d)
            return p.fanTriggerThreshold == 50 && p.fanBoostPercent == 95 && p.autoMemoryThreshold == 60
                && p.autoMemoryCooldownMinutes == 5 && p.autoDiskThresholdGB == 5
        }
        check("Preferences defaults") {
            let p = Preferences(defaults: scratchDefaults())
            return p.refreshInterval == 5 && !p.monitorAllSensors && p.temperatureUnit == .celsius
                && p.showCPU && p.showMemory && !p.showDisk && p.showNetwork && p.showTemperature
                && p.menuBarTemperature == .cpu && p.fanBoostPercent == 70 && !p.fanTriggerEnabled
                && p.fanTriggerSensor == .cpu && p.fanTriggerThreshold == 80 && p.fanTriggerMode == .boost
                && !p.autoMemoryClean && p.autoMemoryTrigger == .pressure && p.autoMemoryThreshold == 85
                && p.autoMemoryCooldownMinutes == 15 && !p.autoDiskClean && p.autoDiskThresholdGB == 15
                && p.autoDiskCategories == [.userCaches, .logs, .temporary] && p.anyMenuBarMetric
        }
        check("Preferences snaps a legacy refresh interval to the nearest option") {
            let d = scratchDefaults()
            d.set(4.0, forKey: "refreshInterval")
            let four = Preferences(defaults: d).refreshInterval
            d.set(2.0, forKey: "refreshInterval")
            return four == 5 && Preferences(defaults: d).refreshInterval == 1
        }
        check("Preferences falls back on unknown stored values") {
            let d = scratchDefaults()
            for key in ["temperatureUnit", "menuBarTemperature", "fanTriggerSensor", "fanTriggerMode", "autoMemoryTrigger"] {
                d.set("bogus", forKey: key)
            }
            let p = Preferences(defaults: d)
            return p.temperatureUnit == .celsius && p.menuBarTemperature == .cpu && p.fanTriggerSensor == .cpu
                && p.fanTriggerMode == .boost && p.autoMemoryTrigger == .pressure
        }
        check("Preferences keeps Max as trigger mode but rejects Auto") {
            let d = scratchDefaults()
            d.set("max", forKey: "fanTriggerMode")
            let kept = Preferences(defaults: d).fanTriggerMode
            d.set("auto", forKey: "fanTriggerMode")
            return kept == .max && Preferences(defaults: d).fanTriggerMode == .boost
        }
        check("Preferences drops Trash and unknown names from automatic categories") {
            let d = scratchDefaults()
            d.set(["trash", "xcode", "nope"], forKey: "autoDiskCategories")
            return Preferences(defaults: d).autoDiskCategories == [.xcode]
        }
        check("Preferences ignores a non-array category value") {
            let d = scratchDefaults()
            d.set("logs", forKey: "autoDiskCategories")
            return Preferences(defaults: d).autoDiskCategories.isEmpty
        }
        check("Preferences persists every setting") {
            let d = scratchDefaults()
            let p = Preferences(defaults: d)
            p.refreshInterval = 30; p.monitorAllSensors = true; p.temperatureUnit = .fahrenheit
            p.showCPU = false; p.showMemory = false; p.showDisk = true; p.showNetwork = false; p.showTemperature = false
            p.menuBarTemperature = .gpu; p.fanBoostPercent = 50; p.fanTriggerEnabled = true; p.fanTriggerSensor = .soc
            p.fanTriggerThreshold = 90; p.fanTriggerMode = .max; p.autoMemoryClean = true; p.autoMemoryTrigger = .usage
            p.autoMemoryThreshold = 70; p.autoMemoryCooldownMinutes = 30; p.autoDiskClean = true
            p.autoDiskThresholdGB = 40; p.autoDiskCategories = [.npm]
            let q = Preferences(defaults: d)
            return q.refreshInterval == 30 && q.monitorAllSensors && q.temperatureUnit == .fahrenheit
                && !q.showCPU && !q.showMemory && q.showDisk && !q.showNetwork && !q.showTemperature
                && q.menuBarTemperature == .gpu && q.fanBoostPercent == 50 && q.fanTriggerEnabled && q.fanTriggerSensor == .soc
                && q.fanTriggerThreshold == 90 && q.fanTriggerMode == .max && q.autoMemoryClean && q.autoMemoryTrigger == .usage
                && q.autoMemoryThreshold == 70 && q.autoMemoryCooldownMinutes == 30 && q.autoDiskClean
                && q.autoDiskThresholdGB == 40 && q.autoDiskCategories == [.npm]
        }
        check("Preferences reports no menu bar metric when all are hidden") {
            let p = Preferences(defaults: scratchDefaults())
            p.showCPU = false; p.showMemory = false; p.showNetwork = false; p.showTemperature = false
            return !p.anyMenuBarMetric
        }
        check("MemoryTrigger ids and titles") {
            MemoryTrigger.allCases.map(\.id) == ["pressure", "usage"]
                && MemoryTrigger.allCases.map(\.title) == ["Memory pressure reaches Warning", "Memory used exceeds threshold"]
        }
    }

    check("CleanupCategory metadata covers every case") {
        let all = CleanupCategory.allCases
        return Set(all.map(\.title)).count == all.count && all.allSatisfy { !$0.detail.isEmpty && !$0.symbol.isEmpty }
            && all.map(\.id) == all.map(\.rawValue)
            && all.filter(\.isDeveloperTool) == CleanupCategory.developerTools
            && CleanupCategory.general == [.userCaches, .logs, .temporary, .trash]
    }
    check("CleanupCategory waits 3 days only for temporary files") {
        CleanupCategory.allCases.filter { $0.minimumAge > 0 } == [.temporary] && CleanupCategory.temporary.minimumAge == 3 * 86_400
    }
    check("CleanupCategory directories under the home folder") {
        unsetenv("LEDS_CLEANUP_ROOT")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = CleanupCategory.allCases.flatMap(\.directories).map(\.path)
        return CleanupCategory.overrideRoot == nil && CleanupCategory.docker.directories.isEmpty
            && CleanupCategory.temporary.directories == [URL(fileURLWithPath: NSTemporaryDirectory())]
            && dirs.filter { !$0.hasPrefix(home) } == [URL(fileURLWithPath: NSTemporaryDirectory()).path]
            && CleanupCategory.xcode.directories.count == 3
    }
    check("CleanupCategory directories follow LEDS_CLEANUP_ROOT") {
        setenv("LEDS_CLEANUP_ROOT", "/tmp/leds-root", 1)
        defer { unsetenv("LEDS_CLEANUP_ROOT") }
        return CleanupCategory.allCases.flatMap(\.directories).allSatisfy { $0.path.hasPrefix("/tmp/leds-root/") }
            && CleanupCategory.temporary.directories.map(\.path) == ["/tmp/leds-root/tmp"]
    }
    check("CategoryScan defaults to installed") { CategoryScan(bytes: 1, items: 1, readable: true).installed }
}

func runAdvicePreferencesChecks() {
    MainActor.assumeIsolated {
        check("Advice defaults match the advisor's built-in thresholds") {
            Preferences(defaults: scratchDefaults()).adviceThresholds == ResourceAdvisor.Thresholds()
        }
        check("Advice thresholds clamp hand-edited values on load") {
            let d = scratchDefaults()
            d.set(0.0, forKey: "adviceCPUPercent"); d.set(0.0, forKey: "adviceCPUMinutes")
            d.set(999.0, forKey: "adviceSwapGB"); d.set(Double.nan, forKey: "adviceGrowthGB")
            d.set(0.0, forKey: "adviceSprawlCount")
            let p = Preferences(defaults: d)
            return p.adviceCPUPercent == 50 && p.adviceCPUMinutes == 1 && p.adviceSwapGB == 16
                && p.adviceGrowthGB == 0.5 && p.adviceSprawlCount == 10
        }
        check("Advice thresholds persist and convert to seconds and bytes") {
            let d = scratchDefaults()
            let p = Preferences(defaults: d)
            p.adviceCPUMinutes = 5; p.adviceVMGB = 8; p.adviceGrowthMinutes = 60
            let t = Preferences(defaults: d).adviceThresholds
            return t.cpuDuration == 300 && t.vmBytes == 8 << 30 && t.growthWindow == 3600
        }
        check("AppModel hands changed thresholds to the advisor") {
            let model = AppModel(preferences: Preferences(defaults: scratchDefaults()))
            model.preferences.adviceSprawlCount = 50
            model.applyInterval()
            return model.monitor.adviceThresholds.sprawlCount == 50
        }
    }
    check("advisor: a raised CPU threshold silences a busy app") {
        var t = ResourceAdvisor.Thresholds(); t.cpuPercent = 200
        var advisor = ResourceAdvisor(thresholds: t)
        let app = AppUsage(name: "Xcode", cpuPercent: 150, footprint: 0)
        _ = advisor.update(apps: [app], memory: MemorySample(), now: Date(timeIntervalSince1970: 0))
        return advisor.update(apps: [app], memory: MemorySample(), now: Date(timeIntervalSince1970: 600)).isEmpty
    }
}
