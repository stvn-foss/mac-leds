import Foundation

public enum CleanupCategory: String, CaseIterable, Identifiable, Hashable {
    case userCaches, logs, temporary, xcode, simulator, docker, npm, pnpm, gradle, trash
    public var id: String { rawValue }

    public static let general: [CleanupCategory] = [.userCaches, .logs, .temporary, .trash]
    public static let developerTools: [CleanupCategory] = [.xcode, .simulator, .docker, .npm, .pnpm, .gradle]

    public var isDeveloperTool: Bool { Self.developerTools.contains(self) }

    public var title: String {
        switch self {
        case .userCaches: return "App caches"
        case .logs: return "Logs"
        case .temporary: return "Temporary files"
        case .xcode: return "Xcode"
        case .simulator: return "iOS Simulator"
        case .docker: return "Docker"
        case .npm: return "npm"
        case .pnpm: return "pnpm"
        case .gradle: return "Gradle"
        case .trash: return "Trash"
        }
    }

    public var detail: String {
        switch self {
        case .userCaches: return "~/Library/Caches — rebuilt by apps on demand"
        case .logs: return "~/Library/Logs"
        case .temporary: return "Your temp folder"
        case .xcode: return "DerivedData and device support files, rebuilt on next build or device connect"
        case .simulator: return "CoreSimulator caches"
        case .docker: return "Build cache and dangling images; containers and volumes are kept"
        case .npm: return "~/.npm/_cacache"
        case .pnpm: return "Store files pnpm store prune finds unused; later installs download them again"
        case .gradle: return "~/.gradle/caches"
        case .trash: return "Items in the Trash"
        }
    }

    public var symbol: String {
        switch self {
        case .userCaches: return "shippingbox"
        case .logs: return "doc.text"
        case .temporary: return "clock.arrow.circlepath"
        case .xcode: return "hammer"
        case .simulator: return "iphone"
        case .docker: return "cube.box"
        case .npm: return "shippingbox.circle"
        case .pnpm: return "archivebox"
        case .gradle: return "square.stack.3d.up"
        case .trash: return "trash"
        }
    }

    /// LEDS_CLEANUP_ROOT redirects every category into a scratch folder
    /// so `--selftest` can run cleanup end to end without touching real data.
    public static var overrideRoot: URL? {
        ProcessInfo.processInfo.environment["LEDS_CLEANUP_ROOT"].map { URL(fileURLWithPath: $0) }
    }

    /// The one place that says how each category is measured and cleaned.
    public var backend: any CleanupBackend {
        let override = Self.overrideRoot
        let home = override ?? FileManager.default.homeDirectoryForCurrentUser
        func folders(_ paths: String...) -> FolderBackend {
            FolderBackend(paths.map { home.appending(path: $0) }, requiresFolder: isDeveloperTool)
        }
        switch self {
        case .userCaches: return folders("Library/Caches")
        case .logs: return folders("Library/Logs")
        case .temporary:
            return FolderBackend([override?.appending(path: "tmp") ?? URL(fileURLWithPath: NSTemporaryDirectory())], requiresFolder: isDeveloperTool)
        case .xcode:
            return folders(
                "Library/Developer/Xcode/DerivedData",
                "Library/Developer/Xcode/iOS DeviceSupport",
                "Library/Developer/Xcode/macOS DeviceSupport"
            )
        case .simulator: return folders("Library/Developer/CoreSimulator/Caches")
        case .docker: return DockerCLI()
        case .npm: return folders(".npm/_cacache")
        case .pnpm: return PnpmCLI()
        case .gradle: return folders(".gradle/caches")
        case .trash: return TrashBackend(folder: home.appending(path: ".Trash"))
        }
    }

    /// Folders the category reads; empty for Docker and pnpm, which go through their CLIs.
    public var directories: [URL] { backend.directories }

    /// Items younger than this are skipped (open temp files, in-flight downloads).
    /// The default; Settings lets the user pick another age per category.
    public var defaultAge: CleanupAge {
        self == .temporary ? .days3 : .none
    }

    /// Settings offers an age only where the backend can honour it.
    public var supportsMinimumAge: Bool { backend.supportsAge }
}

/// How long an item must go unmodified before cleanup removes it. The raw
/// value is the number of days, which is also what Preferences stores.
public enum CleanupAge: Int, CaseIterable, Identifiable, Sendable {
    case none = 0, days3 = 3, week = 7, weeks2 = 14, month = 30
    public var id: Int { rawValue }

    public var seconds: TimeInterval { TimeInterval(rawValue) * 86_400 }

    /// 3 days, 1 week, 2 weeks, 1 month; "any age" for `.none`.
    public var span: String {
        switch self {
        case .none: return "any age"
        case .days3: return "3 days"
        case .week: return "1 week"
        case .weeks2: return "2 weeks"
        case .month: return "1 month"
        }
    }

    /// The choice as Settings lists it.
    public var label: String { self == .none ? "Clean everything" : "Unmodified for \(span)" }
}

public struct CategoryScan: Equatable {
    public var bytes: Int64
    public var items: Int
    /// False when macOS privacy protection blocks reading (Trash without Full
    /// Disk Access), when Docker is installed but its engine is not running, or
    /// when pnpm cannot name its store.
    public var readable: Bool
    /// False when the tool is absent: none of its folders exist, or no Docker or pnpm CLI.
    public var installed: Bool = true
    /// False when the tool decides what to remove from records the app cannot
    /// read (pnpm 11.28.9 and later), so bytes and items stay 0 until a clean
    /// reports what it freed.
    public var sized: Bool = true

    public init(bytes: Int64, items: Int, readable: Bool, installed: Bool = true, sized: Bool = true) {
        self.bytes = bytes
        self.items = items
        self.readable = readable
        self.installed = installed
        self.sized = sized
    }
}

