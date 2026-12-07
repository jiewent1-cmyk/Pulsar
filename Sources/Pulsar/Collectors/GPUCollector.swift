import Foundation
import IOKit

// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class GPUCollector {
    private struct Device {
        let service: io_service_t
        let id: String
        let name: String
        let coreCount: Int?
        let vramTotal: UInt64?
    }

    private var devices: [Device] = []
    private var lastScan: Double = 0
    private let rescanInterval: Double = 30   // picks up eGPU attach / detach

    init() {
        scan()
    }

    deinit {
        releaseDevices()
    }

    func sample() -> [GPUSnapshot] {
        autoreleasepool {
            if devices.isEmpty || IOClock.now() - lastScan >= rescanInterval { scan() }
            return devices.map(snapshot)
        }
    }

    private func snapshot(_ device: Device) -> GPUSnapshot {
        let stats = IORegistryHelper.property(device.service, "PerformanceStatistics")
            as? [String: Any] ?? [:]
        func ratio(_ key: String) -> Double? {
            (stats[key] as? NSNumber).map { max(0, min(1, $0.doubleValue / 100)) }
        }
        func bytes(_ key: String) -> UInt64? {
            (stats[key] as? NSNumber)?.uint64Value
        }
        return GPUSnapshot(
            id: device.id,
            name: device.name,
            coreCount: device.coreCount,
            deviceUtilization: ratio("Device Utilization %"),
            rendererUtilization: ratio("Renderer Utilization %"),
            tilerUtilization: ratio("Tiler Utilization %"),
            memoryUsed: bytes("In use system memory"),
            memoryAllocated: bytes("Alloc system memory"),
            vramTotal: device.vramTotal
        )
    }

    private func scan() {
        releaseDevices()
        lastScan = IOClock.now()
        devices = IORegistryHelper.services(matching: "IOAccelerator").enumerated().map { index, service in
            let name = Self.string(IORegistryHelper.inheritedProperty(service, "model"))
                ?? Self.chipBrand()
                ?? "GPU \(index)"
            let id = IORegistryHelper.entryID(service).map { String($0, radix: 16) } ?? "\(name)-\(index)"
            let cores = (IORegistryHelper.property(service, "gpu-core-count") as? NSNumber)?.intValue
            return Device(service: service, id: id, name: name, coreCount: cores,
                          vramTotal: Self.vram(service))
        }
    }

    private func releaseDevices() {
        for device in devices { IOObjectRelease(device.service) }
        devices = []
    }

    /// Dedicated VRAM; nil for integrated GPUs (Apple, Intel), which share system memory.
    private static func vram(_ service: io_service_t) -> UInt64? {
        if let vendor = IORegistryHelper.inheritedProperty(service, "vendor-id") as? Data, vendor.count >= 2 {
            let id = UInt16(vendor[vendor.startIndex]) | UInt16(vendor[vendor.startIndex + 1]) << 8
            if id == 0x8086 || id == 0x106b { return nil }
        }
        guard let mb = IORegistryHelper.inheritedProperty(service, "VRAM,totalMB") as? NSNumber,
              mb.uint64Value > 0 else { return nil }
        return mb.uint64Value * 1_048_576
    }

    /// `model` is a string on Apple Silicon and NUL-terminated data on PCI devices.
    private static func string(_ value: Any?) -> String? {
        let raw: String?
        if let s = value as? String {
            raw = s
        } else if let data = value as? Data {
            raw = String(bytes: data.prefix { $0 != 0 }, encoding: .utf8)
        } else {
            raw = nil
        }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func chipBrand() -> String? {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return nil }
        buffer[buffer.count - 1] = 0
        let brand = String(cString: buffer)
        // On Intel this is the CPU's name, which would mislabel a GPU.
        return brand.hasPrefix("Apple") ? brand : nil
    }
}
