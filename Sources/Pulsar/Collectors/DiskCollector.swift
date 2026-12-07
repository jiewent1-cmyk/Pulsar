import Foundation

// STUB: interface is fixed; the implementation replaces the body.
// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class DiskCollector {
    init() {}
    /// Aggregate I/O across physical disks; rates since the previous call.
    func sampleIO() -> DiskIOSnapshot { .empty }
    /// Mounted, user-visible volumes (skip system-internal APFS volumes like Preboot/VM/Update).
    func volumes() -> [VolumeInfo] { [] }
}
