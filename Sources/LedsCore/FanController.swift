import Foundation
import Observation


/// Applies fan modes through the helper and keeps the helper's watchdog
/// fed while a manual mode is active.
@MainActor
@Observable
public final class FanController {
    public private(set) var mode: FanMode = .auto
    public private(set) var applying = false
    public var customRPM: Double = 4000
    public var lastError: String?

    @ObservationIgnored private let helper: HelperManager
    @ObservationIgnored private var lastHeartbeat = Date.distantPast
    /// True from the first fan write until a successful FAN_AUTO_ALL. Unlike
    /// `mode`, it covers a manual apply that failed part-way.
    @ObservationIgnored public private(set) var mayBeForced = false

    public init(helper: HelperManager) {
        self.helper = helper
    }

    public func targetRPM(for mode: FanMode, fan: FanInfo, boostPercent: Double) -> Double {
        mode.targetRPM(for: fan, boostPercent: boostPercent, customRPM: customRPM)
    }

    public func apply(_ newMode: FanMode, fans: [FanInfo], boostPercent: Double) async {
        guard helper.isReady else {
            lastError = HelperError.notRunning.localizedDescription
            return
        }
        applying = true
        defer { applying = false }
        do {
            if newMode == .auto {
                _ = try await helper.send(.fanAutoAll)
                mayBeForced = false
            } else {
                for fan in fans {
                    let rpm = targetRPM(for: newMode, fan: fan, boostPercent: boostPercent)
                    // Set before sending: a timed-out write may still have reached the SMC.
                    mayBeForced = true
                    // The helper retries for up to SMC.fanUnlockTimeout while the override engages.
                    _ = try await helper.send(.fanSet(id: fan.id, rpm: rpm), timeout: Int(SMC.fanUnlockTimeout) + 5)
                }
            }
            mode = newMode
            lastError = nil
            lastHeartbeat = Date()
        } catch {
            lastError = error.localizedDescription
            if newMode != .auto { await rollBack() }
        }
    }

    /// A manual mode that failed part-way may have forced some fans; hand
    /// them all back rather than leave a mix nobody tracks.
    private func rollBack() async {
        guard (try? await helper.send(.fanAutoAll)) != nil else { return }
        mayBeForced = false
        mode = .auto
    }

    /// Called every sample; pings the helper so its watchdog does not
    /// revert a manual mode while the app is alive.
    public func heartbeat(now: Date = Date()) {
        guard mode != .auto, helper.isReady, now.timeIntervalSince(lastHeartbeat) > 10 else { return }
        lastHeartbeat = now
        Task { _ = try? await helper.send(.ping, timeout: 2) }
    }

    /// Synchronous restore used while the app terminates.
    public func restoreAutoBlocking() {
        guard mayBeForced else { return }
        _ = try? HelperSocket.send(.fanAutoAll, timeout: 3)
        mayBeForced = false
        mode = .auto
    }
}
