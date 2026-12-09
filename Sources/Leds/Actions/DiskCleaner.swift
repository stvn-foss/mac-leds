import Foundation
import LedsCore
import Observation

enum CleanupCategory: String, CaseIterable, Identifiable, Hashable {
    case userCaches, logs, temporary, xcode, simulator, docker, npm, gradle, trash
    var id: String { rawValue }

    static let general: [CleanupCategory] = [.userCaches, .logs, .temporary, .trash]
    static let developerTools: [CleanupCategory] = [.xcode, .simulator, .docker, .npm, .gradle]

    var isDeveloperTool: Bool { Self.developerTools.contains(self) }

    var title: String {
        switch self {
        case .userCaches: return "App caches"
        case .logs: return "Logs"
        case .temporary: return "Temporary files"
        case .xcode: return "Xcode"
        case .simulator: return "iOS Simulator"
        case .docker: return "Docker"
        case .npm: return "npm"
        case .gradle: return "Gradle"
        case .trash: return "Trash"
        }
    }

    var detail: String {
        switch self {
        case .userCaches: return "~/Library/Caches — rebuilt by apps on demand"
        case .logs: return "~/Library/Logs"
        case .temporary: return "Your temp folder, items older than 3 days"
        case .xcode: return "DerivedData and device support files, rebuilt on next build or device connect"
        case .simulator: return "CoreSimulator caches"
        case .docker: return "Build cache and dangling images; containers and volumes are kept"
        case .npm: return "~/.npm/_cacache"
        case .gradle: return "~/.gradle/caches"
        case .trash: return "Items in the Trash"
        }
    }

    var symbol: String {
        switch self {
        case .userCaches: return "shippingbox"
        case .logs: return "doc.text"
        case .temporary: return "clock.arrow.circlepath"
        case .xcode: return "hammer"
        case .simulator: return "iphone"
        case .docker: return "cube.box"
        case .npm: return "shippingbox.circle"
        case .gradle: return "square.stack.3d.up"
        case .trash: return "trash"
        }
    }

    /// LEDS_CLEANUP_ROOT redirects every category into a scratch folder
    /// so `--selftest` can run cleanup end to end without touching real data.
    static var overrideRoot: URL? {
        ProcessInfo.processInfo.environment["LEDS_CLEANUP_ROOT"].map { URL(fileURLWithPath: $0) }
    }

    /// Folders whose contents are removed. Docker is cleaned through its CLI instead.
    var directories: [URL] {
        let override = Self.overrideRoot
        let home = override ?? FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .userCaches: return [home.appending(path: "Library/Caches")]
        case .logs: return [home.appending(path: "Library/Logs")]
        case .temporary: return [override?.appending(path: "tmp") ?? URL(fileURLWithPath: NSTemporaryDirectory())]
        case .xcode:
            return [
                home.appending(path: "Library/Developer/Xcode/DerivedData"),
                home.appending(path: "Library/Developer/Xcode/iOS DeviceSupport"),
                home.appending(path: "Library/Developer/Xcode/macOS DeviceSupport"),
            ]
        case .simulator: return [home.appending(path: "Library/Developer/CoreSimulator/Caches")]
        case .docker: return []
        case .npm: return [home.appending(path: ".npm/_cacache")]
        case .gradle: return [home.appending(path: ".gradle/caches")]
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
    /// False when macOS privacy protection blocks reading (Trash without Full
    /// Disk Access), or when Docker is installed but its engine is not running.
    var readable: Bool
    /// False when the tool is absent: none of its folders exist, or no Docker CLI.
    var installed: Bool = true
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
        selection.reduce(0) { $0 + ((scans[$1]?.installed ?? false) ? scans[$1]?.bytes ?? 0 : 0) }
    }

    /// Developer tools found on this Mac, in display order.
    var installedDeveloperTools: [CleanupCategory] {
        CleanupCategory.developerTools.filter { scans[$0]?.installed ?? false }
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
        let fileCategories = categories.subtracting([.trash]).filter { scans[$0]?.installed ?? true }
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
        if category == .docker { return DockerCLI.measure() }
        let m = FileCleanup.measure(category.directories, minimumAge: category.minimumAge)
        var scan = CategoryScan(bytes: m.bytes, items: m.items, readable: m.readable)
        if category.isDeveloperTool {
            scan.installed = category.directories.contains { FileManager.default.fileExists(atPath: $0.path) }
        }
        return scan
    }

    nonisolated static func delete(_ category: CleanupCategory) -> (bytes: Int64, failed: Int) {
        if category == .docker { return DockerCLI.prune() }
        // Never remove this app's own cache folder while it is running.
        let own: Set<String> = [Bundle.main.bundleIdentifier ?? "com.leds.app"]
        let r = FileCleanup.removeContents(of: category.directories, minimumAge: category.minimumAge, excluding: own)
        return (r.bytes, r.failed)
    }
}

/// Docker keeps its data inside a VM disk image, so its caches can only be
/// measured and pruned through the CLI. Only the build cache and dangling
/// (untagged) images are touched; containers, volumes and tagged images stay.
enum DockerCLI {
    static var executable: URL? {
        // Never touch a real Docker engine while tests redirect cleanup.
        guard CleanupCategory.overrideRoot == nil else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/usr/local/bin/docker",
            "/opt/homebrew/bin/docker",
            "\(home)/.docker/bin/docker",
            "\(home)/.orbstack/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    static func measure() -> CategoryScan {
        guard let docker = executable else { return CategoryScan(bytes: 0, items: 0, readable: false, installed: false) }
        guard let df = run(docker, ["system", "df", "--format", "{{.Type}}\t{{.Reclaimable}}"]),
              let dangling = run(docker, ["images", "--filter", "dangling=true", "--format", "{{.Size}}"])
        else { return CategoryScan(bytes: 0, items: 0, readable: false, installed: true) }
        let buildCache = df.split(separator: "\n")
            .first { $0.hasPrefix("Build Cache") }
            .flatMap { $0.split(separator: "\t").last }
            .flatMap { DockerSize.parse(String($0)) } ?? 0
        let images = dangling.split(separator: "\n").compactMap { DockerSize.parse(String($0)) }
        return CategoryScan(bytes: buildCache + images.reduce(0, +), items: images.count, readable: true, installed: true)
    }

    static func prune() -> (bytes: Int64, failed: Int) {
        guard let docker = executable else { return (0, 0) }
        let before = measure().bytes
        var failed = 0
        if run(docker, ["builder", "prune", "--force"]) == nil { failed += 1 }
        if run(docker, ["image", "prune", "--force"]) == nil { failed += 1 }
        let after = measure().bytes
        return (max(0, before - after), failed)
    }

    /// Runs the CLI with a 30 s limit; nil on launch failure, timeout or
    /// non-zero exit (for example when the Docker engine is not running).
    private static func run(_ docker: URL, _ arguments: [String]) -> String? {
        let p = Process()
        p.executableURL = docker
        p.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        // Apps launched from Finder get a minimal PATH; Docker's credential
        // and context helpers live next to the CLI.
        env["PATH"] = [docker.deletingLastPathComponent().path, "/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/bin"].joined(separator: ":")
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // Drain stdout while the process runs: prune lists every deleted
        // layer and would block once the 64 KB pipe buffer fills.
        let collected = OutputBox()
        let reader = Thread { collected.data = out.fileHandleForReading.readDataToEndOfFile() }
        reader.start()
        let deadline = Date().addingTimeInterval(30)
        while p.isRunning, Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); p.waitUntilExit(); return nil }
        while !reader.isFinished { usleep(10_000) }
        return p.terminationStatus == 0 ? String(decoding: collected.data, as: UTF8.self) : nil
    }
}

private final class OutputBox: @unchecked Sendable {
    var data = Data()
}
