import CoreFoundation
import Foundation
import IOKit

/// Apple Silicon energy and DVFS residency sampled on MonitorStore's serial queue.
final class SoCPowerCollector {
    private static let complexStates = "CPU Complex Performance States"
    private static let coreStates = "CPU Core Performance States"
    private static let gpuStates = "GPU Performance States"
    private static let idleStates: Set<String> = ["IDLE", "OFF", "DOWN", "SLEEP", "INACTIVE"]

    private struct Reading {
        let sample: CFDictionary
        let time: UInt64
    }

    private enum Rail: CaseIterable {
        case cpu, gpu, ane, dram

        init?(channel: String) {
            switch channel {
            case "CPU ENERGY", "CPU": self = .cpu
            case "GPU ENERGY", "GPU": self = .gpu
            case "ANE", "ANE ENERGY": self = .ane
            case "DRAM", "DRAM ENERGY": self = .dram
            default:
                if channel.hasPrefix("ANE") { self = .ane }
                else if channel.hasPrefix("DRAM") { self = .dram }
                else { return nil }
            }
        }

        var preferredChannel: String {
            switch self {
            case .cpu: return "CPU ENERGY"
            case .gpu: return "GPU ENERGY"
            case .ane: return "ANE"
            case .dram: return "DRAM"
            }
        }
    }

    private struct Residency {
        let maximum: Double
        var active = 0.0
        var total = 0.0
        var weighted = 0.0

        var frequency: Double { active > 0 ? weighted / active : 0 }
        var activity: Double { total > 0 ? active / total : 0 }
    }

    private enum Channel {
        case energy(Rail, joules: Double, priority: Int)
        case states(name: String, core: Bool, mhz: [Double], maximum: Double)
        case unused
    }

    private let report: SoCIOReport?
    private let tables: [String: [Double]]
    private var previous: Reading?
    private var channelCache: [SoCIOReport.ChannelID: Channel] = [:]

    init() {
        report = SoCIOReport()
        tables = report == nil ? [:] : Self.frequencyTables()
    }

    func sample() -> SoCPowerSnapshot {
        guard let report, let raw = report.sample() else { return .empty }
        let current = Reading(sample: raw, time: DispatchTime.now().uptimeNanoseconds)
        let prior = previous
        previous = current
        guard let prior, current.time > prior.time,
              let delta = report.delta(from: prior.sample, to: current.sample)
        else { return .empty }

        let seconds = Double(current.time - prior.time) / 1e9
        let oldRows = SoCIOReport.indexedRows(prior.sample)
        let newRows = SoCIOReport.indexedRows(current.sample)
        var power: [Rail: (priority: Int, watts: Double)] = [:]
        var complexes: [String: Residency] = [:]
        var cores: [String: Residency] = [:]
        for row in SoCIOReport.rows(delta) {
            guard let id = SoCIOReport.ChannelID(row),
                  let oldRow = oldRows[id], let newRow = newRows[id] else { continue }
            let channel = channelCache[id] ?? describe(row, using: report)
            channelCache[id] = channel

            switch channel {
            case let .energy(rail, joules, priority):
                let value = report.energy(newRow) >= report.energy(oldRow) ? max(0, report.energy(row)) : 0
                let watts = Double(value) * joules / seconds
                if let existing = power[rail] {
                    if priority == existing.priority {
                        power[rail] = (priority, existing.watts + watts)
                    } else if priority > existing.priority {
                        power[rail] = (priority, watts)
                    }
                } else {
                    power[rail] = (priority, watts)
                }
            case let .states(name, core, mhz, maximum):
                guard report.stateCount(row) == Int32(mhz.count),
                      report.stateCount(oldRow) == Int32(mhz.count),
                      report.stateCount(newRow) == Int32(mhz.count) else { continue }
                var value = Residency(maximum: maximum)
                for (index, frequency) in mhz.enumerated() {
                    let state = Int32(index)
                    guard report.residency(newRow, state) >= report.residency(oldRow, state) else { continue }
                    let ticks = Double(max(0, report.residency(row, state)))
                    value.total += ticks
                    if frequency > 0 {
                        value.active += ticks
                        value.weighted += ticks * frequency
                    }
                }
                if core {
                    var combined = cores[name] ?? Residency(maximum: maximum)
                    combined.total += value.total
                    combined.active += value.active
                    combined.weighted += value.weighted
                    cores[name] = combined
                } else {
                    complexes[name] = value
                }
            case .unused:
                break
            }
        }

        let clusters = complexes.merging(cores) { complex, _ in complex }
            .map { name, value in
                ClusterActivity(name: name, frequencyMHz: value.frequency,
                                maxFrequencyMHz: value.maximum, activeResidency: value.activity)
            }
            .sorted { lhs, rhs in
                if lhs.name == "GPU" { return false }
                if rhs.name == "GPU" { return true }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        let watts = Rail.allCases.compactMap { power[$0]?.watts }
        return SoCPowerSnapshot(cpuW: power[.cpu]?.watts, gpuW: power[.gpu]?.watts,
                                aneW: power[.ane]?.watts, dramW: power[.dram]?.watts,
                                packageW: watts.isEmpty ? nil : watts.reduce(0, +), clusters: clusters)
    }

    private func describe(_ row: CFDictionary, using report: SoCIOReport) -> Channel {
        guard let rawName = report.name(row)?.uppercased() else { return .unused }
        let group = report.group(row)
        if group == "Energy Model" {
            guard let rail = Rail(channel: rawName), let unit = report.unit(row)?.lowercased() else {
                return .unused
            }
            let joules: Double
            switch unit {
            case "mj": joules = 1e-3
            case "uj", "µj", "μj": joules = 1e-6
            case "nj": joules = 1e-9
            default: return .unused
            }
            let priority = rawName == rail.preferredChannel ? 2 : (rawName == "ANE ENERGY" || rawName == "DRAM ENERGY" ? 1 : 0)
            return .energy(rail, joules: joules, priority: priority)
        }

        let subgroup = report.subgroup(row)
        let core = subgroup == Self.coreStates
        let name: String
        let table: String
        if group == "GPU Stats", subgroup == Self.gpuStates, ["GPU", "GPUPH"].contains(rawName) {
            name = "GPU"
            table = "voltage-states9"
        } else if group == "CPU Stats", core || subgroup == Self.complexStates,
                  let cluster = Self.cpuCluster(rawName, core: core) {
            name = cluster.name
            table = cluster.table
        } else {
            return .unused
        }

        guard let frequencies = tables[table], let maximum = frequencies.max() else { return .unused }
        let count = report.stateCount(row)
        guard count > 0, count <= 256 else { return .unused }
        var activeIndex = 0
        var mapped: [Double] = []
        for index in 0..<count {
            guard let state = report.stateName(row, index)?.uppercased() else { return .unused }
            if Self.idleStates.contains(state) {
                mapped.append(0)
            } else {
                // The M2 GPU reports 15 P-states against an 8-entry DVFS table; the states past
                // the table are not used in practice, so they map to the highest frequency.
                guard name == "GPU" || frequencies.indices.contains(activeIndex) else { return .unused }
                mapped.append(frequencies[min(activeIndex, frequencies.count - 1)])
                activeIndex += 1
            }
        }
        guard activeIndex == frequencies.count || (name == "GPU" && activeIndex > frequencies.count) else { return .unused }
        return .states(name: name, core: core, mhz: mapped, maximum: maximum)
    }

    private static func cpuCluster(_ channel: String, core: Bool) -> (name: String, table: String)? {
        // On multi-cluster systems, core channels can have names such as PCPU1_CPU2.
        let parts = channel.components(separatedBy: "_CPU")
        guard let cluster = parts.first,
              cluster.hasPrefix("ECPU") || cluster.hasPrefix("PCPU") else { return nil }
        let suffix = cluster.dropFirst(4)
        guard suffix.isEmpty || Int(suffix) != nil else { return nil }
        let tier = String(cluster.prefix(1))
        let number = core && parts.count == 1 ? 0 : (Int(suffix) ?? 0)
        let name = number == 0 ? "\(tier)-Cluster" : "\(tier)\(number)-Cluster"
        return (name, tier == "E" ? "voltage-states1-sram" : "voltage-states5-sram")
    }

    private static func frequencyTables() -> [String: [Double]] {
        guard let match = IOServiceNameMatching("pmgr") else { return [:] }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard service != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(service) }
        guard IOObjectConformsTo(service, "AppleARMIODevice") != 0 else { return [:] }

        var tables: [String: [Double]] = [:]
        for key in ["voltage-states1-sram", "voltage-states5-sram", "voltage-states9"] {
            guard let property = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0),
                  let data = property.takeRetainedValue() as? Data,
                  !data.isEmpty, data.count.isMultiple(of: 8) else { continue }
            // Each record stores a little-endian UInt32 frequency in Hz followed by voltage.
            tables[key] = data.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: 8).compactMap { offset in
                    let hz = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    return hz > 0 ? Double(hz) / 1e6 : nil
                }
            }
        }
        return tables
    }
}
