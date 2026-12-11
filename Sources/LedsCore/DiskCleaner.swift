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

    /// Categories asked for while a scan runs; that scan measures them before it ends.
    private var pending: Set<CleanupCategory> = []

    /// Measures `categories` (all by default) and keeps the other sizes. A
    /// tool's CLI is only started when its category is asked for, so an age
    /// change or a clean does not rerun pnpm or Docker for nothing.
    public func scan(_ categories: Set<CleanupCategory> = Set(CleanupCategory.allCases)) async {
        pending.formUnion(categories)
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        while !pending.isEmpty {
            let batch = CleanupCategory.allCases.filter(pending.contains)
            pending = []
            let ages = minimumAges
            let measured = await Task.detached(priority: .userInitiated) { [ages] in
                batch.map { ($0, Self.measure($0, minimumAge: ages[$0])) }
            }.value
            // An age picked while measuring makes that category's size stale:
            // measure it again rather than show the old count.
            let current = minimumAges
            for (category, scan) in measured {
                if current[category] == ages[category] { scans[category] = scan } else { pending.insert(category) }
            }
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
        await scan(categories)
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
/// Before 11.28.9, prune unlinks every file directly under `files/<xx>/`
/// whose link count is 1, then drops the index entries and metadata caches
/// of what it removed. On APFS pnpm clones files into projects instead of
/// hard-linking them (copy-on-write), so a package a project still uses has
/// a link count of 1 too and prune removes it: the project keeps working
/// and the next install downloads it again. A clone shares its blocks with
/// the store file, so removing that file frees nothing; sizes here count
/// only the blocks a file does not share.
///
/// From 11.28.9 prune also keeps every file that a registered project's
/// lockfile uses, read from pnpm's own store index, and removes more (the
/// global virtual store, cached clones, stale downloads). The app cannot
/// read those records, so it shows no size and reports what a clean freed.
public enum PnpmCLI {
    public static var executable: URL? {
        // Never touch a real pnpm store while tests redirect cleanup.
        guard CleanupCategory.overrideRoot == nil else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = SystemHooks.pnpmCandidates ?? defaultCandidates(home: home)
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Standalone installs first, then version managers, Homebrew, and
    /// finally each nvm Node from newest to oldest (corepack and
    /// `npm i -g pnpm` put pnpm next to that Node's binary).
    static func defaultCandidates(home: String) -> [String] {
        [
            "\(home)/Library/pnpm/pnpm",
            "\(home)/.local/share/pnpm/pnpm",
            "\(home)/.volta/bin/pnpm",
            "/opt/homebrew/bin/pnpm",
            "/usr/local/bin/pnpm",
        ] + nvmCandidates(home: home)
    }

    /// `~/.nvm/versions/node/v*/bin/pnpm`, newest Node first; empty without nvm.
    static func nvmCandidates(home: String) -> [String] {
        let versions = URL(fileURLWithPath: home).appending(path: ".nvm/versions/node")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? []
        return names.filter { $0.hasPrefix("v") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { versions.appending(path: "\($0)/bin/pnpm").path }
    }

    /// Size of what `pnpm store prune` would free.
    public static func measure() -> CategoryScan {
        guard let pnpm = executable else { return CategoryScan(bytes: 0, items: 0, readable: false, installed: false) }
        guard let store = storePath(pnpm) else { return CategoryScan(bytes: 0, items: 0, readable: false, installed: true) }
        guard prunesByLinkCount(pnpm) else { return CategoryScan(bytes: 0, items: 0, readable: true, installed: true, sized: false) }
        let u = unreferenced(in: store.appending(path: "files"))
        return CategoryScan(bytes: u.bytes, items: u.items, readable: true, installed: true)
    }

    /// Bytes freed is the change in the store volume's free space: the
    /// store's own sizes would count blocks that clones still hold.
    public static func prune() -> (bytes: Int64, failed: Int) {
        guard let pnpm = executable else { return (0, 0) }
        guard let store = storePath(pnpm) else { return (0, 1) }
        let before = SystemHooks.volumeAvailable(store)
        // No time limit: stopping prune midway leaves a store with fewer
        // files, which is safe, but a large store needs minutes and a cut
        // run would report a failure for work that was progressing.
        let failed = ToolCLI.run(pnpm, ["store", "prune"], timeout: nil) == nil ? 1 : 0
        let after = SystemHooks.volumeAvailable(store)
        guard let before, let after else { return (0, failed) }
        return (max(0, after - before), failed)
    }

    /// The active store, as `pnpm store path` prints it; nil when the CLI
    /// fails. Remembered per CLI so a scan starts Node once, not on every
    /// measure; asked again once the remembered folder is gone.
    static func storePath(_ pnpm: URL) -> URL? {
        if let cached = storeCache.value(pnpm.path), FileManager.default.fileExists(atPath: cached.path) { return cached }
        guard let path = run(pnpm, ["store", "path"])?.trimmingCharacters(in: .whitespacesAndNewlines), path.hasPrefix("/") else { return nil }
        let store = URL(fileURLWithPath: path)
        storeCache.set(pnpm.path, store)
        return store
    }

    static let storeCache = LockedCache<String, URL>()

    /// The first release whose prune keeps files that projects use.
    static let tracksProjects = [11, 28, 9]

    /// True when this pnpm prunes by link count alone, so the app can size
    /// what it would remove. A version that cannot be read counts as newer:
    /// showing no size beats showing a wrong one.
    static func prunesByLinkCount(_ pnpm: URL) -> Bool {
        guard let version = version(pnpm) else { return false }
        return version.lexicographicallyPrecedes(tracksProjects)
    }

    /// `pnpm --version` as [major, minor, patch]; nil when the CLI fails or
    /// prints something else. Remembered until the CLI file changes (an
    /// upgrade replaces it).
    static func version(_ pnpm: URL) -> [Int]? {
        let target = pnpm.resolvingSymlinksInPath()
        let modified = (try? target.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let key = "\(target.path)|\(modified?.timeIntervalSince1970 ?? 0)"
        if let cached = versionCache.value(key) { return cached }
        guard let output = run(pnpm, ["--version"]) else { return nil }
        let parsed = parseVersion(output)
        versionCache.set(key, parsed)
        return parsed
    }

    static let versionCache = LockedCache<String, [Int]>()

    /// "11.28.9", "12.0.0-rc.1" or "10.24.0\n" to three numbers; nil otherwise.
    static func parseVersion(_ text: String) -> [Int]? {
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-", maxSplits: 1).first ?? ""
        let parts = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        return parts.compactMap { $0 }
    }

    /// The files prune removes: those directly under `files/<xx>/` with a
    /// single link, skipping the `.json` index files pnpm keeps there. A
    /// missing folder (nothing installed yet) counts as empty. A volume that
    /// reports no unshared size (not APFS) has no clones: the allocated size
    /// is what removing a file frees.
    static func unreferenced(
        in files: URL, unshared: (URL) -> Int64? = FileCleanup.privateSize(of:)
    ) -> (bytes: Int64, items: Int) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .linkCountKey, .totalFileAllocatedSizeKey]
        var bytes: Int64 = 0, items = 0
        for dir in (try? fm.contentsOfDirectory(at: files, includingPropertiesForKeys: nil)) ?? [] {
            for item in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? [] {
                guard item.pathExtension != "json", let v = try? item.resourceValues(forKeys: keys),
                      v.isRegularFile == true, v.linkCount == 1 else { continue }
                bytes += unshared(item) ?? Int64(v.totalFileAllocatedSize ?? 0)
                items += 1
            }
        }
        return (bytes, items)
    }

    private static func run(_ pnpm: URL, _ arguments: [String]) -> String? {
        ToolCLI.run(pnpm, arguments, timeout: SystemHooks.pnpmTimeout)
    }
}

/// A dictionary that background scans read and write.
final class LockedCache<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Key: Value] = [:]
    func value(_ key: Key) -> Value? { lock.withLock { storage[key] } }
    func set(_ key: Key, _ value: Value?) { lock.withLock { storage[key] = value } }
    func removeAll() { lock.withLock { storage.removeAll() } }
}

/// Runs a developer tool's CLI on behalf of DockerCLI and PnpmCLI.
enum ToolCLI {
    /// nil on launch failure, timeout or non-zero exit. A nil timeout waits
    /// for the CLI to finish however long it takes.
    static func run(_ tool: URL, _ arguments: [String], timeout: TimeInterval?) -> String? {
        let p = Process()
        p.executableURL = tool
        p.arguments = arguments
        p.environment = environment(for: tool)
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
        guard exited.wait(timeout: timeout.map { .now() + $0 } ?? .distantFuture) == .success else {
            p.terminate()
            _ = exited.wait(timeout: .now() + 5)
            return nil
        }
        // EOF arrives once the CLI and any child holding stdout have exited.
        guard drained.wait(timeout: .now() + 5) == .success else { return nil }
        return p.terminationStatus == 0 ? String(decoding: collected.data, as: UTF8.self) : nil
    }

    /// Only HOME and PATH, so a variable the app inherited (such as
    /// `npm_config_store_dir` or `DOCKER_HOST`) cannot point the CLI at other
    /// data. Apps launched from Finder get a minimal PATH; Docker's helpers
    /// and the Node a pnpm needs sit next to the CLI, and Apple Silicon
    /// Homebrew comes before an Intel one in /usr/local.
    static func environment(for tool: URL) -> [String: String] {
        [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": [tool.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":"),
        ]
    }
}

/// Written once by the drain task, read after its semaphore signals.
private final class OutputBox: @unchecked Sendable {
    var data = Data()
}
