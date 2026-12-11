import Foundation
import Observation

/// Scans and deletes the contents of well-known, regenerable locations.
@MainActor
@Observable
public final class DiskCleaner {
    public private(set) var scans: [CleanupCategory: CategoryScan] = [:]
    public private(set) var scanning = false
    public private(set) var cleaning = false
    public private(set) var lastResult: String?
    public private(set) var lastRun: Date?
    public var selection: Set<CleanupCategory> = [.userCaches, .logs, .temporary]
    /// Age below which a category's items are left alone. AppModel points
    /// it at Preferences; on its own a cleaner uses each category's default.
    @ObservationIgnored public var minimumAge: @MainActor (CleanupCategory) -> CleanupAge = { $0.defaultAge }

    /// Read on the main actor before file work moves off it.
    private var minimumAges: [CleanupCategory: CleanupAge] {
        Dictionary(uniqueKeysWithValues: CleanupCategory.allCases.map { ($0, minimumAge($0)) })
    }

    public var selectedBytes: Int64 {
        selection.reduce(0) { $0 + (scans[$1].map { $0.installed ? $0.bytes : 0 } ?? 0) }
    }

    /// Developer tools found on this Mac, in display order.
    public var installedDeveloperTools: [CleanupCategory] {
        CleanupCategory.developerTools.filter { scans[$0]?.installed ?? false }
    }

    public func scan() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        // An age picked while a scan runs makes its sizes stale, and that
        // pick's own scan request returned at the guard above: measure again
        // until the ages a scan used are still the current ones.
        var ages = minimumAges
        while true {
            let measured = await Task.detached(priority: .userInitiated) { [ages] in
                var result: [CleanupCategory: CategoryScan] = [:]
                for category in CleanupCategory.allCases {
                    result[category] = Self.measure(category, minimumAge: ages[category])
                }
                return result
            }.value
            let current = minimumAges
            if current == ages {
                scans = measured
                return
            }
            ages = current
        }
    }

    /// Deletes the selected categories and returns bytes reclaimed.
    @discardableResult
    public func clean(_ categories: Set<CleanupCategory>) async -> Int64 {
        guard !cleaning, !categories.isEmpty else { return 0 }
        cleaning = true
        defer { cleaning = false }

        var freed: Int64 = 0
        var failures = 0
        let fileCategories = categories.subtracting([.trash]).filter { scans[$0]?.installed ?? true }
        let ages = minimumAges
        let fileResult = await Task.detached(priority: .userInitiated) {
            var bytes: Int64 = 0, failed = 0
            for category in fileCategories {
                let r = Self.delete(category, minimumAge: ages[category])
                bytes += r.bytes
                failed += r.failed
            }
            return (bytes, failed)
        }.value
        freed += fileResult.0
        failures += fileResult.1

        var trashUnmeasured = false
        if categories.contains(.trash) {
            // Measure now, not from the last scan: the Trash may have changed since.
            let trash = await Task.detached(priority: .userInitiated) { Self.measure(.trash) }.value
            if await emptyTrash() {
                freed += trash.bytes
                trashUnmeasured = !trash.readable
            } else {
                failures += 1
            }
        }

        lastRun = Date()
        lastResult = "Freed \(Format.file(freed))"
            + (trashUnmeasured ? " plus the Trash (size unknown without Full Disk Access)" : "")
            + (failures > 0 ? " · \(failures) item(s) in use or protected were skipped" : "")
        await scan()
        return freed
    }

    /// Finder empties the Trash even when this app cannot read ~/.Trash.
    private func emptyTrash() async -> Bool {
        await SystemHooks.appleScript("tell application \"Finder\" to empty trash")?.status == 0
    }

    // MARK: - File system work (off main actor)

    /// - Parameter minimumAge: nil uses the category's default. Ignored for
    ///   categories that take no age.
    public nonisolated static func measure(_ category: CleanupCategory, minimumAge: CleanupAge? = nil) -> CategoryScan {
        if category == .docker { return DockerCLI.measure() }
        if category == .pnpm { return PnpmCLI.measure() }
        let m = FileCleanup.measure(category.directories, minimumAge: effectiveAge(category, minimumAge))
        var scan = CategoryScan(bytes: m.bytes, items: m.items, readable: m.readable)
        if category.isDeveloperTool {
            scan.installed = category.directories.contains { FileManager.default.fileExists(atPath: $0.path) }
        }
        return scan
    }

    public nonisolated static func delete(_ category: CleanupCategory, minimumAge: CleanupAge? = nil) -> (bytes: Int64, failed: Int) {
        if category == .docker { return DockerCLI.prune() }
        if category == .pnpm { return PnpmCLI.prune() }
        // Never remove this app's own cache folder while it is running.
        let own: Set<String> = [Bundle.main.bundleIdentifier ?? "stvn.foss.leds"]
        let r = FileCleanup.removeContents(of: category.directories, minimumAge: effectiveAge(category, minimumAge), excluding: own)
        return (r.bytes, r.failed)
    }

    /// Seconds for FileCleanup; 0 for categories that take no age.
    nonisolated static func effectiveAge(_ category: CleanupCategory, _ requested: CleanupAge?) -> TimeInterval {
        category.supportsMinimumAge ? (requested ?? category.defaultAge).seconds : 0
    }
}

/// Docker keeps its data inside a VM disk image, so its caches can only be
/// measured and pruned through the CLI. Only the build cache and dangling
/// (untagged) images are touched; containers, volumes and tagged images stay.
public enum DockerCLI {
    public static var executable: URL? {
        // Never touch a real Docker engine while tests redirect cleanup.
        guard CleanupCategory.overrideRoot == nil else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = SystemHooks.dockerCandidates ?? [
            "/usr/local/bin/docker",
            "/opt/homebrew/bin/docker",
            "\(home)/.docker/bin/docker",
            "\(home)/.orbstack/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    public static func measure() -> CategoryScan {
        guard let docker = executable else { return CategoryScan(bytes: 0, items: 0, readable: false, installed: false) }
        guard let df = run(docker, ["system", "df", "--format", "{{.Type}}\t{{.Reclaimable}}"]),
              let dangling = run(docker, ["images", "--filter", "dangling=true", "--format", "{{.Size}}"])
        else { return CategoryScan(bytes: 0, items: 0, readable: false, installed: true) }
        let r = DockerSize.reclaimable(df: df, dangling: dangling)
        return CategoryScan(bytes: r.bytes, items: r.items, readable: true, installed: true)
    }

    public static func prune() -> (bytes: Int64, failed: Int) {
        guard let docker = executable else { return (0, 0) }
        let before = measure().bytes
        var failed = 0
        if run(docker, ["builder", "prune", "--force"]) == nil { failed += 1 }
        if run(docker, ["image", "prune", "--force"]) == nil { failed += 1 }
        let after = measure().bytes
        return (max(0, before - after), failed)
    }

    /// Runs the CLI with a time limit (30 s by default); nil on launch failure, timeout or
    /// non-zero exit (for example when the Docker engine is not running).
    private static func run(_ docker: URL, _ arguments: [String]) -> String? {
        ToolCLI.run(docker, arguments, timeout: SystemHooks.dockerTimeout)
    }
}

/// pnpm keeps every package once in a content-addressable store and is the
/// one that knows which of its files are still in use, so the store is
/// pruned through `pnpm store prune`, never by deleting files here.
///
/// Prune removes store files that no project hard-links. On APFS pnpm
/// clones files into projects instead (copy-on-write), which leaves no hard
/// link: prune then removes packages that projects still use. Projects keep
/// working, the next install downloads again, and the space freed is less
/// than the size removed because clones share their blocks.
public enum PnpmCLI {
    public static var executable: URL? {
        // Never touch a real pnpm store while tests redirect cleanup.
        guard CleanupCategory.overrideRoot == nil else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = SystemHooks.pnpmCandidates ?? [
            "\(home)/Library/pnpm/pnpm",
            "/opt/homebrew/bin/pnpm",
            "/usr/local/bin/pnpm",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Size of what `pnpm store prune` would remove.
    public static func measure() -> CategoryScan {
        guard let pnpm = executable else { return CategoryScan(bytes: 0, items: 0, readable: false, installed: false) }
        guard let store = storePath(pnpm) else { return CategoryScan(bytes: 0, items: 0, readable: false, installed: true) }
        let u = unreferenced(in: store.appending(path: "files"))
        return CategoryScan(bytes: u.bytes, items: u.items, readable: true, installed: true)
    }

    public static func prune() -> (bytes: Int64, failed: Int) {
        guard let pnpm = executable else { return (0, 0) }
        let before = measure().bytes
        let failed = run(pnpm, ["store", "prune"]) == nil ? 1 : 0
        let after = measure().bytes
        return (max(0, before - after), failed)
    }

    /// The active store, as `pnpm store path` prints it; nil when the CLI fails.
    static func storePath(_ pnpm: URL) -> URL? {
        guard let path = run(pnpm, ["store", "path"])?.trimmingCharacters(in: .whitespacesAndNewlines), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Files with a single link, the ones prune removes. A missing folder
    /// (nothing installed yet) counts as empty.
    static func unreferenced(in files: URL) -> (bytes: Int64, items: Int) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .linkCountKey, .totalFileAllocatedSizeKey]
        let enumerator = FileManager.default.enumerator(
            at: files, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }
        )
        var bytes: Int64 = 0, items = 0
        while let item = enumerator?.nextObject() as? URL {
            guard let v = try? item.resourceValues(forKeys: keys), v.isRegularFile == true, v.linkCount == 1 else { continue }
            bytes += Int64(v.totalFileAllocatedSize ?? 0)
            items += 1
        }
        return (bytes, items)
    }

    private static func run(_ pnpm: URL, _ arguments: [String]) -> String? {
        ToolCLI.run(pnpm, arguments, timeout: SystemHooks.pnpmTimeout)
    }
}

/// Runs a developer tool's CLI on behalf of DockerCLI and PnpmCLI.
enum ToolCLI {
    /// nil on launch failure, timeout or non-zero exit.
    static func run(_ tool: URL, _ arguments: [String], timeout: TimeInterval) -> String? {
        let p = Process()
        p.executableURL = tool
        p.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        // Apps launched from Finder get a minimal PATH; Docker's credential
        // and context helpers live next to the CLI, and a pnpm installed
        // through Homebrew needs node from the same folder.
        env["PATH"] = [tool.deletingLastPathComponent().path, "/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/bin"].joined(separator: ":")
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { return nil }
        // Drain stdout while the process runs: prune lists every deleted
        // layer and would block once the 64 KB pipe buffer fills.
        let collected = OutputBox()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            collected.data = out.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            p.terminate()
            _ = exited.wait(timeout: .now() + 5)
            return nil
        }
        // EOF arrives once the CLI and any child holding stdout have exited.
        guard drained.wait(timeout: .now() + 5) == .success else { return nil }
        return p.terminationStatus == 0 ? String(decoding: collected.data, as: UTF8.self) : nil
    }
}

/// Written once by the drain task, read after its semaphore signals.
private final class OutputBox: @unchecked Sendable {
    var data = Data()
}
