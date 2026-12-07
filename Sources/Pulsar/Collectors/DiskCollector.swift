import Foundation
import IOKit

// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class DiskCollector {
    private struct Counters {
        var readBytes: UInt64
        var writeBytes: UInt64
        var readOps: UInt64
        var writeOps: UInt64
    }

    /// Previous counters per driver (registry entry id), so attaching or ejecting a disk
    /// does not show up as a burst of I/O.
    private var previous: [UInt64: Counters] = [:]
    private var previousTime: Double?
    private var isDiskImage: [UInt64: Bool] = [:]

    init() {}

    /// Aggregate I/O across physical disks; rates since the previous call.
    func sampleIO() -> DiskIOSnapshot {
        autoreleasepool {
            let now = IOClock.now()
            var current: [UInt64: Counters] = [:]
            for service in IORegistryHelper.services(matching: "IOBlockStorageDriver") {
                defer { IOObjectRelease(service) }
                guard let id = IORegistryHelper.entryID(service), !diskImage(service, id: id),
                      let stats = IORegistryHelper.property(service, "Statistics") as? [String: Any]
                else { continue }
                func value(_ key: String) -> UInt64 { (stats[key] as? NSNumber)?.uint64Value ?? 0 }
                current[id] = Counters(readBytes: value("Bytes (Read)"), writeBytes: value("Bytes (Write)"),
                                       readOps: value("Operations (Read)"), writeOps: value("Operations (Write)"))
            }

            var snapshot = DiskIOSnapshot.empty
            var delta = Counters(readBytes: 0, writeBytes: 0, readOps: 0, writeOps: 0)
            for (id, counters) in current {
                snapshot.totalBytesRead &+= counters.readBytes
                snapshot.totalBytesWritten &+= counters.writeBytes
                guard let old = previous[id] else { continue }
                delta.readBytes &+= IOClock.delta(counters.readBytes, old.readBytes)
                delta.writeBytes &+= IOClock.delta(counters.writeBytes, old.writeBytes)
                delta.readOps &+= IOClock.delta(counters.readOps, old.readOps)
                delta.writeOps &+= IOClock.delta(counters.writeOps, old.writeOps)
            }
            if let last = previousTime, now > last {
                let elapsed = now - last
                snapshot.readBytesPerSec = Double(delta.readBytes) / elapsed
                snapshot.writeBytesPerSec = Double(delta.writeBytes) / elapsed
                snapshot.readOpsPerSec = Double(delta.readOps) / elapsed
                snapshot.writeOpsPerSec = Double(delta.writeOps) / elapsed
            }
            previous = current
            previousTime = now
            return snapshot
        }
    }

    /// Mounted, user-visible volumes (skip system-internal APFS volumes like Preboot/VM/Update).
    func volumes() -> [VolumeInfo] {
        autoreleasepool {
            let keys: [URLResourceKey] = [
                .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey, .volumeIsInternalKey, .volumeIsRemovableKey,
                .volumeLocalizedNameKey, .volumeLocalizedFormatDescriptionKey,
            ]
            let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                             options: [.skipHiddenVolumes]) ?? []
            let list: [VolumeInfo] = urls.compactMap { url in
                let path = url.path
                let isRoot = path == "/"
                if path.hasPrefix("/System/Volumes/") { return nil }
                var fs = statfs()
                let hasStatfs = statfs(path, &fs) == 0
                if !isRoot, hasStatfs, fs.f_flags & UInt32(MNT_DONTBROWSE) != 0 { return nil }
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      let total = values.volumeTotalCapacity, total > 0 else { return nil }
                let free = UInt64(max(0, values.volumeAvailableCapacity ?? 0))
                // "Important usage" is 0 on file systems that have no purgeable space (exFAT, SMB, …).
                let important = UInt64(max(0, values.volumeAvailableCapacityForImportantUsage ?? 0))
                let fileSystem = hasStatfs
                    ? Self.typeName(fs)
                    : (values.volumeLocalizedFormatDescription ?? "")
                return VolumeInfo(
                    id: path,
                    name: values.volumeLocalizedName ?? url.lastPathComponent,
                    mountPoint: path,
                    fileSystem: fileSystem,
                    total: UInt64(total),
                    available: min(UInt64(total), important > 0 ? important : free),
                    free: free,
                    isInternal: values.volumeIsInternal ?? false,
                    isRemovable: values.volumeIsRemovable ?? false,
                    isRoot: isRoot
                )
            }
            return list.sorted { a, b in
                if a.isRoot != b.isRoot { return a.isRoot }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    private func diskImage(_ service: io_service_t, id: UInt64) -> Bool {
        if let known = isDiskImage[id] { return known }
        let traits = IORegistryHelper.inheritedProperty(service, "Protocol Characteristics") as? [String: Any]
        let result = traits?["Physical Interconnect"] as? String == "Virtual Interface"
            || traits?["Physical Interconnect Location"] as? String == "File"
        isDiskImage[id] = result
        return result
    }

    private static func typeName(_ fs: statfs) -> String {
        withUnsafeBytes(of: fs.f_fstypename) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
