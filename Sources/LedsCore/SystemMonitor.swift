import Foundation
import Observation


/// Samples every subsystem on a background queue and publishes the
/// results on the main actor at the user-selected interval.
@MainActor
@Observable
public final class SystemMonitor {
    public private(set) var cpu = CPUSample()
    public private(set) var memory = MemorySample()
    public private(set) var disk = DiskSample()
    public private(set) var network = NetworkSample()
    public private(set) var temperatures = TemperatureReading()
    public private(set) var fans: [FanInfo] = []
    public private(set) var smcAvailable = false
    /// Per-app usage, busiest first.
    public private(set) var apps: [AppUsage] = []

    /// Forces process reads every tick instead of every
    /// `backgroundProcessInterval` (offscreen snapshots). An open popover,
    /// reported by `visibleViews`, does the same.
    public var detailedProcesses = false
    /// True when the last process list came from the root helper and so
    /// includes other users' processes.
    public private(set) var processesIncludeSystem = false
    /// Reads processes through the root helper; set while the helper is ready.
    @ObservationIgnored public var processSource: (@Sendable () -> [ProcessRaw]?)?
    @ObservationIgnored public var backgroundProcessInterval: TimeInterval = 30

    public private(set) var cpuHistory = History()
    public private(set) var memoryHistory = History()
    public private(set) var downHistory = History()
    public private(set) var upHistory = History()

    /// The Sensors tab needs every sensor; the menu bar only needs groups.
    public var includeAllSensors = false
    /// Groups read while no full view is open (menu bar item, automation);
    /// nil reads every group.
    @ObservationIgnored public var temperatureGroups: Set<TemperatureGroup>?
    /// Reads every group regardless of open windows (offscreen snapshots).
    @ObservationIgnored public var forceFullTemperatures = false
    /// Which full views are on screen, asked every tick. Window visibility is
    /// used instead of onAppear/onDisappear because a MenuBarExtra(.window)
    /// panel keeps its content alive when closed, so onDisappear never fires
    /// and the full-cost mode would stay on for the life of the app.
    @ObservationIgnored public var visibleViews: (@MainActor () -> (popover: Bool, settings: Bool))?

    /// Samples now instead of at the next tick, so a view that just opened
    /// does not show blanks for up to one interval.
    public func refreshNow() {
        if timer != nil { tick() }
    }

    /// Replaces the SMC as the source of fan readings (fake-system runs).
    @ObservationIgnored public var fanSource: (@Sendable () -> [FanInfo])?

    /// Called after each published sample (automation, fan heartbeat).
    public var onSample: (() -> Void)?

    @ObservationIgnored private let queue = DispatchQueue(label: "leds.monitor", qos: .utility)
    @ObservationIgnored private let cpuSampler = CPUSampler()
    @ObservationIgnored private let memorySampler = MemorySampler()
    @ObservationIgnored private let diskSampler = DiskSampler()
    @ObservationIgnored private let networkSampler = NetworkSampler()
    @ObservationIgnored private let processSampler = ProcessSampler()
    @ObservationIgnored private var lastProcessSample = Date.distantPast
    @ObservationIgnored private var smc: SMC?
    @ObservationIgnored private var temperatureReader: TemperatureReader?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var inFlight = false

    public init() {
        queue.async { [weak self] in
            let smc = try? SMC()
            let reader = TemperatureReader(smc: smc)
            DispatchQueue.main.async {
                self?.smc = smc
                self?.temperatureReader = reader
                self?.smcAvailable = smc != nil
            }
        }
    }

    public func start(interval: Double) {
        timer?.invalidate()
        tick()
        let period = max(0.5, interval)
        let t = Timer(timeInterval: period, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Wide tolerance lets the OS coalesce this wakeup with others; sample
        // timing jitter is invisible in a menu bar readout.
        t.tolerance = period * 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func refreshDiskCapacity() {
        diskSampler.refreshCapacityNow()
    }

    private func tick() {
        // Skip a tick rather than queueing work if the previous sample is slow.
        guard !inFlight else { return }
        inFlight = true
        let includeAll = includeAllSensors
        let visible = visibleViews?() ?? (popover: false, settings: false)
        let fullTemperatures = forceFullTemperatures || visible.popover || visible.settings
        let groups = fullTemperatures ? nil : temperatureGroups
        let detailed = detailedProcesses || visible.popover
        let smc = smc
        let fanSource = fanSource
        let reader = temperatureReader
        let cpuSampler = cpuSampler, memorySampler = memorySampler
        let diskSampler = diskSampler, networkSampler = networkSampler
        let now = Date()
        let readProcesses = detailed || now.timeIntervalSince(lastProcessSample) >= backgroundProcessInterval
        if readProcesses { lastProcessSample = now }
        let processSampler = processSampler
        let processSource = processSource
        queue.async { [weak self] in
            let cpu = cpuSampler.sample()
            let memory = memorySampler.sample()
            let disk = diskSampler.sample()
            let network = networkSampler.sample()
            let temps = reader?.read(includeAllSensors: includeAll, groups: groups) ?? TemperatureReading()
            let fans = fanSource?() ?? smc?.fans() ?? []
            let rooted = readProcesses ? processSource?() : nil
            let apps = readProcesses ? processSampler.sample(processes: rooted) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.cpu = cpu
                self.memory = memory
                self.disk = disk
                self.network = network
                self.temperatures = temps
                self.fans = fans
                if let apps {
                    self.apps = apps
                    self.processesIncludeSystem = rooted != nil
                }
                self.cpuHistory.append(cpu.total)
                self.memoryHistory.append(memory.usedFraction)
                self.downHistory.append(network.downRate)
                self.upHistory.append(network.upRate)
                self.inFlight = false
                self.onSample?()
            }
        }
    }
}
