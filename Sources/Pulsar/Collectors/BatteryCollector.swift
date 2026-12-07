import Foundation
import IOKit
import IOKit.ps

// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class BatteryCollector {
    private let smartBattery: io_service_t

    init() {
        smartBattery = IOServiceGetMatchingService(kIOMainPortDefault,
                                                   IOServiceMatching("AppleSmartBattery"))
    }

    deinit {
        if smartBattery != 0 { IOObjectRelease(smartBattery) }
    }

    func sample() -> BatterySnapshot {
        autoreleasepool {
            guard let source = Self.internalBattery() else { return .none }

            var snapshot = BatterySnapshot.none
            snapshot.isPresent = true
            snapshot.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

            let current = (source[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue ?? 0
            let maximum = (source[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue ?? 0
            snapshot.level = maximum > 0 ? max(0, min(1, current / maximum)) : 0
            snapshot.isCharging = (source[kIOPSIsChargingKey] as? NSNumber)?.boolValue ?? false
            snapshot.isPluggedIn = source[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            snapshot.isFullyCharged = (source[kIOPSIsChargedKey] as? NSNumber)?.boolValue
                ?? (number("FullyCharged")?.boolValue ?? false)

            // -1 means "still calculating"; 0 means "not applicable".
            func minutes(_ key: String) -> Int? {
                guard let value = (source[key] as? NSNumber)?.intValue, value > 0 else { return nil }
                return value
            }
            if !snapshot.isPluggedIn { snapshot.timeToEmptyMinutes = minutes(kIOPSTimeToEmptyKey) }
            if snapshot.isCharging { snapshot.timeToFullMinutes = minutes(kIOPSTimeToFullChargeKey) }
            readSmartBattery(into: &snapshot)
            snapshot.condition = Self.condition(source, health: snapshot.health,
                                                failure: number("PermanentFailureStatus")?.intValue ?? 0)
            return snapshot
        }
    }

    private func readSmartBattery(into snapshot: inout BatterySnapshot) {
        snapshot.cycleCount = number("CycleCount")?.intValue
        snapshot.designCapacitymAh = positive("DesignCapacity")
        // On Apple Silicon "MaxCapacity"/"CurrentCapacity" are percentages; Intel Macs
        // lack the raw keys and report mAh there.
        snapshot.maxCapacitymAh = positive("AppleRawMaxCapacity")
            ?? positive("NominalChargeCapacity")
            ?? positive("MaxCapacity").flatMap { $0 > 100 ? $0 : nil }
        snapshot.currentCapacitymAh = number("AppleRawCurrentCapacity")?.intValue
            ?? (positive("MaxCapacity").map { $0 > 100 } == true ? number("CurrentCapacity")?.intValue : nil)
        if let design = snapshot.designCapacitymAh, let full = snapshot.maxCapacitymAh {
            snapshot.health = max(0, min(1, Double(full) / Double(design)))
        }
        snapshot.temperatureC = positive("Temperature").map { Double($0) / 100 }
        snapshot.voltageV = positive("Voltage").map { Double($0) / 1000 }
        if let raw = number("InstantAmperage") ?? number("Amperage") {
            snapshot.amperagemA = Double(Self.signed(raw))
        }
        if let volts = snapshot.voltageV, let milliamps = snapshot.amperagemA {
            snapshot.powerW = volts * milliamps / 1000
        }
        if snapshot.isPluggedIn, smartBattery != 0,
           let adapter = IORegistryHelper.property(smartBattery, "AdapterDetails") as? [String: Any] {
            snapshot.adapterWatts = (adapter["Watts"] as? NSNumber).map(\.intValue).flatMap { $0 > 0 ? $0 : nil }
            let name = (adapter["Name"] as? String) ?? (adapter["Description"] as? String)
            snapshot.adapterName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func number(_ key: String) -> NSNumber? {
        guard smartBattery != 0 else { return nil }
        return IORegistryHelper.property(smartBattery, key) as? NSNumber
    }

    private func positive(_ key: String) -> Int? {
        guard let value = number(key)?.intValue, value > 0 else { return nil }
        return value
    }

    /// Negative currents can arrive as their unsigned 64-bit (or 32-bit) bit pattern.
    private static func signed(_ number: NSNumber) -> Int64 {
        let value = number.int64Value
        if value > Int64(Int32.max), value <= Int64(UInt32.max) { return value - (1 << 32) }
        return value
    }

    private static func internalBattery() -> [String: Any]? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for item in list {
            guard let description = IOPSGetPowerSourceDescription(info, item)?
                .takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  (description[kIOPSIsPresentKey] as? NSNumber)?.boolValue ?? true
            else { continue }
            return description
        }
        return nil
    }

    /// IOPS "BatteryHealth" on Apple Silicon can read "Check Battery" while System Settings
    /// shows "Normal", so the label follows Apple's published rule instead: service is
    /// recommended below 80 % of design capacity or when the gauge reports a failure.
    private static func condition(_ source: [String: Any], health: Double?, failure: Int) -> String? {
        if failure != 0 { return "建议维修" }
        if let problem = source["BatteryHealthCondition"] as? String, !problem.isEmpty { return "建议维修" }
        if let health { return health < 0.8 ? "建议维修" : "正常" }
        switch source["BatteryHealth"] as? String {
        case "Good": return "正常"
        case "Fair", "Poor": return "建议维修"
        case let other: return other
        }
    }
}
