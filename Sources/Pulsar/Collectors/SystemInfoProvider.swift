import Foundation
import Darwin
import IOKit

// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
enum SystemInfoProvider {
    /// Static facts about this Mac. Called once at launch.
    static func load() -> SystemInfo {
        let identifier = CoreSysctl.string("hw.model") ?? ""
        let arch = architecture()
        let chip = CoreSysctl.string("machdep.cpu.brand_string") ?? (arch == "arm64" ? "Apple Silicon" : "")

        let logical = CoreSysctl.int("hw.logicalcpu") ?? ProcessInfo.processInfo.processorCount
        let physical = CoreSysctl.int("hw.physicalcpu") ?? logical
        var pCores = 0, eCores = 0
        if (CoreSysctl.int("hw.nperflevels") ?? 0) >= 2 {
            pCores = CoreSysctl.int("hw.perflevel0.physicalcpu") ?? 0
            eCores = CoreSysctl.int("hw.perflevel1.physicalcpu") ?? 0
        }

        let memory = CoreSysctl.int64("hw.memsize").map { UInt64(max(0, $0)) }
            ?? ProcessInfo.processInfo.physicalMemory

        let v = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
        let kernel = [CoreSysctl.string("kern.ostype"), CoreSysctl.string("kern.osrelease")]
            .compactMap { $0 }.joined(separator: " ")

        return SystemInfo(
            modelName: modelName(identifier: identifier),
            modelIdentifier: identifier,
            chipName: chip,
            architecture: arch,
            performanceCores: pCores,
            efficiencyCores: eCores,
            physicalCores: physical,
            logicalCores: logical,
            gpuCores: gpuCoreCount(),
            physicalMemory: memory,
            osVersion: osVersion,
            osBuild: CoreSysctl.string("kern.osversion") ?? "",
            kernelVersion: kernel,
            hostName: hostName(),
            bootDate: bootDate()
        )
    }

    // MARK: - Helpers

    private static func architecture() -> String {
        var u = utsname()
        guard uname(&u) == 0 else { return "" }
        let m = coreFixedString(u.machine)
        // A Rosetta-translated process reports x86_64; report the real hardware.
        if m == "x86_64", CoreSysctl.int("sysctl.proc_translated") == 1 { return "arm64" }
        return m
    }

    private static func bootDate() -> Date {
        if let tv = CoreSysctl.value("kern.boottime", as: timeval.self, initial: timeval()), tv.tv_sec > 0 {
            return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
        }
        return Date().addingTimeInterval(-ProcessInfo.processInfo.systemUptime)
    }

    private static func hostName() -> String {
        var buf = [CChar](repeating: 0, count: 256)
        if gethostname(&buf, buf.count) == 0 {
            let s = String(cString: buf)
            if !s.isEmpty { return s }
        }
        return ProcessInfo.processInfo.hostName
    }

    /// Marketing name. Apple Silicon exposes "MacBook Air (M2, 2022)" in IODeviceTree:/product;
    /// strip the parenthesised suffix. Falls back to a family lookup from the identifier.
    private static func modelName(identifier: String) -> String {
        if let product = registryString(path: "IODeviceTree:/product", key: "product-name") {
            let base = product.split(separator: "(").first.map { String($0) } ?? product
            let trimmed = base.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return trimmed }
        }
        if let known = knownModels[identifier] { return known }
        let families: [(String, String)] = [
            ("MacBookAir", "MacBook Air"), ("MacBookPro", "MacBook Pro"), ("MacBook", "MacBook"),
            ("Macmini", "Mac mini"), ("MacPro", "Mac Pro"), ("iMacPro", "iMac Pro"), ("iMac", "iMac"),
            ("VirtualMac", "Virtual Mac"),
        ]
        for (prefix, name) in families where identifier.hasPrefix(prefix) { return name }
        return "Mac"
    }

    /// Apple Silicon identifiers use the generic "MacNN,N" form, so the family must be looked up.
    private static let knownModels: [String: String] = [
        "MacBookAir10,1": "MacBook Air", "MacBookPro17,1": "MacBook Pro", "Macmini9,1": "Mac mini",
        "iMac21,1": "iMac", "iMac21,2": "iMac",
        "MacBookPro18,1": "MacBook Pro", "MacBookPro18,2": "MacBook Pro",
        "MacBookPro18,3": "MacBook Pro", "MacBookPro18,4": "MacBook Pro",
        "Mac13,1": "Mac Studio", "Mac13,2": "Mac Studio",
        "Mac14,2": "MacBook Air", "Mac14,15": "MacBook Air", "Mac14,7": "MacBook Pro",
        "Mac14,3": "Mac mini", "Mac14,12": "Mac mini",
        "Mac14,5": "MacBook Pro", "Mac14,6": "MacBook Pro", "Mac14,9": "MacBook Pro", "Mac14,10": "MacBook Pro",
        "Mac14,13": "Mac Studio", "Mac14,14": "Mac Studio", "Mac14,8": "Mac Pro",
        "Mac15,3": "MacBook Pro", "Mac15,4": "iMac", "Mac15,5": "iMac",
        "Mac15,6": "MacBook Pro", "Mac15,7": "MacBook Pro", "Mac15,8": "MacBook Pro",
        "Mac15,9": "MacBook Pro", "Mac15,10": "MacBook Pro", "Mac15,11": "MacBook Pro",
        "Mac15,12": "MacBook Air", "Mac15,13": "MacBook Air", "Mac15,14": "Mac Studio",
        "Mac16,1": "MacBook Pro", "Mac16,5": "MacBook Pro", "Mac16,6": "MacBook Pro",
        "Mac16,7": "MacBook Pro", "Mac16,8": "MacBook Pro", "Mac16,2": "iMac", "Mac16,3": "iMac",
        "Mac16,10": "Mac mini", "Mac16,11": "Mac mini", "Mac16,12": "MacBook Air", "Mac16,13": "MacBook Air",
        "Mac16,9": "Mac Studio", "Mac15,16": "Mac Studio",
    ]

    private static func registryString(path: String, key: String) -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        guard let cf = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() else { return nil }
        if let s = cf as? String { return s }
        if let d = cf as? Data {
            let bytes = d.prefix { $0 != 0 }
            let s = String(decoding: bytes, as: UTF8.self)
            return s.isEmpty ? nil : s
        }
        return nil
    }

    /// `gpu-core-count` on the AGXAccelerator service (Apple Silicon only).
    private static func gpuCoreCount() -> Int? {
        guard let matching = IOServiceMatching("AGXAccelerator") else { return nil }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var result: Int?
        while case let service = IOIteratorNext(iter), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            if result == nil,
               let cf = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue(),
               let n = (cf as? NSNumber)?.intValue, n > 0 {
                result = n
            }
        }
        return result
    }
}
