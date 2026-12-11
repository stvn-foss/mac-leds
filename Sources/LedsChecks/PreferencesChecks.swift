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
                && p.cleanupMinimumAges == [.userCaches: .none, .logs: .none, .temporary: .days3, .xcode: .none, .simulator: .none, .npm: .none, .gradle: .none]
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
            p.cleanupMinimumAges[.simulator] = .weeks2; p.cleanupMinimumAges[.temporary] = CleanupAge.none
            let q = Preferences(defaults: d)
            return q.refreshInterval == 30 && q.monitorAllSensors && q.temperatureUnit == .fahrenheit
                && !q.showCPU && !q.showMemory && q.showDisk && !q.showNetwork && !q.showTemperature
                && q.menuBarTemperature == .gpu && q.fanBoostPercent == 50 && q.fanTriggerEnabled && q.fanTriggerSensor == .soc
                && q.fanTriggerThreshold == 90 && q.fanTriggerMode == .max && q.autoMemoryClean && q.autoMemoryTrigger == .usage
                && q.autoMemoryThreshold == 70 && q.autoMemoryCooldownMinutes == 30 && q.autoDiskClean
                && q.autoDiskThresholdGB == 40 && q.autoDiskCategories == [.npm]
                && q.cleanupMinimumAges[.simulator] == .weeks2 && q.cleanupMinimumAges[.temporary] == CleanupAge.none
                && q.cleanupMinimumAges[.logs] == CleanupAge.none
        }
        check("Preferences reads stored cleanup ages as days") {
            let d = scratchDefaults()
            d.set(["simulator": 14, "xcode": 30.0, "npm": 7, "temporary": 0], forKey: "cleanupMinimumAgeDays")
            let ages = Preferences(defaults: d).cleanupMinimumAges
            return ages[.simulator] == .weeks2 && ages[.xcode] == .month && ages[.npm] == .week
                && ages[.temporary] == CleanupAge.none && ages[.logs] == CleanupAge.none
        }
        check("Preferences keeps the default age for missing, malformed or unoffered entries") {
            let d = scratchDefaults()
            d.set(["xcode": "soon", "logs": Double.nan, "userCaches": Double.infinity, "simulator": 12, "npm": -7, "temporary": 2.5],
                  forKey: "cleanupMinimumAgeDays")
            let ages = Preferences(defaults: d).cleanupMinimumAges
            return ages[.xcode] == CleanupAge.none && ages[.logs] == CleanupAge.none && ages[.userCaches] == CleanupAge.none
                && ages[.simulator] == CleanupAge.none && ages[.npm] == CleanupAge.none && ages[.temporary] == .days3
        }
        check("Preferences stores nothing for cleanup ages until one changes") {
            let d = scratchDefaults()
            let p = Preferences(defaults: d)
            let untouched = d.object(forKey: "cleanupMinimumAgeDays") == nil
            p.cleanupMinimumAges[.xcode] = .month
            return untouched && (d.dictionary(forKey: "cleanupMinimumAgeDays")?["xcode"] as? Int) == 30
        }
        check("Preferences drops ages for Trash, Docker and unknown names") {
            let d = scratchDefaults()
            d.set(["trash": 30.0, "docker": 14.0, "nope": 7.0], forKey: "cleanupMinimumAgeDays")
            let p = Preferences(defaults: d)
            return Set(p.cleanupMinimumAges.keys) == Set(CleanupCategory.allCases.filter(\.supportsMinimumAge))
                && p.minimumAge(for: .trash) == .none && p.minimumAge(for: .docker) == .none
        }
        check("Preferences ignores a non-dictionary age value") {
            let d = scratchDefaults()
            d.set(14.0, forKey: "cleanupMinimumAgeDays")
            let p = Preferences(defaults: d)
            return p.cleanupMinimumAges[.temporary] == .days3 && p.cleanupMinimumAges[.simulator] == CleanupAge.none
        }
        check("Preferences reports a category's age") {
            let p = Preferences(defaults: scratchDefaults())
            p.cleanupMinimumAges[.simulator] = .weeks2
            return p.minimumAge(for: .simulator) == .weeks2 && p.minimumAge(for: .temporary) == .days3
                && p.minimumAge(for: .logs) == .none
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
        CleanupCategory.allCases.filter { $0.defaultAge != .none } == [.temporary] && CleanupCategory.temporary.defaultAge == .days3
    }
    check("CleanupAge days, seconds and labels") {
        CleanupAge.allCases.map(\.rawValue) == [0, 3, 7, 14, 30] && CleanupAge.allCases.map(\.id) == [0, 3, 7, 14, 30]
            && CleanupAge.none.seconds == 0 && CleanupAge.weeks2.seconds == 14 * 86_400
            && CleanupAge.allCases.map(\.span) == ["any age", "3 days", "1 week", "2 weeks", "1 month"]
            && CleanupAge.allCases.map(\.label) == ["Clean everything", "Unmodified for 3 days", "Unmodified for 1 week",
                                                    "Unmodified for 2 weeks", "Unmodified for 1 month"]
    }
    check("CleanupCategory takes an age everywhere except Docker, pnpm and Trash") {
        CleanupCategory.allCases.filter { !$0.supportsMinimumAge } == [.docker, .pnpm, .trash]
    }
    check("CleanupCategory maps each category to one backend") {
        let all = CleanupCategory.allCases
        let folders = all.filter { $0.backend is FolderBackend }
        return CleanupCategory.docker.backend is DockerCLI && CleanupCategory.pnpm.backend is PnpmCLI
            && CleanupCategory.trash.backend is TrashBackend
            && folders == [.userCaches, .logs, .temporary, .xcode, .simulator, .npm, .gradle]
            // Only developer tools hide when their folders are missing.
            && folders.allSatisfy { ($0.backend as? FolderBackend)?.requiresFolder == $0.isDeveloperTool }
            && all.map(\.backend.unreadableText) == ["No access", "No access", "No access", "No access", "No access",
                                                     "Not running", "No access", "No store", "No access", "via Finder"]
    }
    check("CleanupCategory directories under the home folder") {
        unsetenv("LEDS_CLEANUP_ROOT")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = CleanupCategory.allCases.flatMap(\.directories).map(\.path)
        return CleanupCategory.overrideRoot == nil && CleanupCategory.docker.directories.isEmpty
            && CleanupCategory.temporary.directories == [URL(fileURLWithPath: NSTemporaryDirectory())]
            && CleanupCategory.pnpm.directories.isEmpty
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
