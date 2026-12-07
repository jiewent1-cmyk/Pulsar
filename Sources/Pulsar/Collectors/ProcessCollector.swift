import Foundation
import Darwin

// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class ProcessCollector {
    /// Counters from the previous sample, keyed by pid and validated by start time so a
    /// reused pid never produces a spike.
    private struct Previous {
        var start: UInt64
        var cpuTicks: UInt64
        var diskRead: UInt64
        var diskWrite: UInt64
    }

    private struct Identity {
        var start: UInt64
        var name: String
        var path: String?
    }

    private var previous: [Int32: Previous] = [:]
    private var previousTime: Double = 0
    private var identities: [Int32: Identity] = [:]
    private var userNames: [UInt32: String] = [:]
    private var pidBuffer: [Int32] = Array(repeating: 0, count: 2048)
    private var pathBuffer: [CChar] = Array(repeating: 0, count: Int(MAXPATHLEN) * 4)
    private var nameBuffer: [CChar] = Array(repeating: 0, count: 256)

    private static let prioDarwinBG: Int32 = 0x1000
    private static let prioDarwinProcess: Int32 = 4   // PRIO_DARWIN_PROCESS

    init() {}

    /// All processes visible to this user. CPU and disk rates are since the previous call.
    func sample() -> [ProcessSample] {
        let pids = listPIDs()
        let now = CoreMachTime.now()
        let dt = previousTime > 0 && now > previousTime ? now - previousTime : 0
        let tick = CoreMachTime.secondsPerTick

        var nextPrevious: [Int32: Previous] = [:]
        nextPrevious.reserveCapacity(pids.count)
        var nextIdentities: [Int32: Identity] = [:]
        nextIdentities.reserveCapacity(pids.count)
        var out: [ProcessSample] = []
        out.reserveCapacity(pids.count)

        for pid in pids where pid >= 0 {
            var ppid: Int32 = 0, uid: UInt32 = 0, nice: Int32 = 0, status: UInt32 = 0
            var comm = ""
            var startUsec: UInt64 = 0      // µs since 1970 (BSD info) or rusage abstime (identity only)
            var startFromBSD = false
            var threads = 0
            var resident: UInt64 = 0
            var cpuTicks: UInt64 = 0
            var haveCPU = false

            var all = proc_taskallinfo()
            if readInfo(pid, PROC_PIDTASKALLINFO, &all) {
                let b = all.pbsd
                ppid = Int32(bitPattern: b.pbi_ppid); uid = b.pbi_uid; nice = b.pbi_nice; status = b.pbi_status
                comm = coreFixedString(b.pbi_name)
                if comm.isEmpty { comm = coreFixedString(b.pbi_comm) }
                startUsec = UInt64(b.pbi_start_tvsec) &* 1_000_000 &+ UInt64(b.pbi_start_tvusec)
                startFromBSD = true
                threads = Int(all.ptinfo.pti_threadnum)
                resident = all.ptinfo.pti_resident_size
                // Mach absolute time units on Apple Silicon (ns on Intel, where 1 tick = 1 ns).
                cpuTicks = all.ptinfo.pti_total_user &+ all.ptinfo.pti_total_system
                haveCPU = true
            } else {
                // Other users' processes refuse proc_pidinfo task/BSD info; the kern.proc sysctl
                // still exposes identity, nice, state and start time for every pid.
                if let kp = readKinfo(pid) {
                    ppid = kp.kp_eproc.e_ppid; uid = kp.kp_eproc.e_ucred.cr_uid
                    nice = Int32(kp.kp_proc.p_nice)
                    status = UInt32(UInt8(bitPattern: kp.kp_proc.p_stat))
                    comm = coreFixedString(kp.kp_proc.p_comm)
                    let tv = kp.kp_proc.p_un.__p_starttime
                    startUsec = UInt64(max(0, tv.tv_sec)) &* 1_000_000 &+ UInt64(max(0, tv.tv_usec))
                    startFromBSD = startUsec > 0
                } else {
                    var short = proc_bsdshortinfo()
                    guard readInfo(pid, PROC_PIDT_SHORTBSDINFO, &short) else { continue }   // exited
                    ppid = Int32(bitPattern: short.pbsi_ppid); uid = short.pbsi_uid; status = short.pbsi_status
                    comm = coreFixedString(short.pbsi_comm)
                }
            }

            // Footprint and disk I/O (also works for some processes that refuse task info).
            var footprint: UInt64 = 0
            var diskRead: UInt64 = 0, diskWrite: UInt64 = 0
            var haveDisk = false
            var ru = rusage_info_v4()
            let ruOK = withUnsafeMutablePointer(to: &ru) { ptr -> Bool in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) == 0
                }
            }
            if ruOK {
                footprint = ru.ri_phys_footprint
                if resident == 0 { resident = ru.ri_resident_size }
                diskRead = ru.ri_diskio_bytesread
                diskWrite = ru.ri_diskio_byteswritten
                haveDisk = true
                if !haveCPU {
                    cpuTicks = ru.ri_user_time &+ ru.ri_system_time
                    haveCPU = true
                }
                if startUsec == 0 { startUsec = ru.ri_proc_start_abstime }
            }

            // Rates against the previous sample of the same process instance.
            var cpu = 0.0, readRate = 0.0, writeRate = 0.0
            if let p = previous[pid], p.start == startUsec, dt > 0 {
                if haveCPU { cpu = Double(coreDelta(cpuTicks, p.cpuTicks)) * tick / dt }
                if haveDisk {
                    readRate = Double(coreDelta(diskRead, p.diskRead)) / dt
                    writeRate = Double(coreDelta(diskWrite, p.diskWrite)) / dt
                }
            }
            if haveCPU || haveDisk {
                nextPrevious[pid] = Previous(start: startUsec, cpuTicks: cpuTicks,
                                             diskRead: diskRead, diskWrite: diskWrite)
            }

            let identity = identityFor(pid: pid, start: startUsec, fallbackName: comm)
            nextIdentities[pid] = identity

            out.append(ProcessSample(
                pid: pid, ppid: ppid,
                name: identity.name, path: identity.path,
                user: userName(uid), uid: uid,
                cpu: cpu, memory: footprint, residentMemory: resident,
                threads: threads, nice: nice,
                isSuspended: status == UInt32(SSTOP),
                isBackgrounded: isBackgrounded(pid),
                diskReadPerSec: readRate, diskWritePerSec: writeRate,
                startTime: startFromBSD ? Date(timeIntervalSince1970: Double(startUsec) / 1e6) : nil
            ))
        }

        previous = nextPrevious
        identities = nextIdentities
        previousTime = now
        return out
    }

    // MARK: - Private

    private func listPIDs() -> ArraySlice<Int32> {
        for _ in 0..<3 {
            let capacityBytes = Int32(pidBuffer.count * MemoryLayout<Int32>.stride)
            let n = pidBuffer.withUnsafeMutableBufferPointer { proc_listallpids($0.baseAddress, capacityBytes) }
            guard n > 0 else { return [] }
            // proc_listallpids returns a count of pids; grow when the buffer was filled.
            if Int(n) < pidBuffer.count { return pidBuffer[0..<Int(n)] }
            pidBuffer = Array(repeating: 0, count: pidBuffer.count * 2)
        }
        return pidBuffer[0..<pidBuffer.count]
    }

    private func readInfo<T>(_ pid: Int32, _ flavor: Int32, _ value: inout T) -> Bool {
        let size = Int32(MemoryLayout<T>.size)
        let r = withUnsafeMutablePointer(to: &value) { proc_pidinfo(pid, flavor, 0, UnsafeMutableRawPointer($0), size) }
        return r == size
    }

    private func readKinfo(_ pid: Int32) -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        let r = withUnsafeMutablePointer(to: &kp) { ptr in
            sysctl(&mib, UInt32(mib.count), UnsafeMutableRawPointer(ptr), &size, nil, 0)
        }
        // A vanished pid returns success with size 0.
        guard r == 0, size >= MemoryLayout<kinfo_proc>.size, kp.kp_proc.p_pid == pid else { return nil }
        return kp
    }

    private func identityFor(pid: Int32, start: UInt64, fallbackName: String) -> Identity {
        if let cached = identities[pid], cached.start == start { return cached }
        var name = fallbackName
        let n = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        if n > 0 {
            let s = String(cString: nameBuffer)
            if !s.isEmpty { name = s }
        }
        var path: String?
        let pn = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        if pn > 0 {
            let s = String(cString: pathBuffer)
            if !s.isEmpty { path = s }
        }
        if name.isEmpty, let path { name = (path as NSString).lastPathComponent }
        if name.isEmpty { name = pid == 0 ? "kernel_task" : "(\(pid))" }
        return Identity(start: start, name: name, path: path)
    }

    private func userName(_ uid: UInt32) -> String {
        if let cached = userNames[uid] { return cached }
        var name = String(uid)
        if let pw = getpwuid(uid), let cName = pw.pointee.pw_name {
            let s = String(cString: cName)
            if !s.isEmpty { name = s }
        }
        userNames[uid] = name
        return name
    }

    private func isBackgrounded(_ pid: Int32) -> Bool {
        errno = 0
        let prio = getpriority(Self.prioDarwinProcess, id_t(pid))
        guard errno == 0 else { return false }
        return prio == Self.prioDarwinBG
    }
}
