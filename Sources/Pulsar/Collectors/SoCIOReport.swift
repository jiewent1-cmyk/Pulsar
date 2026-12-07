import CoreFoundation
import Darwin
import Foundation

final class SoCIOReport {
    private typealias Copy = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias Merge = @convention(c) (CFMutableDictionary, CFDictionary, CFTypeRef?) -> Void
    private typealias Subscribe = @convention(c) (
        CFTypeRef?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?
    ) -> Unmanaged<CFTypeRef>?
    private typealias Samples = @convention(c) (CFTypeRef, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Delta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias Integer = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias Count = @convention(c) (CFDictionary) -> Int32
    private typealias StateName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?

    // Keep the library loaded for the lifetime of its CF objects and function pointers.
    private static let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY | RTLD_LOCAL)
    private let subscription: CFTypeRef
    private let channels: CFDictionary
    private let createSamples: Samples
    private let createDelta: Delta
    private let getGroup: Label
    private let getSubgroup: Label
    private let getName: Label
    private let getUnit: Label
    private let getInteger: Integer
    private let getCount: Count
    private let getStateName: StateName
    private let getResidency: Integer

    init?() {
        #if arch(arm64)
        guard let library = Self.library else { return nil }
        func symbol<T>(_ name: String, _: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard
            let copy = symbol("IOReportCopyChannelsInGroup", Copy.self),
            let merge = symbol("IOReportMergeChannels", Merge.self),
            let subscribe = symbol("IOReportCreateSubscription", Subscribe.self),
            let samples = symbol("IOReportCreateSamples", Samples.self),
            let delta = symbol("IOReportCreateSamplesDelta", Delta.self),
            let group = symbol("IOReportChannelGetGroup", Label.self),
            let subgroup = symbol("IOReportChannelGetSubGroup", Label.self),
            let name = symbol("IOReportChannelGetChannelName", Label.self),
            let unit = symbol("IOReportChannelGetUnitLabel", Label.self),
            let integer = symbol("IOReportSimpleGetIntegerValue", Integer.self),
            let count = symbol("IOReportStateGetCount", Count.self),
            let state = symbol("IOReportStateGetNameForIndex", StateName.self),
            let residency = symbol("IOReportStateGetResidency", Integer.self)
        else { return nil }

        let groups: [(String, String?)] = [
            ("Energy Model", nil),
            ("CPU Stats", "CPU Complex Performance States"),
            ("CPU Stats", "CPU Core Performance States"),
            ("GPU Stats", "GPU Performance States"),
        ]
        var desired: CFMutableDictionary?
        for (group, subgroup) in groups {
            guard let copied = copy(group as CFString, subgroup.map { $0 as CFString }, 0, 0, 0)?
                .takeRetainedValue() else { continue }
            if let desired {
                merge(desired, copied, nil)
            } else {
                desired = CFDictionaryCreateMutableCopy(nil, 0, copied)
            }
        }
        guard let desired, !Self.rows(desired).isEmpty else { return nil }
        var subscribed: Unmanaged<CFMutableDictionary>?
        let subscription = subscribe(nil, desired, &subscribed, 0, nil)?.takeRetainedValue()
        let channels = subscribed?.takeRetainedValue()
        guard let subscription, let channels else { return nil }
        self.subscription = subscription
        self.channels = channels
        createSamples = samples
        createDelta = delta
        getGroup = group
        getSubgroup = subgroup
        getName = name
        getUnit = unit
        getInteger = integer
        getCount = count
        getStateName = state
        getResidency = residency
        #else
        return nil
        #endif
    }

    func sample() -> CFDictionary? {
        createSamples(subscription, channels, nil)?.takeRetainedValue()
    }

    func delta(from previous: CFDictionary, to current: CFDictionary) -> CFDictionary? {
        createDelta(previous, current, nil)?.takeRetainedValue()
    }

    static func rows(_ sample: CFDictionary) -> [CFDictionary] {
        (sample as NSDictionary)["IOReportChannels"] as? [CFDictionary] ?? []
    }

    struct ChannelID: Hashable {
        let driver: UInt64
        let channel: UInt64

        init?(_ row: CFDictionary) {
            let dictionary = row as NSDictionary
            guard let driver = dictionary["DriverID"] as? NSNumber,
                  let legend = dictionary["LegendChannel"] as? NSArray,
                  let channel = legend.firstObject as? NSNumber else { return nil }
            self.driver = driver.uint64Value
            self.channel = channel.uint64Value
        }
    }

    static func indexedRows(_ sample: CFDictionary) -> [ChannelID: CFDictionary] {
        var indexed: [ChannelID: CFDictionary] = [:]
        for row in rows(sample) {
            if let id = ChannelID(row) { indexed[id] = row }
        }
        return indexed
    }

    func group(_ row: CFDictionary) -> String? { getGroup(row)?.takeUnretainedValue() as String? }
    func subgroup(_ row: CFDictionary) -> String? { getSubgroup(row)?.takeUnretainedValue() as String? }
    func name(_ row: CFDictionary) -> String? { getName(row)?.takeUnretainedValue() as String? }
    func unit(_ row: CFDictionary) -> String? { getUnit(row)?.takeUnretainedValue() as String? }
    func energy(_ row: CFDictionary) -> Int64 { getInteger(row, 0) }
    func stateCount(_ row: CFDictionary) -> Int32 { getCount(row) }
    func stateName(_ row: CFDictionary, _ index: Int32) -> String? {
        getStateName(row, index)?.takeUnretainedValue() as String?
    }
    func residency(_ row: CFDictionary, _ index: Int32) -> Int64 { getResidency(row, index) }
}
