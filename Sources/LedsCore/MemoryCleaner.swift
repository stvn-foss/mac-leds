import Foundation
import Observation

/// Frees inactive file cache with `purge`. App memory is never touched:
/// purge only drops pages the kernel can rebuild from disk.
@MainActor
@Observable
public final class MemoryCleaner {
    public private(set) var running = false
    public private(set) var lastResult: String?
    public private(set) var lastRun: Date?

    @ObservationIgnored private let helper: HelperManager
    @ObservationIgnored private let sampler: MemorySampler

    public init(helper: HelperManager, sampler: MemorySampler = MemorySampler()) {
        self.helper = helper
        self.sampler = sampler
    }

    /// - Parameter interactive: allows an admin prompt when the helper is
    ///   absent. Automatic runs never prompt.
    @discardableResult
    public func clean(interactive: Bool) async -> Bool {
        guard !running else { return false }
        running = true
        defer { running = false }

        let before = sampler.sample()
        do {
            if helper.isReady {
                _ = try await helper.send(.purge, timeout: 60)
            } else if interactive {
                try await AdminShell.run("/usr/sbin/purge", prompt: "Mac Leds needs administrator rights to free memory.")
            } else {
                return false
            }
        } catch {
            lastResult = error.localizedDescription
            return false
        }
        let after = sampler.sample()
        let freed = after.free > before.free ? after.free - before.free : 0
        lastRun = Date()
        lastResult = "Freed \(Format.memory(freed)) of cached memory"
        return true
    }
}
