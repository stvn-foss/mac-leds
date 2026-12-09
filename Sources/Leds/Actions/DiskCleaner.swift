import Foundation
import LedsCore
import Observation

enum CleanupCategory: String, CaseIterable, Identifiable, Hashable {
    case userCaches, logs, temporary, developer, trash
    var id: String { rawValue }

    var title: String {
        switch self {
        case .userCaches: return "App caches"
        case .logs: return "Logs"
        case .temporary: return "Temporary files"
        case .developer: return "Developer caches"
        case .trash: return "Trash"
        }
    }

    var detail: String {
        switch self {
        case .userCaches: return "~/Library/Caches — rebuilt by apps on demand"
        case .logs: return "~/Library/Logs"
        case .temporary: return "Your temp folder, items older than 3 days"
        case .developer: return "Xcode DerivedData, simulator caches, npm cache"
        case .trash: return "Items in the Trash"
        }
    }

    var symbol: String {
        switch self {
        case .userCaches: return "shippingbox"
        case .logs: return "doc.text"
        case .temporary: return "clock.arrow.circlepath"
        case .developer: return "hammer"
        case .trash: return "trash"
        }
    }

    var directories: [URL] {
        // LEDS_CLEANUP_ROOT redirects every category into a scratch folder
        // so `--selftest` can run cleanup end to end without touching real data.
        let override = ProcessInfo.processInfo.environment["LEDS_CLEANUP_ROOT"].map { URL(fileURLWithPath: $0) }
        let home = override ?? FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .userCaches: return [home.appending(path: "Library/Caches")]
        case .logs: return [home.appending(path: "Library/Logs")]
        case .temporary: return [override?.appending(path: "tmp") ?? URL(fileURLWithPath: NSTemporaryDirectory())]
        case .developer:
            return [
                home.appending(path: "Library/Developer/Xcode/DerivedData"),
                home.appending(path: "Library/Developer/CoreSimulator/Caches"),
                home.appending(path: ".npm/_cacache"),
            ]
        case .trash: return [home.appending(path: ".Trash")]
        }
    }

    /// Items younger than this are skipped (open temp files, in-flight downloads).
    var minimumAge: TimeInterval {
        self == .temporary ? 3 * 86_400 : 0
    }
}

struct CategoryScan: Equatable {
    var bytes: Int64
    var items: Int
    /// False when macOS privacy protection blocks reading (Trash without Full Disk Access).
    var readable: Bool
}

/// Scans and deletes the contents of well-known, regenerable locations.
@MainActor
@Observable
final class DiskCleaner {
    private(set) var scans: [CleanupCategory: CategoryScan] = [:]
    private(set) var scanning = false
    private(set) var cleaning = false
    private(set) var lastResult: String?
    private(set) var lastRun: Date?
    var selection: Set<CleanupCategory> = [.userCaches, .logs, .temporary]

    var selectedBytes: Int64 {
        selection.reduce(0) { $0 + (scans[$1]?.bytes ?? 0) }
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        scans = await Task.detached(priority: .userInitiated) {
            var result: [CleanupCategory: CategoryScan] = [:]
            for category in CleanupCategory.allCases {
                result[category] = Self.measure(category)
            }
            return result
        }.value
    }

    /// Deletes the selected categories and returns bytes reclaimed.
    @discardableResult
    func clean(_ categories: Set<CleanupCategory>) async -> Int64 {
        guard !cleaning, !categories.isEmpty else { return 0 }
        cleaning = true
        defer { cleaning = false }

        var freed: Int64 = 0
        var failures = 0
        let fileCategories = categories.subtracting([.trash])
        let fileResult = await Task.detached(priority: .userInitiated) {
            var bytes: Int64 = 0, failed = 0
            for category in fileCategories {
                let r = Self.delete(category)
                bytes += r.bytes
                failed += r.failed
            }
            return (bytes, failed)
        }.value
        freed += fileResult.0
        failures += fileResult.1

        if categories.contains(.trash) {
            let trashBytes = scans[.trash]?.bytes ?? 0
            if await emptyTrash() { freed += trashBytes } else { failures += 1 }
        }

        lastRun = Date()
        lastResult = "Freed \(Format.file(freed))" + (failures > 0 ? " · \(failures) item(s) in use or protected were skipped" : "")
        await scan()
        return freed
    }

    /// Finder empties the Trash even when this app cannot read ~/.Trash.
    private func emptyTrash() async -> Bool {
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "tell application \"Finder\" to empty trash"]
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            do { try p.run() } catch { return false }
            p.waitUntilExit()
            return p.terminationStatus == 0
        }.value
    }

    // MARK: - File system work (off main actor)

    nonisolated static func measure(_ category: CleanupCategory) -> CategoryScan {
        let m = FileCleanup.measure(category.directories, minimumAge: category.minimumAge)
        return CategoryScan(bytes: m.bytes, items: m.items, readable: m.readable)
    }

    nonisolated static func delete(_ category: CleanupCategory) -> (bytes: Int64, failed: Int) {
        // Never remove this app's own cache folder while it is running.
        let own: Set<String> = [Bundle.main.bundleIdentifier ?? "com.leds.app"]
        let r = FileCleanup.removeContents(of: category.directories, minimumAge: category.minimumAge, excluding: own)
        return (r.bytes, r.failed)
    }
}
