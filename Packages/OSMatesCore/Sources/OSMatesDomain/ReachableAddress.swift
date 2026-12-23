import Foundation

// Where another computer reaches this Mac's listener, as the QR code and `GET /v1/mac` list it.
public struct ReachableAddress: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case localName, localNetwork, vpn
    }

    // A name or an IP address, without brackets.
    public var host: String
    public var port: Int
    public var kind: Kind

    public init(host: String, port: Int, kind: Kind) {
        self.host = host
        self.port = port
        self.kind = kind
    }

    // host:port, with IPv6 in brackets.
    public var text: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    // The `.local` name, then the addresses on the network services and the VPNs. A machine's network and an address that
    // needs its interface's name to be reached stay out.
    public static func list(
        localName: String, interfaces: [HostInterfaceRange], services: Set<String>, machineNetworks: [IPRange],
        port: Int
    ) -> [ReachableAddress] {
        let filter = DevicePeerFilter.make(
            machineRanges: machineNetworks, hostRanges: interfaces, services: services)
        let usable = interfaces.filter { entry in
            guard !entry.isLoopback, !filter.interfaces.contains(entry.interface) else { return false }
            return switch entry.address {
            case .ipv4(let address): address.octets[0] != 169 || address.octets[1] != 254
            case .ipv6(let address): !address.isLinkLocal
            }
        }
        let reached = usable.compactMap { entry -> (isIPv4: Bool, address: ReachableAddress)? in
            guard entry.isPointToPoint || services.contains(entry.interface) else { return nil }
            let isIPv4 = if case .ipv4 = entry.address { true } else { false }
            let kind = entry.isPointToPoint ? Kind.vpn : .localNetwork
            return (isIPv4, ReachableAddress(host: "\(entry.address)", port: port, kind: kind))
        }
        let name = localName.isEmpty ? [] : [ReachableAddress(host: "\(localName).local", port: port, kind: .localName)]
        // IPv4 first: a network gives one Mac several IPv6 addresses, and a code holds eight in all.
        let sorted = [true, false].flatMap { isIPv4 in reached.filter { $0.isIPv4 == isIPv4 }.map(\.address) }
        return name + sorted
    }
}

// The QR code's link, which only the app's own scanner takes. It holds a secret, so it describes itself without it.
public struct DevicePairingLink: Codable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    static let mostAddresses = 8

    public let text: String

    public init?(name: String, mac: DeviceTLSKey, secret: Data, addresses: [ReachableAddress]) {
        guard let pin = Data(hex: mac.fingerprint.hex, count: 32) else { return nil }
        var parts = URLComponents()
        parts.scheme = "osmates"
        parts.host = "pair"
        parts.queryItems =
            [
                URLQueryItem(name: "v", value: "1"), URLQueryItem(name: "n", value: name),
                URLQueryItem(name: "k", value: Base64URL.encode(pin)),
                URLQueryItem(name: "s", value: Base64URL.encode(secret)),
            ] + addresses.prefix(Self.mostAddresses).map { URLQueryItem(name: "a", value: $0.text) }
        guard !addresses.isEmpty, let text = parts.string else { return nil }
        self.text = text
    }

    public var description: String { "osmates://pair" }
    public var debugDescription: String { description }
}
