import Foundation

public enum CleanupCategory: String, CaseIterable, Identifiable, Hashable {
    case userCaches, logs, temporary, xcode, simulator, docker, npm, gradle, trash
    public var id: String { rawValue }

    public static let general: [CleanupCategory] = [.userCaches, .logs, .temporary, .trash]
    public static let developerTools: [CleanupCategory] = [.xcode, .simulator, .docker, .npm, .gradle]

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
        case .gradle: return "square.stack.3d.up"
        case .trash: return "trash"
        }
    }

    /// LEDS_CLEANUP_ROOT redirects every category into a scratch folder
    /// so `--selftest` can run cleanup end to end without touching real data.
    public static var overrideRoot: URL? {
        ProcessInfo.processInfo.environment["LEDS_CLEANUP_ROOT"].map { URL(fileURLWithPath: $0) }
    }

    /// Folders whose contents are removed. Docker is cleaned through its CLI instead.
    public var directories: [URL] {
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
    /// The default; Settings lets the user pick another age per category.
    public var minimumAge: TimeInterval {
        self == .temporary ? 3 * 86_400 : 0
    }

    /// False where an age cannot apply: Docker prunes through its CLI and
    /// Finder empties the whole Trash.
    public var supportsMinimumAge: Bool {
        self != .docker && self != .trash
    }
}

public struct CategoryScan: Equatable {
    public var bytes: Int64
    public var items: Int
    /// False when macOS privacy protection blocks reading (Trash without Full
    /// Disk Access), or when Docker is installed but its engine is not running.
    public var readable: Bool
    /// False when the tool is absent: none of its folders exist, or no Docker CLI.
    public var installed: Bool = true

    public init(bytes: Int64, items: Int, readable: Bool, installed: Bool = true) {
        self.bytes = bytes
        self.items = items
        self.readable = readable
        self.installed = installed
    }
}

