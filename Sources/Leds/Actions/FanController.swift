import Foundation
import Observation
import LedsCore

enum FanMode: String, CaseIterable, Identifiable {
    case auto, boost, max, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .boost: return "Boost"
        case .max: return "Max"
        case .custom: return "Custom"
        }
    }
}

/// Applies fan modes through the helper and keeps the helper's watchdog
/// fed while a manual mode is active.
@MainActor
@Observable
final class FanController {
    private(set) var mode: FanMode = .auto
    private(set) var applying = false
    var customRPM: Double = 4000
    var lastError: String?

    @ObservationIgnored private let helper: HelperManager
    @ObservationIgnored private var lastHeartbeat = Date.distantPast

    init(helper: HelperManager) {
        self.helper = helper
    }

    func targetRPM(for mode: FanMode, fan: FanInfo, boostPercent: Double) -> Double {
        switch mode {
        case .auto: return fan.target
        case .boost: return fan.minimum + (fan.maximum - fan.minimum) * boostPercent / 100
        case .max: return fan.maximum
        case .custom: return customRPM
        }
    }

    func apply(_ newMode: FanMode, fans: [FanInfo], boostPercent: Double) async {
        guard helper.isReady else {
            lastError = HelperError.notRunning.localizedDescription
            return
        }
        applying = true
        defer { applying = false }
        do {
            if newMode == .auto {
                _ = try await helper.send(.fanAutoAll)
            } else {
                for fan in fans {
                    let rpm = targetRPM(for: newMode, fan: fan, boostPercent: boostPercent)
                    // The helper retries for up to SMC.fanUnlockTimeout while the override engages.
                    _ = try await helper.send(.fanSet(id: fan.id, rpm: rpm), timeout: Int(SMC.fanUnlockTimeout) + 5)
                }
            }
            mode = newMode
            lastError = nil
            lastHeartbeat = Date()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Called every sample; pings the helper so its watchdog does not
    /// revert a manual mode while the app is alive.
    func heartbeat() {
        guard mode != .auto, helper.isReady, Date().timeIntervalSince(lastHeartbeat) > 10 else { return }
        lastHeartbeat = Date()
        Task { _ = try? await helper.send(.ping, timeout: 2) }
    }

    /// Synchronous restore used while the app terminates.
    func restoreAutoBlocking() {
        guard mode != .auto else { return }
        _ = try? HelperSocket.send(.fanAutoAll, timeout: 3)
        mode = .auto
    }
}
