import Foundation

/// How a cleanup category measures and removes what it holds. Each category
/// names its backend once, in `CleanupCategory.backend`, so DiskCleaner and
/// the UI never branch on a category.
public protocol CleanupBackend: Sendable {
    /// False where an age cannot apply: a CLI decides what to prune, or Finder empties everything.
    var supportsAge: Bool { get }
    /// Folders the backend reads; empty for backends that go through a CLI.
    var directories: [URL] { get }
    /// What the size column shows when nothing could be read.
    var unreadableText: String { get }
    /// - Parameter minimumAge: seconds; 0 counts every item.
    func measure(minimumAge: TimeInterval) -> CategoryScan
    func delete(minimumAge: TimeInterval) async -> CleanupResult
}

/// What one category's delete freed.
public struct CleanupResult: Equatable, Sendable {
    public var bytes: Int64
    /// Items left in place because they were in use or protected.
    public var failed: Int
    /// True when space was freed that could not be counted (the Trash without Full Disk Access).
    public var unmeasured: Bool

    public init(bytes: Int64, failed: Int, unmeasured: Bool = false) {
        self.bytes = bytes
        self.failed = failed
        self.unmeasured = unmeasured
    }
}

/// Removes the contents of regenerable folders, skipping items younger than the age.
public struct FolderBackend: CleanupBackend {
    public let directories: [URL]
    /// When true the category counts as not installed while none of its
    /// folders exist, so Settings and the popover leave out tools this Mac lacks.
    public let requiresFolder: Bool

    public init(_ directories: [URL], requiresFolder: Bool) {
        self.directories = directories
        self.requiresFolder = requiresFolder
    }

    public var supportsAge: Bool { true }
    public var unreadableText: String { "No access" }

    public func measure(minimumAge: TimeInterval) -> CategoryScan {
        let m = FileCleanup.measure(directories, minimumAge: minimumAge)
        var scan = CategoryScan(bytes: m.bytes, items: m.items, readable: m.readable)
        if requiresFolder {
            scan.installed = directories.contains { FileManager.default.fileExists(atPath: $0.path) }
        }
        return scan
    }

    public func delete(minimumAge: TimeInterval) async -> CleanupResult {
        // Never remove this app's own cache folder while it is running.
        let own: Set<String> = [Bundle.main.bundleIdentifier ?? "stvn.foss.leds"]
        let r = FileCleanup.removeContents(of: directories, minimumAge: minimumAge, excluding: own)
        return CleanupResult(bytes: r.bytes, failed: r.failed)
    }
}

/// The Trash is measured by reading ~/.Trash but emptied by Finder, which
/// works even when this app lacks Full Disk Access to read the folder.
public struct TrashBackend: CleanupBackend {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    public var supportsAge: Bool { false }
    public var directories: [URL] { [folder] }
    public var unreadableText: String { "via Finder" }

    public func measure(minimumAge: TimeInterval) -> CategoryScan {
        let m = FileCleanup.measure([folder], minimumAge: 0)
        return CategoryScan(bytes: m.bytes, items: m.items, readable: m.readable)
    }

    /// Measures right before emptying, not from the last scan: the Trash may have changed since.
    public func delete(minimumAge: TimeInterval) async -> CleanupResult {
        let trash = measure(minimumAge: 0)
        guard await SystemHooks.appleScript("tell application \"Finder\" to empty trash")?.status == 0 else {
            return CleanupResult(bytes: 0, failed: 1)
        }
        return CleanupResult(bytes: trash.bytes, failed: 0, unmeasured: !trash.readable)
    }
}

extension DockerCLI: CleanupBackend {
    public var supportsAge: Bool { false }
    public var directories: [URL] { [] }
    public var unreadableText: String { "Not running" }
    public func measure(minimumAge: TimeInterval) -> CategoryScan { Self.measure() }
    public func delete(minimumAge: TimeInterval) async -> CleanupResult {
        let r = Self.prune()
        return CleanupResult(bytes: r.bytes, failed: r.failed)
    }
}

extension PnpmCLI: CleanupBackend {
    public var supportsAge: Bool { false }
    public var directories: [URL] { [] }
    public var unreadableText: String { "No store" }
    public func measure(minimumAge: TimeInterval) -> CategoryScan { Self.measure() }
    public func delete(minimumAge: TimeInterval) async -> CleanupResult {
        let r = Self.prune()
        return CleanupResult(bytes: r.bytes, failed: r.failed)
    }
}
