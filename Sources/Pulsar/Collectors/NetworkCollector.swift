import Foundation
import CoreWLAN
import SystemConfiguration

// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class NetworkCollector {
    private struct Link {
        var name: String
        var flags: Int32
        var rxBytes: UInt64
        var txBytes: UInt64
        var rxPackets: UInt64
        var txPackets: UInt64
        var errorsIn: UInt64
        var errorsOut: UInt64
        var isExact: Bool      // full 64-bit counters (see `mibData`)
    }

    private struct Addresses {
        var mac: String?
        var ipv4: [String] = []
        var ipv6: [String] = []
    }

    private var previous: [String: Link] = [:]
    private var previousTime: Double?

    private var displayNames: [String: String] = [:]
    private var knownInterfaces: Set<String> = []

    private let store = SCDynamicStoreCreate(nil, "Pulsar.network" as CFString, nil, nil)
    private var primaryInterface: String?
    private var primaryCheckedAt: Double?

    private var connectionCount: Int?
    private var connectionsCheckedAt: Double?

    init() {}

    /// Rates since the previous call.
    func sample() -> NetworkSnapshot {
        autoreleasepool {
            let now = IOClock.now()
            let links = Self.readLinks()
            let addresses = Self.readAddresses()
            refreshDisplayNames(Set(links.map(\.name)))
            refreshPrimary(now)
            refreshConnections(now)

            let elapsed = previousTime.map { now - $0 } ?? 0
            var snapshot = NetworkSnapshot.empty
            for link in links {
                let address = addresses[link.name] ?? Addresses()
                // Never subtract a truncated counter from an exact one, or the reverse.
                let old = previous[link.name].flatMap { $0.isExact == link.isExact ? $0 : nil }
                func rate(_ new: UInt64, _ oldValue: UInt64?) -> Double {
                    guard let oldValue, elapsed > 0 else { return 0 }
                    return Double(IOClock.delta(new, oldValue)) / elapsed
                }
                let rx = rate(link.rxBytes, old?.rxBytes)
                let tx = rate(link.txBytes, old?.txBytes)

                // Totals count hardware ports only: tunnel and bridge traffic also passes
                // through one of them and would be counted twice.
                if link.name.hasPrefix("en") || link.name.hasPrefix("pdp_ip") {
                    snapshot.totalRxPerSec += rx
                    snapshot.totalTxPerSec += tx
                    snapshot.totalRx &+= link.rxBytes
                    snapshot.totalTx &+= link.txBytes
                }

                guard Self.isListed(link, address) else { continue }
                snapshot.interfaces.append(NetworkInterfaceStats(
                    name: link.name,
                    displayName: displayNames[link.name] ?? Self.fallbackName(link.name),
                    macAddress: address.mac,
                    ipv4: address.ipv4,
                    ipv6: address.ipv6,
                    isUp: link.flags & IFF_UP != 0,
                    isPrimary: link.name == primaryInterface,
                    rxBytesPerSec: rx,
                    txBytesPerSec: tx,
                    rxPacketsPerSec: rate(link.rxPackets, old?.rxPackets),
                    txPacketsPerSec: rate(link.txPackets, old?.txPackets),
                    rxTotal: link.rxBytes,
                    txTotal: link.txBytes,
                    errorsIn: link.errorsIn,
                    errorsOut: link.errorsOut
                ))
            }
            snapshot.interfaces.sort { a, b in
                if a.isPrimary != b.isPrimary { return a.isPrimary }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            snapshot.wifi = Self.readWiFi()
            snapshot.activeConnections = connectionCount

            previous = Dictionary(links.map { ($0.name, $0) }, uniquingKeysWith: { _, new in new })
            previousTime = now
            return snapshot
        }
    }

    private static func isListed(_ link: Link, _ address: Addresses) -> Bool {
        guard link.flags & IFF_UP != 0, link.name != "lo0" else { return false }
        let virtual = ["gif", "stf", "anpi", "ap", "awdl", "llw", "bridge"]
        if virtual.contains(where: link.name.hasPrefix) { return !address.ipv4.isEmpty }
        return !address.ipv4.isEmpty || !address.ipv6.isEmpty || link.rxBytes > 0 || link.txBytes > 0
    }

    // MARK: Counters

    /// Interface list and flags from the routing sysctl, counters from the interface MIB.
    private static func readLinks() -> [Link] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        guard let buffer = sysctlData(&mib) else { return [] }
        let messageInfo2: UInt8 = 0x12   // RTM_IFINFO2, <net/route.h>
        var links: [Link] = []
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + 4 <= raw.count {
                let length = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length > 0, offset + length <= raw.count else { break }
                defer { offset += length }
                guard raw[offset + 3] == messageInfo2, length >= MemoryLayout<if_msghdr2>.size else { continue }
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                guard if_indextoname(UInt32(header.ifm_index), &nameBuffer) != nil else { continue }
                let exact = mibData(header.ifm_index)
                let data = exact ?? header.ifm_data
                links.append(Link(
                    name: String(cString: nameBuffer), flags: header.ifm_flags,
                    rxBytes: data.ifi_ibytes, txBytes: data.ifi_obytes,
                    rxPackets: data.ifi_ipackets, txPackets: data.ifi_opackets,
                    errorsIn: data.ifi_ierrors, errorsOut: data.ifi_oerrors,
                    isExact: exact != nil
                ))
            }
        }
        return links
    }

    /// `net.link.generic.ifdata` (<net/if_mib.h>). macOS truncates the byte counters in the
    /// NET_RT_IFLIST2 reply to 32 bits (rounded to 1 KiB) for ordinary processes; this
    /// node still returns them in full, matching `netstat -ib`.
    private static func mibData(_ index: u_short) -> if_data64? {
        let netlinkGeneric: Int32 = 0, ifdata: Int32 = 2, general: Int32 = 1
        var mib: [Int32] = [CTL_NET, PF_LINK, netlinkGeneric, ifdata, Int32(index), general]
        let dataOffset = 52   // offsetof(struct ifmibdata, ifmd_data)
        var buffer = [UInt8](repeating: 0, count: 512)
        var size = buffer.count
        guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0,
              size >= dataOffset + MemoryLayout<if_data64>.size else { return nil }
        return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: dataOffset, as: if_data64.self) }
    }

    private static func sysctlData(_ mib: inout [Int32]) -> [UInt8]? {
        // The table can grow between the size query and the read; retry a few times.
        for _ in 0..<3 {
            var size = 0
            guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
            size += size / 8 + 1024
            var buffer = [UInt8](repeating: 0, count: size)
            if sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 {
                buffer.removeLast(buffer.count - size)
                return buffer
            }
            if errno != ENOMEM { return nil }
        }
        return nil
    }

    // MARK: Addresses

    private static func readAddresses() -> [String: Addresses] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [:] }
        defer { freeifaddrs(head) }

        var result: [String: Addresses] = [:]
        var cursor = head
        while let entry = cursor {
            cursor = entry.pointee.ifa_next
            guard let namePointer = entry.pointee.ifa_name, let address = entry.pointee.ifa_addr else { continue }
            let name = String(cString: namePointer)
            switch Int32(address.pointee.sa_family) {
            case AF_LINK:
                if let mac = macAddress(address) { result[name, default: Addresses()].mac = mac }
            case AF_INET:
                if let text = numericHost(address) { result[name, default: Addresses()].ipv4.append(text) }
            case AF_INET6:
                if let text = numericHost(address) { result[name, default: Addresses()].ipv6.append(text) }
            default:
                break
            }
        }
        return result
    }

    private static func numericHost(_ address: UnsafeMutablePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                          nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        // Drop the "%en0" zone suffix of link-local IPv6 addresses.
        return String(cString: host).split(separator: "%").first.map(String.init)
    }

    private static func macAddress(_ address: UnsafeMutablePointer<sockaddr>) -> String? {
        // sockaddr_dl is variable length: the name, then the hardware address, start at sdl_data.
        let raw = UnsafeRawPointer(address)
        let length = Int(address.pointee.sa_len)
        let dataOffset = 8
        guard length >= dataOffset else { return nil }
        let nameLength = Int(raw.load(fromByteOffset: 5, as: UInt8.self))
        let addressLength = Int(raw.load(fromByteOffset: 6, as: UInt8.self))
        guard addressLength == 6, dataOffset + nameLength + addressLength <= length else { return nil }
        let bytes = (0..<addressLength).map {
            raw.load(fromByteOffset: dataOffset + nameLength + $0, as: UInt8.self)
        }
        guard bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    // MARK: Names and primary interface

    private func refreshDisplayNames(_ names: Set<String>) {
        guard names != knownInterfaces else { return }
        knownInterfaces = names
        displayNames = [:]
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        for interface in all {
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let display = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
            else { continue }
            displayNames[bsd] = display
        }
    }

    private static func fallbackName(_ name: String) -> String {
        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") {
            return "VPN Tunnel (\(name))"
        }
        if name.hasPrefix("bridge") { return "Bridge (\(name))" }
        return name
    }

    private func refreshPrimary(_ now: Double) {
        if let last = primaryCheckedAt, now - last < 10 { return }
        primaryCheckedAt = now
        primaryInterface = nil
        guard let store else { return }
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
               let name = value["PrimaryInterface"] as? String {
                primaryInterface = name
                return
            }
        }
    }

    // MARK: TCP connections

    private func refreshConnections(_ now: Double) {
        if let last = connectionsCheckedAt, now - last < 5 { return }
        connectionsCheckedAt = now
        connectionCount = Self.establishedTCPConnections()
    }

    /// Walks the same kernel table `netstat` reads. The record layout is private XNU
    /// (`struct xtcpcb_n`), so every length is checked and an unexpected shape gives nil.
    private static func establishedTCPConnections() -> Int? {
        var size = 0
        guard sysctlbyname("net.inet.tcp.pcblist_n", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        size += size / 8 + 4096
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("net.inet.tcp.pcblist_n", &buffer, &size, nil, 0) == 0,
              size <= buffer.count else { return nil }

        let tcpControlBlock: UInt32 = 0x20     // XSO_TCPCB
        let stateOffset = 36                   // offsetof(struct xtcpcb_n, t_state)
        let established: Int32 = 4             // TCPS_ESTABLISHED
        return buffer.withUnsafeBytes { raw -> Int? in
            guard size >= 4 else { return nil }
            // A `struct xinpgen` header opens (and closes) the list.
            var offset = roundUp8(Int(raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
            var count = 0
            while offset + 8 <= size {
                let length = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                let kind = raw.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
                guard length >= 8, offset + length <= size else { break }
                if kind == tcpControlBlock, length >= stateOffset + 4,
                   raw.loadUnaligned(fromByteOffset: offset + stateOffset, as: Int32.self) == established {
                    count += 1
                }
                offset += roundUp8(length)
            }
            return count
        }
    }

    private static func roundUp8(_ value: Int) -> Int { (value + 7) & ~7 }

    // MARK: Wi-Fi

    private static func readWiFi() -> WiFiInfo? {
        guard let interface = CWWiFiClient.shared().interface(), let name = interface.interfaceName,
              interface.powerOn() else { return nil }
        let rssi = interface.rssiValue()
        guard rssi != 0 else { return nil }   // not associated
        let channel = interface.wlanChannel()
        return WiFiInfo(
            interfaceName: name,
            ssid: interface.ssid(),
            rssi: rssi,
            noise: interface.noiseMeasurement(),
            transmitRateMbps: interface.transmitRate(),
            channel: channel?.channelNumber,
            band: channel.flatMap { band($0.channelBand) },
            channelWidthMHz: channel.flatMap { width($0.channelWidth) },
            phyMode: phyMode(interface.activePHYMode()),
            security: security(interface.security())
        )
    }

    private static func band(_ band: CWChannelBand) -> String? {
        switch band.rawValue {
        case 1: return "2.4 GHz"
        case 2: return "5 GHz"
        case 3: return "6 GHz"
        default: return nil
        }
    }

    private static func width(_ width: CWChannelWidth) -> Int? {
        switch width.rawValue {
        case 1: return 20
        case 2: return 40
        case 3: return 80
        case 4: return 160
        default: return nil
        }
    }

    // Raw values rather than cases, so newer modes missing from this SDK still map.
    private static func phyMode(_ mode: CWPHYMode) -> String? {
        switch mode.rawValue {
        case 1: return "802.11a"
        case 2: return "802.11b"
        case 3: return "802.11g"
        case 4: return "802.11n"
        case 5: return "802.11ac"
        case 6: return "802.11ax"
        case 7: return "802.11be"
        default: return nil
        }
    }

    private static func security(_ security: CWSecurity) -> String? {
        switch security {
        case .none: return "Open"
        case .WEP: return "WEP"
        case .wpaPersonal: return "WPA Personal"
        case .wpaPersonalMixed: return "WPA/WPA2 Personal"
        case .wpa2Personal: return "WPA2 Personal"
        case .personal: return "Personal"
        case .dynamicWEP: return "Dynamic WEP"
        case .wpaEnterprise: return "WPA Enterprise"
        case .wpaEnterpriseMixed: return "WPA/WPA2 Enterprise"
        case .wpa2Enterprise: return "WPA2 Enterprise"
        case .enterprise: return "Enterprise"
        case .wpa3Personal: return "WPA3 Personal"
        case .wpa3Enterprise: return "WPA3 Enterprise"
        case .wpa3Transition: return "WPA2/WPA3 Personal"
        case .OWE: return "Enhanced Open"
        case .oweTransition: return "Enhanced Open Transition"
        case .unknown: return nil
        @unknown default: return nil
        }
    }
}
