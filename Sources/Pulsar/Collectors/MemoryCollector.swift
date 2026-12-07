import Foundation
import Darwin

// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class MemoryCollector {
    private struct Counters {
        var pageins: UInt64, pageouts: UInt64, swapins: UInt64, swapouts: UInt64
        var compressions: UInt64, decompressions: UInt64
    }

    private let host: host_t = mach_host_self()
    private let pageSize: UInt64
    private let totalMemory: UInt64
    private var previous: Counters?
    private var previousTime: Double = 0

    init() {
        let kps = UInt64(vm_kernel_page_size)
        pageSize = kps > 0 ? kps : UInt64(max(4096, CoreSysctl.int("hw.pagesize") ?? 16384))
        totalMemory = CoreSysctl.int64("hw.memsize").map { UInt64(max(0, $0)) }
            ?? ProcessInfo.processInfo.physicalMemory
    }

    deinit { mach_port_deallocate(mach_task_self_, host) }

    /// Rates are per second since the previous call.
    func sample() -> MemorySnapshot {
        guard let vm = readVMStats() else {
            var s = MemorySnapshot.empty
            s.total = totalMemory
            return s
        }
        let ps = pageSize
        func bytes<T: BinaryInteger>(_ pages: T) -> UInt64 { UInt64(clamping: pages) &* ps }

        let internalPages = UInt64(vm.internal_page_count)
        let purgeable = UInt64(vm.purgeable_count)
        let app = bytes(internalPages > purgeable ? internalPages - purgeable : 0)
        let wired = bytes(vm.wire_count)
        let compressed = bytes(vm.compressor_page_count)
        let cached = bytes(UInt64(vm.external_page_count) + purgeable)
        let freePages = vm.free_count > vm.speculative_count ? vm.free_count - vm.speculative_count : 0
        var used = app &+ wired &+ compressed
        if totalMemory > 0 { used = min(used, totalMemory) }

        // Rates
        let now = CoreMachTime.now()
        let cur = Counters(pageins: vm.pageins, pageouts: vm.pageouts, swapins: vm.swapins,
                           swapouts: vm.swapouts, compressions: vm.compressions,
                           decompressions: vm.decompressions)
        var rates = (pi: 0.0, po: 0.0, si: 0.0, so: 0.0, c: 0.0, d: 0.0)
        if let p = previous, now > previousTime {
            let dt = now - previousTime
            func r(_ a: UInt64, _ b: UInt64) -> Double { Double(coreDelta(a, b)) / dt }
            // Page/swap counters are in pages; report them as pages per second like vm_stat.
            rates = (r(cur.pageins, p.pageins), r(cur.pageouts, p.pageouts),
                     r(cur.swapins, p.swapins), r(cur.swapouts, p.swapouts),
                     r(cur.compressions, p.compressions), r(cur.decompressions, p.decompressions))
        }
        previous = cur
        previousTime = now

        // Swap
        var swapTotal: UInt64 = 0, swapUsed: UInt64 = 0
        if let sw = CoreSysctl.value("vm.swapusage", as: xsw_usage.self, initial: xsw_usage()) {
            swapTotal = sw.xsu_total
            swapUsed = sw.xsu_used
        }

        // Pressure
        let pressure: MemoryPressure
        switch CoreSysctl.int("kern.memorystatus_vm_pressure_level") ?? 1 {
        case 4: pressure = .critical
        case 2: pressure = .warning
        default: pressure = .normal
        }
        var level = 0.0
        if let freePct = CoreSysctl.int("kern.memorystatus_level") {
            level = max(0, min(1, 1 - Double(freePct) / 100))
        }

        return MemorySnapshot(
            total: totalMemory, used: used, free: bytes(freePages),
            appMemory: app, wired: wired, compressed: compressed, cachedFiles: cached,
            active: bytes(vm.active_count), inactive: bytes(vm.inactive_count),
            purgeable: bytes(purgeable),
            swapTotal: swapTotal, swapUsed: swapUsed,
            pressure: pressure, pressureLevel: level,
            pageInsPerSec: rates.pi, pageOutsPerSec: rates.po,
            swapInsPerSec: rates.si, swapOutsPerSec: rates.so,
            compressionsPerSec: rates.c, decompressionsPerSec: rates.d
        )
    }

    private func readVMStats() -> vm_statistics64? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? vm : nil
    }
}
