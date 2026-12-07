import Foundation
import Darwin

// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class CPUCollector {
    private struct Ticks { var user: UInt64; var system: UInt64; var idle: UInt64; var nice: UInt64 }

    private var previous: [Ticks] = []
    private let kinds: [CoreKind]
    private let host: host_t = mach_host_self()
    private var processorSet: processor_set_name_t = 0

    init() {
        // perflevel0 = performance, perflevel1 = efficiency. On Apple Silicon the efficiency
        // cores are the lowest-numbered logical CPUs.
        let logical = CoreSysctl.int("hw.logicalcpu_max") ?? CoreSysctl.int("hw.logicalcpu") ?? 0
        if (CoreSysctl.int("hw.nperflevels") ?? 0) >= 2,
           let eCount = CoreSysctl.int("hw.perflevel1.logicalcpu"),
           let pCount = CoreSysctl.int("hw.perflevel0.logicalcpu"),
           eCount + pCount == logical {
            kinds = (0..<logical).map { $0 < eCount ? .efficiency : .performance }
        } else {
            kinds = Array(repeating: .unknown, count: logical)
        }
        var pset: processor_set_name_t = 0
        if processor_set_default(host, &pset) == KERN_SUCCESS { processorSet = pset }
    }

    deinit {
        if processorSet != 0 { mach_port_deallocate(mach_task_self_, processorSet) }
        mach_port_deallocate(mach_task_self_, host)
    }

    /// Usage since the previous call (first call may return zeros).
    func sample() -> CPUSnapshot {
        let current = readTicks()
        var cores: [CPUCoreLoad] = []
        cores.reserveCapacity(current.count)
        var sum = (user: 0.0, system: 0.0, nice: 0.0, idle: 0.0)

        let havePrev = previous.count == current.count
        for (i, t) in current.enumerated() {
            var u = 0.0, s = 0.0, n = 0.0, idle = 1.0
            if havePrev {
                let p = previous[i]
                let du = Double(coreDelta(t.user, p.user))
                let ds = Double(coreDelta(t.system, p.system))
                let dn = Double(coreDelta(t.nice, p.nice))
                let di = Double(coreDelta(t.idle, p.idle))
                let total = du + ds + dn + di
                if total > 0 {
                    u = du / total; s = ds / total; n = dn / total; idle = di / total
                }
            }
            sum.user += u; sum.system += s; sum.nice += n; sum.idle += idle
            let kind = i < kinds.count ? kinds[i] : .unknown
            cores.append(CPUCoreLoad(id: i, kind: kind, user: u, system: s, nice: n, idle: idle))
        }
        previous = current

        let count = Double(max(1, cores.count))
        var loads = [Double](repeating: 0, count: 3)
        let got = getloadavg(&loads, 3)
        let load = got == 3 ? LoadAverage(one: loads[0], five: loads[1], fifteen: loads[2])
                            : LoadAverage(one: 0, five: 0, fifteen: 0)
        let (procs, threads) = taskAndThreadCounts()

        return CPUSnapshot(
            user: sum.user / count, system: sum.system / count, nice: sum.nice / count,
            idle: cores.isEmpty ? 1 : sum.idle / count,
            cores: cores, loadAverage: load,
            processCount: procs, threadCount: threads,
            // Not exposed to unprivileged processes on macOS (no public counter).
            contextSwitchesPerSec: nil, interruptsPerSec: nil
        )
    }

    // MARK: - Private

    private func readTicks() -> [Ticks] {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard kr == KERN_SUCCESS, let array = info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: array)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        let n = min(Int(cpuCount), Int(infoCount) / stride)
        var out: [Ticks] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let base = i * stride
            // Tick counters are unsigned 32-bit and may wrap; reinterpret the bits.
            func tick(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: array[base + Int(state)])) }
            out.append(Ticks(user: tick(CPU_STATE_USER), system: tick(CPU_STATE_SYSTEM),
                             idle: tick(CPU_STATE_IDLE), nice: tick(CPU_STATE_NICE)))
        }
        return out
    }

    /// Task and thread totals from the default processor set (one cheap Mach call).
    private func taskAndThreadCounts() -> (Int, Int) {
        if processorSet != 0 {
            var info = processor_set_load_info()
            var count = mach_msg_type_number_t(MemoryLayout<processor_set_load_info>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    processor_set_statistics(processorSet, PROCESSOR_SET_LOAD_INFO, $0, &count)
                }
            }
            if kr == KERN_SUCCESS, info.task_count > 0 {
                return (Int(info.task_count), Int(info.thread_count))
            }
        }
        let n = proc_listallpids(nil, 0)
        return (Int(max(0, n)), 0)
    }
}
