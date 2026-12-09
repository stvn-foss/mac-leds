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

    public private(set) var cpuHistory = History()
    public private(set) var memoryHistory = History()
    public private(set) var downHistory = History()
    public private(set) var upHistory = History()

    /// The Sensors tab needs every sensor; the menu bar only needs groups.
    public var includeAllSensors = false

    /// Replaces the SMC as the source of fan readings (fake-system runs).
    @ObservationIgnored public var fanSource: (@Sendable () -> [FanInfo])?

    /// Called after each published sample (automation, fan heartbeat).
    public var onSample: (() -> Void)?

    @ObservationIgnored private let queue = DispatchQueue(label: "leds.monitor", qos: .utility)
    @ObservationIgnored private let cpuSampler = CPUSampler()
    @ObservationIgnored private let memorySampler = MemorySampler()
    @ObservationIgnored private let diskSampler = DiskSampler()
    @ObservationIgnored private let networkSampler = NetworkSampler()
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
        let t = Timer(timeInterval: max(0.5, interval), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = interval * 0.1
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
        let smc = smc
        let fanSource = fanSource
        let reader = temperatureReader
        let cpuSampler = cpuSampler, memorySampler = memorySampler
        let diskSampler = diskSampler, networkSampler = networkSampler
        queue.async { [weak self] in
            let cpu = cpuSampler.sample()
            let memory = memorySampler.sample()
            let disk = diskSampler.sample()
            let network = networkSampler.sample()
            let temps = reader?.read(includeAllSensors: includeAll) ?? TemperatureReading()
            let fans = fanSource?() ?? smc?.fans() ?? []
            DispatchQueue.main.async {
                guard let self else { return }
                self.cpu = cpu
                self.memory = memory
                self.disk = disk
                self.network = network
                self.temperatures = temps
                self.fans = fans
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
