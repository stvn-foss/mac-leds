import Foundation

/// Pure decision functions for automatic cleanup, kept apart from the UI
/// model so their thresholds and cooldowns can be checked directly.
public enum AutomationRules {
    public struct MemoryInput: Sendable {
        public var enabled: Bool
        public var helperReady: Bool
        public var alreadyRunning: Bool
        public var lastRun: Date
        public var cooldown: TimeInterval
        /// true = trigger on pressure Warning/Critical, false = on used %.
        public var triggerOnPressure: Bool
        /// Kernel level: 1 normal, 2 warning, 4 critical.
        public var pressureLevel: Int
        public var usedPercent: Double
        public var thresholdPercent: Double

        public init(enabled: Bool, helperReady: Bool, alreadyRunning: Bool, lastRun: Date, cooldown: TimeInterval,
                    triggerOnPressure: Bool, pressureLevel: Int, usedPercent: Double, thresholdPercent: Double) {
            self.enabled = enabled
            self.helperReady = helperReady
            self.alreadyRunning = alreadyRunning
            self.lastRun = lastRun
            self.cooldown = cooldown
            self.triggerOnPressure = triggerOnPressure
            self.pressureLevel = pressureLevel
            self.usedPercent = usedPercent
            self.thresholdPercent = thresholdPercent
        }
    }

    public static func shouldCleanMemory(_ i: MemoryInput, now: Date = Date()) -> Bool {
        guard i.enabled, i.helperReady, !i.alreadyRunning, now.timeIntervalSince(i.lastRun) >= i.cooldown else { return false }
        return i.triggerOnPressure ? i.pressureLevel > 1 : i.usedPercent >= i.thresholdPercent
    }

    /// Disk cleanup runs at most this often, so a cleanup that cannot get
    /// above the threshold does not churn caches continuously.
    public static let diskCooldown: TimeInterval = 6 * 3600

    public struct DiskInput: Sendable {
        public var enabled: Bool
        public var alreadyRunning: Bool
        public var hasCategories: Bool
        public var totalBytes: Int64
        public var availableBytes: Int64
        public var thresholdGB: Double
        public var lastRun: Date

        public init(enabled: Bool, alreadyRunning: Bool, hasCategories: Bool, totalBytes: Int64,
                    availableBytes: Int64, thresholdGB: Double, lastRun: Date) {
            self.enabled = enabled
            self.alreadyRunning = alreadyRunning
            self.hasCategories = hasCategories
            self.totalBytes = totalBytes
            self.availableBytes = availableBytes
            self.thresholdGB = thresholdGB
            self.lastRun = lastRun
        }
    }

    public static func shouldCleanDisk(_ i: DiskInput, now: Date = Date()) -> Bool {
        // totalBytes == 0 means capacity has not been read yet; never act on that.
        guard i.enabled, !i.alreadyRunning, i.hasCategories, i.totalBytes > 0 else { return false }
        guard Double(i.availableBytes) < i.thresholdGB * 1_000_000_000 else { return false }
        return now.timeIntervalSince(i.lastRun) >= diskCooldown
    }

    // MARK: - Fan temperature trigger

    /// Degrees below the threshold the sensor must fall before fans are
    /// released, so a reading hovering at the threshold does not toggle them.
    public static let fanTriggerHysteresis: Double = 5

    public enum FanTriggerAction: Equatable, Sendable {
        case none, engage, release
    }

    public struct FanTriggerInput: Sendable {
        public var enabled: Bool
        public var helperReady: Bool
        /// A fan command is in flight; decide again on the next sample.
        public var applying: Bool
        /// The trigger currently holds the fans in its mode.
        public var engaged: Bool
        public var engagedAt: Date
        /// The user picked a manual mode themselves; the trigger never overrides it.
        public var userManualMode: Bool
        public var temperature: Double?
        public var thresholdCelsius: Double
        /// Minimum time fans stay boosted once engaged.
        public var minimumHold: TimeInterval
        /// After a failed engage the trigger waits until this time before trying again.
        public var retryAfter: Date

        public init(enabled: Bool, helperReady: Bool, applying: Bool, engaged: Bool, engagedAt: Date,
                    userManualMode: Bool, temperature: Double?, thresholdCelsius: Double, minimumHold: TimeInterval,
                    retryAfter: Date = .distantPast) {
            self.enabled = enabled
            self.helperReady = helperReady
            self.applying = applying
            self.engaged = engaged
            self.engagedAt = engagedAt
            self.userManualMode = userManualMode
            self.temperature = temperature
            self.thresholdCelsius = thresholdCelsius
            self.minimumHold = minimumHold
            self.retryAfter = retryAfter
        }
    }

    public static func fanTrigger(_ i: FanTriggerInput, now: Date = Date()) -> FanTriggerAction {
        guard i.helperReady, !i.applying else { return .none }
        if i.engaged {
            // Turning the trigger off hands the fans straight back.
            guard i.enabled else { return .release }
            guard let t = i.temperature, now.timeIntervalSince(i.engagedAt) >= i.minimumHold else { return .none }
            return t <= i.thresholdCelsius - fanTriggerHysteresis ? .release : .none
        }
        guard i.enabled, !i.userManualMode, now >= i.retryAfter, let t = i.temperature else { return .none }
        return t >= i.thresholdCelsius ? .engage : .none
    }
}
