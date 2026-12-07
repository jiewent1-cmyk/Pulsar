import Foundation
import IOKit

/// Small IOKit / timing helpers shared by the IO collectors.
enum IORegistryHelper {
    /// All services of a class. The caller owns each entry and must `IOObjectRelease` it.
    static func services(matching className: String) -> [io_service_t] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className),
                                           &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [io_service_t] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            result.append(service)
        }
        return result
    }

    /// One property of an entry, without copying the whole property table.
    static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }

    /// A property of the entry or the nearest ancestor that has it.
    static func inheritedProperty(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        return IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key as CFString,
                                               kCFAllocatorDefault, options)
    }

    static func entryID(_ entry: io_registry_entry_t) -> UInt64? {
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS ? id : nil
    }
}

enum IOClock {
    /// Monotonic seconds that keep counting while the machine sleeps.
    static func now() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    /// Counter delta; a counter that went backwards (wrap or reset) counts as 0.
    static func delta(_ new: UInt64, _ old: UInt64) -> UInt64 {
        new >= old ? new - old : 0
    }
}
