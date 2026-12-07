import Foundation

// MARK: - Shared data contracts
//
// Every collector returns one of these value types. The UI and the store depend
// only on this file, so changing a field here is an interface change: update the
// collector that fills it and every view that reads it.
//
// Conventions:
// - Ratios are 0...1 (Double). Percentages are never stored as 0...100.
// - Byte counts are UInt64; rates are bytes per second (Double).
// - Optional means "not available on this machine / could not be read".

// MARK: System

struct SystemInfo: Sendable {
    var modelName: String            // "MacBook Air"
    var modelIdentifier: String      // "Mac14,2"
    var chipName: String             // "Apple M2"
    var architecture: String         // "arm64"
    var performanceCores: Int        // 0 when unknown (Intel)
    var efficiencyCores: Int
    var physicalCores: Int
    var logicalCores: Int
    var gpuCores: Int?
    var physicalMemory: UInt64
    var osVersion: String            // "macOS 15.1.1"
    var osBuild: String              // "24B91"
    var kernelVersion: String        // "Darwin 24.1.0"
    var hostName: String
    var bootDate: Date
    var uptime: TimeInterval { Date().timeIntervalSince(bootDate) }

    static let empty = SystemInfo(
        modelName: "Mac", modelIdentifier: "", chipName: "", architecture: "",
        performanceCores: 0, efficiencyCores: 0, physicalCores: 0, logicalCores: 0,
        gpuCores: nil, physicalMemory: 0, osVersion: "", osBuild: "",
        kernelVersion: "", hostName: "", bootDate: Date()
    )
}

// MARK: CPU

enum CoreKind: String, Sendable {
    case performance, efficiency, unknown
}

struct CPUCoreLoad: Identifiable, Sendable {
    var id: Int                      // logical CPU index
    var kind: CoreKind
    var user: Double                 // 0...1
    var system: Double
    var nice: Double
    var idle: Double
    var total: Double { min(1, user + system + nice) }
}

struct LoadAverage: Sendable {
    var one: Double
    var five: Double
    var fifteen: Double
}

struct CPUSnapshot: Sendable {
    var user: Double                 // 0...1 across all cores
    var system: Double
    var nice: Double
    var idle: Double
    var cores: [CPUCoreLoad]
    var loadAverage: LoadAverage
    var processCount: Int
    var threadCount: Int
    var contextSwitchesPerSec: Double?
    var interruptsPerSec: Double?
    var total: Double { min(1, user + system + nice) }

    static let empty = CPUSnapshot(
        user: 0, system: 0, nice: 0, idle: 1, cores: [],
        loadAverage: LoadAverage(one: 0, five: 0, fifteen: 0),
        processCount: 0, threadCount: 0, contextSwitchesPerSec: nil, interruptsPerSec: nil
    )
}

// MARK: Memory

enum MemoryPressure: String, Sendable {
    case normal, warning, critical
}

struct MemorySnapshot: Sendable {
    var total: UInt64
    var used: UInt64                 // app + wired + compressed (Activity Monitor definition)
    var free: UInt64
    var appMemory: UInt64
    var wired: UInt64
    var compressed: UInt64           // bytes occupied by the compressor
    var cachedFiles: UInt64          // file-backed + purgeable
    var active: UInt64
    var inactive: UInt64
    var purgeable: UInt64
    var swapTotal: UInt64
    var swapUsed: UInt64
    var pressure: MemoryPressure
    var pressureLevel: Double        // 0...1, system memory pressure estimate
    var pageInsPerSec: Double
    var pageOutsPerSec: Double
    var swapInsPerSec: Double
    var swapOutsPerSec: Double
    var compressionsPerSec: Double
    var decompressionsPerSec: Double
    var usedRatio: Double { total == 0 ? 0 : Double(used) / Double(total) }

    static let empty = MemorySnapshot(
        total: 0, used: 0, free: 0, appMemory: 0, wired: 0, compressed: 0, cachedFiles: 0,
        active: 0, inactive: 0, purgeable: 0, swapTotal: 0, swapUsed: 0,
        pressure: .normal, pressureLevel: 0, pageInsPerSec: 0, pageOutsPerSec: 0,
        swapInsPerSec: 0, swapOutsPerSec: 0, compressionsPerSec: 0, decompressionsPerSec: 0
    )
}

// MARK: GPU

struct GPUSnapshot: Identifiable, Sendable {
    var id: String                   // registry entry id or name
    var name: String                 // "Apple M2" / "AMD Radeon Pro 5500M"
    var coreCount: Int?
    var deviceUtilization: Double?   // 0...1
    var rendererUtilization: Double?
    var tilerUtilization: Double?
    var memoryUsed: UInt64?          // "In use system memory"
    var memoryAllocated: UInt64?     // "Alloc system memory"
    var vramTotal: UInt64?           // discrete GPUs only
}

// MARK: Disk

struct VolumeInfo: Identifiable, Sendable {
    var id: String                   // mount point
    var name: String
    var mountPoint: String
    var fileSystem: String           // "apfs"
    var total: UInt64
    var available: UInt64            // includes purgeable ("important usage")
    var free: UInt64                 // strictly free
    var isInternal: Bool
    var isRemovable: Bool
    var isRoot: Bool
    var used: UInt64 { total > available ? total - available : 0 }
    var usedRatio: Double { total == 0 ? 0 : Double(used) / Double(total) }
}

struct DiskIOSnapshot: Sendable {
    var readBytesPerSec: Double
    var writeBytesPerSec: Double
    var readOpsPerSec: Double
    var writeOpsPerSec: Double
    var totalBytesRead: UInt64       // since boot
    var totalBytesWritten: UInt64

    static let empty = DiskIOSnapshot(readBytesPerSec: 0, writeBytesPerSec: 0, readOpsPerSec: 0,
                                      writeOpsPerSec: 0, totalBytesRead: 0, totalBytesWritten: 0)
}

// MARK: Network

struct NetworkInterfaceStats: Identifiable, Sendable {
    var id: String { name }
    var name: String                 // "en0"
    var displayName: String          // "Wi-Fi" / "Ethernet" / "Thunderbolt Bridge"
    var macAddress: String?
    var ipv4: [String]
    var ipv6: [String]
    var isUp: Bool
    var isPrimary: Bool
    var rxBytesPerSec: Double
    var txBytesPerSec: Double
    var rxPacketsPerSec: Double
    var txPacketsPerSec: Double
    var rxTotal: UInt64              // since boot / interface up
    var txTotal: UInt64
    var errorsIn: UInt64
    var errorsOut: UInt64
}

struct WiFiInfo: Sendable {
    var interfaceName: String
    var ssid: String?                // nil without Location permission
    var rssi: Int                    // dBm
    var noise: Int                   // dBm
    var transmitRateMbps: Double
    var channel: Int?
    var band: String?                // "2.4 GHz" / "5 GHz" / "6 GHz"
    var channelWidthMHz: Int?
    var phyMode: String?             // "802.11ax"
    var security: String?
}

struct NetworkSnapshot: Sendable {
    var interfaces: [NetworkInterfaceStats]   // only interfaces that are up or have traffic
    var totalRxPerSec: Double
    var totalTxPerSec: Double
    var totalRx: UInt64
    var totalTx: UInt64
    var wifi: WiFiInfo?
    var activeConnections: Int?       // established TCP connections, if cheap to read

    static let empty = NetworkSnapshot(interfaces: [], totalRxPerSec: 0, totalTxPerSec: 0,
                                       totalRx: 0, totalTx: 0, wifi: nil, activeConnections: nil)
}

// MARK: Battery / power source

struct BatterySnapshot: Sendable {
    var isPresent: Bool
    var level: Double                // 0...1
    var isCharging: Bool
    var isPluggedIn: Bool
    var isFullyCharged: Bool
    var timeToEmptyMinutes: Int?
    var timeToFullMinutes: Int?
    var cycleCount: Int?
    var designCapacitymAh: Int?
    var maxCapacitymAh: Int?         // full charge capacity now
    var currentCapacitymAh: Int?
    var health: Double?              // maxCapacity / designCapacity, 0...1
    var condition: String?           // "Normal" / "Service Recommended"
    var temperatureC: Double?
    var voltageV: Double?
    var amperagemA: Double?          // negative when discharging
    var powerW: Double?              // |voltage * amperage|, signed like amperage
    var adapterWatts: Int?
    var adapterName: String?
    var lowPowerMode: Bool

    static let none = BatterySnapshot(
        isPresent: false, level: 0, isCharging: false, isPluggedIn: true, isFullyCharged: false,
        timeToEmptyMinutes: nil, timeToFullMinutes: nil, cycleCount: nil, designCapacitymAh: nil,
        maxCapacitymAh: nil, currentCapacitymAh: nil, health: nil, condition: nil,
        temperatureC: nil, voltageV: nil, amperagemA: nil, powerW: nil, adapterWatts: nil,
        adapterName: nil, lowPowerMode: false
    )
}

// MARK: Sensors (SMC / HID)

enum SensorGroup: String, CaseIterable, Sendable {
    case cpu = "CPU"
    case gpu = "GPU"
    case memory = "Memory"
    case storage = "Storage"
    case battery = "Battery"
    case system = "System"
    case other = "Other"
}

enum SensorUnit: String, Sendable {
    case celsius = "°C"
    case watts = "W"
    case volts = "V"
    case amps = "A"
    case rpm = "RPM"
}

struct SensorReading: Identifiable, Sendable {
    var id: String                   // SMC key ("Tp01") or HID product name; stable across samples
    var name: String                 // human label, e.g. "CPU Performance Core 1"
    var group: SensorGroup
    var unit: SensorUnit
    var value: Double
}

struct FanReading: Identifiable, Sendable {
    var id: Int
    var name: String
    var currentRPM: Double
    var minRPM: Double
    var maxRPM: Double
    var targetRPM: Double?
    var ratio: Double { maxRPM > minRPM ? max(0, min(1, (currentRPM - minRPM) / (maxRPM - minRPM))) : 0 }
}

struct SensorSnapshot: Sendable {
    var temperatures: [SensorReading]
    var fans: [FanReading]
    var power: [SensorReading]       // watts / volts / amps rails from SMC
    var cpuTemperature: Double?      // representative (average of CPU die sensors)
    var gpuTemperature: Double?
    var systemPowerW: Double?        // total system power (SMC PSTR) if available

    static let empty = SensorSnapshot(temperatures: [], fans: [], power: [],
                                      cpuTemperature: nil, gpuTemperature: nil, systemPowerW: nil)
}

// MARK: SoC power & frequency (IOReport, Apple Silicon)

struct ClusterActivity: Identifiable, Sendable {
    var id: String { name }
    var name: String                 // "E-Cluster", "P-Cluster", "P1-Cluster", "GPU"
    var frequencyMHz: Double         // residency-weighted average frequency
    var maxFrequencyMHz: Double
    var activeResidency: Double      // 0...1, share of time not idle
}

struct SoCPowerSnapshot: Sendable {
    var cpuW: Double?
    var gpuW: Double?
    var aneW: Double?                // Neural Engine
    var dramW: Double?
    var packageW: Double?            // sum of the above that exist
    var clusters: [ClusterActivity]

    static let empty = SoCPowerSnapshot(cpuW: nil, gpuW: nil, aneW: nil, dramW: nil,
                                        packageW: nil, clusters: [])
}

// MARK: Processes

struct ProcessSample: Identifiable, Sendable {
    var id: Int32 { pid }
    var pid: Int32
    var ppid: Int32
    var name: String
    var path: String?
    var user: String
    var uid: UInt32
    var cpu: Double                  // 0...N (1.0 = one full core), like Activity Monitor %CPU/100
    var memory: UInt64               // physical footprint (Activity Monitor "Memory")
    var residentMemory: UInt64
    var threads: Int
    var nice: Int32
    var isSuspended: Bool            // SSTOP
    var isBackgrounded: Bool         // PRIO_DARWIN_BG (throttled to E-cores, low I/O)
    var diskReadPerSec: Double
    var diskWritePerSec: Double
    var startTime: Date?
}

// MARK: Process management

enum ProcessAction: Sendable {
    case terminate                   // SIGTERM (or NSRunningApplication.terminate for apps)
    case forceKill                   // SIGKILL
    case suspend                     // SIGSTOP
    case resume                      // SIGCONT
    case background(Bool)            // PRIO_DARWIN_BG on/off: confine to efficiency cores + low I/O
    case setNice(Int32)              // -20...20; lowering nice below current needs admin
}

struct ProcessActionError: Error, LocalizedError, Sendable {
    var message: String
    var needsPrivileges: Bool
    var errorDescription: String? { message }
}

// MARK: Cache cleaning

enum CleanRisk: Int, Comparable, Sendable {
    case safe = 0                    // regenerated automatically, no user data
    case moderate = 1                // costs a rebuild / re-download (DerivedData, package caches)
    case caution = 2                 // user-visible (Trash, old downloads in temp)
    static func < (a: CleanRisk, b: CleanRisk) -> Bool { a.rawValue < b.rawValue }
}

struct CleanItem: Identifiable, Hashable, Sendable {
    var id: String { url.path }
    var url: URL
    var name: String                 // display name, e.g. "com.google.Chrome"
    var size: UInt64                 // allocated bytes
    var modified: Date?
}

struct CleanCategory: Identifiable, Sendable {
    var id: String                   // stable key, e.g. "app-caches"
    var name: String                 // "Application Caches"
    var detail: String               // one-line explanation
    var symbol: String               // SF Symbol name
    var risk: CleanRisk
    var items: [CleanItem]           // sorted by size, descending
    var accessDenied: Bool           // some locations could not be read (needs Full Disk Access)
    var totalSize: UInt64 { items.reduce(0) { $0 + $1.size } }
}

struct CleanFailure: Identifiable, Sendable {
    var id: String { path }
    var path: String
    var reason: String
}

struct CleanReport: Sendable {
    var freedBytes: UInt64
    var removedCount: Int
    var failures: [CleanFailure]
}
