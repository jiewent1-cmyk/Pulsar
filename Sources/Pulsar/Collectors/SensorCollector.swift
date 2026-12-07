import Foundation
import IOKit
import PulsarC

/// Owned by the monitor's serial sampling queue.
final class SensorCollector {
    private let connection: io_connect_t
    private let hid: OpaquePointer?
    private var smcSensors: [SMCSensor] = []
    private var hidSensors: [HIDSensor] = []
    private var fanKeys: [FanKeys] = []

    init() {
        connection = PulsarSMCOpen()
        #if arch(arm64)
        hid = PulsarHIDOpen()
        #else
        hid = nil
        #endif
        discoverSMC()
        discoverHID()
    }

    deinit {
        if connection != IO_OBJECT_NULL { IOServiceClose(connection) }
        PulsarHIDClose(hid)
    }

    /// Temperatures, fans and power rails (SMC + IOHID). Safe to call every 1-2 s.
    func sample() -> SensorSnapshot {
        var snapshot = SensorSnapshot.empty
        var smcCoverage: Set<TemperatureFamily> = []

        for sensor in smcSensors {
            guard let value = read(sensor.key),
                  sensor.accepts(value) else { continue }
            var reading = sensor.reading
            reading.value = value
            if reading.unit == .celsius {
                snapshot.temperatures.append(reading)
                if let family = sensor.family { smcCoverage.insert(family) }
            } else {
                snapshot.power.append(reading)
                if reading.id == "PSTR" { snapshot.systemPowerW = value }
            }
        }

        if let hid {
            for sensor in hidSensors {
                // The APIs expose different identifiers for overlapping temperature families.
                if let family = sensor.family, smcCoverage.contains(family) { continue }
                var value = 0.0
                guard PulsarHIDRead(hid, sensor.index, &value), validTemperature(value) else { continue }
                var reading = sensor.reading
                reading.value = value
                snapshot.temperatures.append(reading)
            }
        }

        snapshot.cpuTemperature = dieAverage(snapshot.temperatures, group: .cpu)
        snapshot.gpuTemperature = dieAverage(snapshot.temperatures, group: .gpu)
        snapshot.fans = fanKeys.compactMap { fan in
            guard let current = readRPM(fan.actual) else { return nil }
            return FanReading(id: fan.index, name: fan.name, currentRPM: current,
                              minRPM: readRPM(fan.minimum) ?? 0, maxRPM: readRPM(fan.maximum) ?? 0,
                              targetRPM: readRPM(fan.target))
        }
        return snapshot
    }

    private func discoverSMC() {
        guard connection != IO_OBJECT_NULL else { return }

        var keys: Set<UInt32> = []
        if let count = read(keyInfo(fourCC("#KEY"))), (1...65_536).contains(count) {
            for index in 0..<UInt32(count) {
                var key: UInt32 = 0
                if PulsarSMCKeyAtIndex(connection, index, &key) { keys.insert(key) }
            }
        }
        // Some firmware omits explicitly addressable keys from the index.
        keys.formUnion(Self.labels.keys.map(fourCC))

        for code in keys.sorted() {
            guard let name = keyName(code), let first = name.first else { continue }
            let unit: SensorUnit
            switch first {
            case "T": unit = .celsius
            case "P": unit = .watts
            case "V": unit = .volts
            case "I": unit = .amps
            default: continue
            }
            guard let key = keyInfo(code), let value = read(key) else { continue }
            let label = Self.labels[name] ?? Self.temperatureLabel(name)
            let reading = SensorReading(id: name, name: label?.name ?? name,
                                        group: label?.group ?? .other, unit: unit, value: 0)
            let sensor = SMCSensor(key: key, reading: reading, family: label?.family, known: label != nil)
            guard sensor.accepts(value), unit == .celsius || label != nil || value != 0 else { continue }
            smcSensors.append(sensor)
        }

        guard let count = read(keyInfo(fourCC("FNum"))), (1...36).contains(count) else { return }
        for index in 0..<Int(count) {
            let prefix = "F" + String(index, radix: 36, uppercase: true)
            guard let actual = keyInfo(fourCC(prefix + "Ac")) else { continue }
            fanKeys.append(FanKeys(index: index, name: "Fan \(index + 1)", actual: actual,
                                   minimum: keyInfo(fourCC(prefix + "Mn")), maximum: keyInfo(fourCC(prefix + "Mx")),
                                   target: keyInfo(fourCC(prefix + "Tg"))))
        }
    }

    private func discoverHID() {
        guard let hid else { return }
        var names: [String: Int] = [:]
        for index in 0..<PulsarHIDCount(hid) {
            guard let product = PulsarHIDCopyName(hid, index) else { continue }
            let name = product as String
            guard !name.isEmpty else { continue }
            let occurrence = names[name, default: 0] + 1
            names[name] = occurrence
            let label = Self.hidLabel(name)
            let id = occurrence == 1 ? name : "\(name) #\(occurrence)"
            let reading = SensorReading(id: id, name: name, group: label.group, unit: .celsius, value: 0)
            hidSensors.append(HIDSensor(index: index, reading: reading, family: label.family))
        }
    }

    private func keyInfo(_ code: UInt32) -> SMCKey? {
        var info = SMCKeyInfoData_t()
        guard PulsarSMCKeyInfo(connection, code, &info) else { return nil }
        return SMCKey(code: code, info: info)
    }

    private func read(_ key: SMCKey?) -> Double? {
        guard let key else { return nil }
        var value = 0.0
        return PulsarSMCRead(connection, key.code, key.info, &value) && value.isFinite ? value : nil
    }

    private func readRPM(_ key: SMCKey?) -> Double? {
        guard let value = read(key), (0...30_000).contains(value) else { return nil }
        return value
    }

    private func dieAverage(_ readings: [SensorReading], group: SensorGroup) -> Double? {
        var sum = 0.0
        var count = 0
        // Among temperatures, CPU/GPU groups are reserved for die readings.
        for reading in readings where reading.group == group {
            sum += reading.value
            count += 1
        }
        return count == 0 ? nil : sum / Double(count)
    }
}

private struct SMCKey {
    let code: UInt32
    let info: SMCKeyInfoData_t
}

private struct SMCSensor {
    let key: SMCKey
    let reading: SensorReading
    let family: TemperatureFamily?
    let known: Bool

    func accepts(_ value: Double) -> Bool {
        switch reading.unit {
        case .celsius: return known ? validTemperature(value) : (5...110).contains(value)
        case .watts: return abs(value) <= 2_000
        case .volts: return (0...60).contains(value)
        case .amps: return abs(value) <= 200
        case .rpm: return false
        }
    }
}

private struct HIDSensor {
    let index: Int
    let reading: SensorReading
    let family: TemperatureFamily?
}

private struct FanKeys {
    let index: Int
    let name: String
    let actual: SMCKey
    let minimum: SMCKey?
    let maximum: SMCKey?
    let target: SMCKey?
}

private enum TemperatureFamily: Hashable {
    case performance, efficiency, gpu, nand, battery
}

private struct SensorLabel {
    let name: String
    let group: SensorGroup
    let family: TemperatureFamily?

    init(_ name: String, _ group: SensorGroup, _ family: TemperatureFamily? = nil) {
        self.name = name
        self.group = group
        self.family = family
    }
}

private func fourCC(_ name: String) -> UInt32 {
    name.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
}

private func keyName(_ code: UInt32) -> String? {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
    guard bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
    return String(bytes: bytes, encoding: .ascii)
}

private func validTemperature(_ value: Double) -> Bool {
    value > 0 && value <= 130
}

private extension SensorCollector {
    static let labels: [String: SensorLabel] = [
        "TC0D": .init("CPU Die", .cpu),
        "TC0E": .init("CPU Die (PECI)", .cpu),
        "TC0F": .init("CPU Die (PECI Filtered)", .cpu),
        "TC0P": .init("CPU Proximity", .system),
        "TCMz": .init("CPU Die Hotspot", .cpu),
        "TCMb": .init("CPU Die Core Maximum", .cpu),
        "TG0D": .init("GPU Die", .gpu, .gpu),
        "TG0P": .init("GPU Proximity", .system),
        "TRDX": .init("GPU Die Hotspot", .gpu),
        "TB0T": .init("Battery Temperature 1", .battery, .battery),
        "TB1T": .init("Battery Temperature 2", .battery, .battery),
        "TB2T": .init("Battery Temperature 3", .battery, .battery),
        "TW0P": .init("AirPort Proximity", .system),
        "Ts0P": .init("Palm Rest Proximity 1", .system),
        "Ts1P": .init("Palm Rest Proximity 2", .system),
        "TaLP": .init("Ambient Airflow Left", .system),
        "TaRF": .init("Ambient Airflow Right", .system),
        "TA0P": .init("Ambient Air", .system),
        "TM0P": .init("Memory Proximity", .memory),
        "TVm0": .init("Memory Temperature", .memory),
        "T5SP": .init("SSD Controller Proximity", .storage),
        "PSTR": .init("System Total Power", .system),
        "PPBR": .init("Battery Rail Power", .battery),
        "PDTR": .init("DC Input Power", .system),
        "PCPR": .init("CPU Package Power", .cpu),
        "PCPT": .init("CPU Package Total Power", .cpu),
        "PMTR": .init("Memory Total Power", .memory),
        "PDBR": .init("Display Backlight Power", .system),
        "VD0R": .init("DC Input Voltage", .system),
        "VBAT": .init("Battery Voltage", .battery),
        "ID0R": .init("DC Input Current", .system),
        "IDBR": .init("Display Backlight Current", .system)
    ]

    static func temperatureLabel(_ key: String) -> SensorLabel? {
        #if arch(arm64)
        // Stats identifies these four Tp1 sensors as efficiency-die readings on M2.
        switch key {
        case "Tp1h", "Tp1t", "Tp1p", "Tp1l":
            return SensorLabel("CPU Efficiency Die \(key)", .cpu, .efficiency)
        case "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
             "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E":
            return SensorLabel("CPU Performance Die \(key)", .cpu, .performance)
        case "Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A":
            return SensorLabel("GPU Die \(key)", .gpu, .gpu)
        default: break
        }
        switch key.prefix(3) {
        case "Tp0", "Tp1": return SensorLabel("CPU Performance Die \(key)", .cpu, .performance)
        case "Te0": return SensorLabel("CPU Efficiency Die \(key)", .cpu, .efficiency)
        case "Tg0": return SensorLabel("GPU Die \(key)", .gpu, .gpu)
        case "Tm0": return SensorLabel("Memory Temperature \(key)", .memory)
        default: break
        }
        #endif
        if key.hasPrefix("TH0") { return SensorLabel("SSD Temperature \(key)", .storage, .nand) }
        return nil
    }

    static func hidLabel(_ name: String) -> SensorLabel {
        let lower = name.lowercased()
        if lower.hasPrefix("pacc ") { return SensorLabel(name, .cpu, .performance) }
        if lower.hasPrefix("eacc ") { return SensorLabel(name, .cpu, .efficiency) }
        if lower.hasPrefix("gpu ") { return SensorLabel(name, .gpu, .gpu) }
        if lower.hasPrefix("nand ") { return SensorLabel(name, .storage, .nand) }
        if lower.contains("gas gauge") || lower.contains("battery") { return SensorLabel(name, .battery, .battery) }
        if lower.hasPrefix("dram ") { return SensorLabel(name, .memory) }
        if lower.hasPrefix("pmu") { return SensorLabel(name, .system) }
        return SensorLabel(name, .other)
    }
}
