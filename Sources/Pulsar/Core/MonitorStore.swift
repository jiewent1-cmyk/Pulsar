import Foundation
import Combine

/// Fixed-length history of one metric, oldest first.
struct Series: Sendable {
    let capacity: Int
    private(set) var values: [Double] = []

    init(capacity: Int = 120) { self.capacity = capacity }

    mutating func append(_ v: Double) {
        values.append(v.isFinite ? v : 0)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }

    var last: Double { values.last ?? 0 }
    var peak: Double { values.max() ?? 0 }
    var average: Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
}

struct Histories: Sendable {
    var cpuTotal = Series(), cpuUser = Series(), cpuSystem = Series()
    var cores: [Int: Series] = [:]
    var memUsed = Series(), memPressure = Series(), swapUsed = Series(), memCompressed = Series()
    var netRx = Series(), netTx = Series()
    var diskRead = Series(), diskWrite = Series()
    var gpu = Series()
    var cpuTemp = Series(), gpuTemp = Series()
    var cpuPower = Series(), gpuPower = Series(), anePower = Series(), dramPower = Series()
    var systemPower = Series(), batteryPower = Series()
    var clusterFreq: [String: Series] = [:]
}

/// Owns every collector, samples them on one background queue and publishes results on main.
@MainActor
final class MonitorStore: ObservableObject {
    static let shared = MonitorStore()

    @Published private(set) var system: SystemInfo = .empty
    @Published private(set) var cpu: CPUSnapshot = .empty
    @Published private(set) var memory: MemorySnapshot = .empty
    @Published private(set) var gpus: [GPUSnapshot] = []
    @Published private(set) var diskIO: DiskIOSnapshot = .empty
    @Published private(set) var volumes: [VolumeInfo] = []
    @Published private(set) var network: NetworkSnapshot = .empty
    @Published private(set) var battery: BatterySnapshot = .none
    @Published private(set) var sensors: SensorSnapshot = .empty
    @Published private(set) var soc: SoCPowerSnapshot = .empty
    @Published private(set) var processes: [ProcessSample] = []
    @Published private(set) var history = Histories()
    @Published private(set) var lastSample = Date()

    /// Seconds between fast samples (CPU, memory, network, disk, GPU, SoC power).
    @Published var interval: Double = UserDefaults.standard.object(forKey: "interval") as? Double ?? 1.0 {
        didSet {
            UserDefaults.standard.set(interval, forKey: "interval")
            restartTimer()
        }
    }

    private let queue = DispatchQueue(label: "pulsar.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let engine = SamplerEngine()

    private init() {
        system = SystemInfoProvider.load()
        restartTimer()
    }

    private func restartTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(100))
        let engine = self.engine
        t.setEventHandler { [weak self] in
            let frame = engine.tick()
            Task { @MainActor [weak self] in self?.apply(frame) }
        }
        timer = t
        t.resume()
    }

    /// Ask for a process refresh right away (after a kill / suspend).
    func refreshProcessesSoon() {
        let engine = self.engine
        queue.asyncAfter(deadline: .now() + 0.3) {
            let list = engine.processesNow()
            Task { @MainActor [weak self] in self?.processes = list }
        }
    }

    private func apply(_ f: SamplerEngine.Frame) {
        var h = history
        cpu = f.cpu
        h.cpuTotal.append(f.cpu.total)
        h.cpuUser.append(f.cpu.user)
        h.cpuSystem.append(f.cpu.system + f.cpu.nice)
        for core in f.cpu.cores { h.cores[core.id, default: Series(capacity: 60)].append(core.total) }

        memory = f.memory
        h.memUsed.append(f.memory.usedRatio)
        h.memPressure.append(f.memory.pressureLevel)
        h.swapUsed.append(Double(f.memory.swapUsed))
        h.memCompressed.append(Double(f.memory.compressed))

        network = f.network
        h.netRx.append(f.network.totalRxPerSec)
        h.netTx.append(f.network.totalTxPerSec)

        diskIO = f.diskIO
        h.diskRead.append(f.diskIO.readBytesPerSec)
        h.diskWrite.append(f.diskIO.writeBytesPerSec)

        gpus = f.gpus
        h.gpu.append(f.gpus.first?.deviceUtilization ?? 0)

        soc = f.soc
        if f.soc.cpuW != nil || f.soc.gpuW != nil {
            h.cpuPower.append(f.soc.cpuW ?? 0)
            h.gpuPower.append(f.soc.gpuW ?? 0)
            h.anePower.append(f.soc.aneW ?? 0)
            h.dramPower.append(f.soc.dramW ?? 0)
        }
        for c in f.soc.clusters { h.clusterFreq[c.name, default: Series()].append(c.frequencyMHz) }

        if let s = f.sensors {
            sensors = s
            if let t = s.cpuTemperature { h.cpuTemp.append(t) }
            if let t = s.gpuTemperature { h.gpuTemp.append(t) }
            if let p = s.systemPowerW { h.systemPower.append(p) }
        }
        if let b = f.battery {
            battery = b
            if let p = b.powerW { h.batteryPower.append(p) }
        }
        if let p = f.processes { processes = p }
        if let v = f.volumes { volumes = v }

        history = h
        lastSample = Date()
    }
}

/// Lives on the sampler queue only.
final class SamplerEngine: @unchecked Sendable {
    struct Frame: Sendable {
        var cpu: CPUSnapshot
        var memory: MemorySnapshot
        var network: NetworkSnapshot
        var diskIO: DiskIOSnapshot
        var gpus: [GPUSnapshot]
        var soc: SoCPowerSnapshot
        var sensors: SensorSnapshot?
        var battery: BatterySnapshot?
        var processes: [ProcessSample]?
        var volumes: [VolumeInfo]?
    }

    private let cpu = CPUCollector()
    private let memory = MemoryCollector()
    private let network = NetworkCollector()
    private let disk = DiskCollector()
    private let gpu = GPUCollector()
    private let soc = SoCPowerCollector()
    private let sensors = SensorCollector()
    private let battery = BatteryCollector()
    private let procs = ProcessCollector()
    private var tickCount = 0

    func tick() -> Frame {
        defer { tickCount += 1 }
        let n = tickCount
        return Frame(
            cpu: cpu.sample(),
            memory: memory.sample(),
            network: network.sample(),
            diskIO: disk.sampleIO(),
            gpus: gpu.sample(),
            soc: soc.sample(),
            sensors: n % 2 == 0 ? sensors.sample() : nil,
            battery: n % 5 == 0 ? battery.sample() : nil,
            processes: n % 2 == 0 ? procs.sample() : nil,
            volumes: n % 15 == 0 ? disk.volumes() : nil
        )
    }

    func processesNow() -> [ProcessSample] { procs.sample() }
}
