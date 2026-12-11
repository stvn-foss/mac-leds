import Foundation

/// File-system primitives behind disk cleanup. They operate on the direct
/// children of a directory and never follow symbolic links, so a link
/// inside a cache folder cannot redirect deletion elsewhere.
public enum FileCleanup {
    public struct Measurement: Equatable, Sendable {
        public var bytes: Int64
        public var items: Int
        /// False when the directory exists but cannot be listed (privacy protection).
        public var readable: Bool
    }

    public struct Removal: Equatable, Sendable {
        public var bytes: Int64
        public var failed: Int
    }

    static func children(of dir: URL) -> [URL]? {
        try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
            options: []
        )
    }

    /// An item is old enough only if nothing inside it is newer than
    /// `minimumAge`: a folder's own date does not change when a file deep
    /// inside it is written, so checking the top level alone would delete
    /// a live app's working files.
    static func eligible(_ url: URL, minimumAge: TimeInterval, now: Date) -> Bool {
        guard minimumAge > 0 else { return true }
        let cutoff = now.addingTimeInterval(-minimumAge)
        func isRecent(_ item: URL) -> Bool {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return (modified ?? .distantPast) > cutoff
        }
        if isRecent(url) { return false }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else { return true }
        let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: [], errorHandler: { _, _ in true }
        )
        while let item = enumerator?.nextObject() as? URL {
            if isRecent(item) { return false }
        }
        return true
    }

    /// Bytes of a file's blocks that no APFS clone shares: what deleting it
    /// frees. nil when the file is missing or its volume does not report it
    /// (not APFS).
    public static func privateSize(of url: URL) -> Int64? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        // A UInt32 length, then the off_t packed right after it (unaligned).
        var buffer = [UInt8](repeating: 0, count: 16)
        let status = buffer.withUnsafeMutableBytes {
            getattrlist(url.path, &request, $0.baseAddress, $0.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
        }
        return buffer.withUnsafeBytes { raw in
            guard status == 0, raw.load(as: UInt32.self) >= 12 else { return nil }
            return raw.loadUnaligned(fromByteOffset: 4, as: Int64.self)
        }
    }

    /// On-disk (allocated) size, the figure Finder's "size on disk" and `du` report.
    public static func allocatedSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isSymbolicLink == true { return 0 }
        if values.isDirectory != true { return Int64(values.totalFileAllocatedSize ?? 0) }
        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }
        )
        while let item = enumerator?.nextObject() as? URL {
            if let v = try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey]) {
                total += Int64(v.totalFileAllocatedSize ?? 0)
            }
        }
        return total
    }

    public static func measure(_ directories: [URL], minimumAge: TimeInterval, now: Date = Date()) -> Measurement {
        var m = Measurement(bytes: 0, items: 0, readable: true)
        for dir in directories {
            guard FileManager.default.fileExists(atPath: dir.path) else { continue }
            guard let items = children(of: dir) else {
                m.readable = false
                continue
            }
            for item in items where eligible(item, minimumAge: minimumAge, now: now) {
                m.bytes += allocatedSize(of: item)
                m.items += 1
            }
        }
        return m
    }

    /// Removes eligible children of each directory, keeping the directory itself.
    public static func removeContents(
        of directories: [URL], minimumAge: TimeInterval, excluding: Set<String> = [], now: Date = Date()
    ) -> Removal {
        var r = Removal(bytes: 0, failed: 0)
        for dir in directories {
            guard let items = children(of: dir) else { continue }
            for item in items where eligible(item, minimumAge: minimumAge, now: now) {
                if excluding.contains(item.lastPathComponent) { continue }
                let size = allocatedSize(of: item)
                do {
                    try FileManager.default.removeItem(at: item)
                    r.bytes += size
                } catch {
                    // Partially removed directories still free space; count what is gone.
                    // allocatedSize is 0 for an item that no longer exists.
                    let remaining = allocatedSize(of: item)
                    r.bytes += max(0, size - remaining)
                    r.failed += 1
                }
            }
        }
        return r
    }
}
