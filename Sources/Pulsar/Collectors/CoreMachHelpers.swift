import Foundation
import Darwin

// Small, allocation-light wrappers around sysctl and Mach time shared by the core collectors.
enum CoreSysctl {
    static func int64(_ name: String) -> Int64? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0, size <= 8 else { return nil }
        if size == 4 {
            var v: Int32 = 0
            var s = 4
            guard sysctlbyname(name, &v, &s, nil, 0) == 0 else { return nil }
            return Int64(v)
        }
        var v: Int64 = 0
        var s = 8
        guard sysctlbyname(name, &v, &s, nil, 0) == 0 else { return nil }
        return s == 4 ? Int64(Int32(truncatingIfNeeded: v)) : v
    }

    static func int(_ name: String) -> Int? { int64(name).map { Int($0) } }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size + 1)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let s = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    /// Reads a fixed-size struct via sysctlbyname.
    static func value<T>(_ name: String, as: T.Type, initial: T) -> T? {
        var v = initial
        var size = MemoryLayout<T>.size
        let r = withUnsafeMutablePointer(to: &v) { ptr in
            sysctlbyname(name, UnsafeMutableRawPointer(ptr), &size, nil, 0)
        }
        return r == 0 ? v : nil
    }
}

enum CoreMachTime {
    /// Seconds per mach_absolute_time tick.
    static let secondsPerTick: Double = {
        var tb = mach_timebase_info_data_t()
        guard mach_timebase_info(&tb) == KERN_SUCCESS, tb.denom != 0 else { return 1e-9 }
        return Double(tb.numer) / Double(tb.denom) / 1e9
    }()

    static func now() -> Double { Double(mach_absolute_time()) * secondsPerTick }
}

@inline(__always)
func coreDelta(_ new: UInt64, _ old: UInt64) -> UInt64 { new >= old ? new - old : 0 }

/// Converts a fixed-size C char tuple to a String.
func coreFixedString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw -> String in
        let bytes = raw.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
}
