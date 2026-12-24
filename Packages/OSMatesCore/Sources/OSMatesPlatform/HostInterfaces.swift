import Darwin
import Foundation
import OSMatesDomain
import SystemConfiguration

// Read each time: machine networks come and go (ADR-0151 point 2).
public enum HostInterfaces {
    // Every address with its prefix, from getifaddrs.
    public static func ranges() -> [HostInterfaceRange] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var found: [HostInterfaceRange] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr, let mask = entry.pointee.ifa_netmask else { continue }
            let flags = Int32(entry.pointee.ifa_flags)
            let name = String(cString: entry.pointee.ifa_name)
            guard let ip = ipAddress(address), let length = prefixLength(mask, family: address.pointee.sa_family)
            else { continue }
            found.append(
                HostInterfaceRange(
                    interface: name, address: ip, prefixLength: length, isLoopback: flags & IFF_LOOPBACK != 0,
                    isPointToPoint: flags & IFF_POINTOPOINT != 0))
        }
        return found
    }

    // The interfaces of the Mac's network services, as System Settings lists them.
    public static func services() -> Set<String> {
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return Set(interfaces.compactMap { SCNetworkInterfaceGetBSDName($0) as String? })
    }

    private static func ipAddress(_ socket: UnsafePointer<sockaddr>) -> IPAddress? {
        switch Int32(socket.pointee.sa_family) {
        case AF_INET:
            let address = socket.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            return .ipv4(IPv4Address(UInt32(bigEndian: address.s_addr)))
        case AF_INET6:
            var address = socket.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            return IPv6Address(bytes: withUnsafeBytes(of: &address) { Array($0) }).map(IPAddress.ipv6)
        default:
            return nil
        }
    }

    private static func prefixLength(_ mask: UnsafePointer<sockaddr>, family: sa_family_t) -> Int? {
        switch Int32(family) {
        case AF_INET:
            let value = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            return UInt32(bigEndian: value).nonzeroBitCount
        case AF_INET6:
            var value = mask.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            return withUnsafeBytes(of: &value) { $0.reduce(0) { $0 + $1.nonzeroBitCount } }
        default:
            return nil
        }
    }
}
