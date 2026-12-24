import Foundation

public struct MacAddress: Hashable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable {
        case localName, localNetwork, vpn, tailnetName
        // Typed by the person, from a QR code, or of a kind this version doesn't know.
        case unknown

        public var isVPN: Bool { self == .vpn || self == .tailnetName }
    }

    public static let defaultPort = 7331

    // A name or an IP address, without brackets.
    public var host: String
    public var port: Int
    public var kind: Kind

    public init(host: String, port: Int = MacAddress.defaultPort, kind: Kind = .unknown) {
        self.host = host
        self.port = port
        self.kind = kind
    }

    // "mac-studio.local", "192.168.1.20:7331", "fd00::1" or "[fd00::1]:7331". Nil for anything more than that.
    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.hasPrefix("["), text.count(where: { $0 == ":" }) > 1 { text = "[\(text)]" }
        guard let parts = URLComponents(string: "https://\(text)", encodingInvalidCharacters: false),
            let host = parts.host?.trimmingCharacters(in: ["[", "]"]), !host.isEmpty, host.utf8.count <= 253,
            parts.path.isEmpty, parts.user == nil, parts.query == nil, parts.fragment == nil,
            !text.hasSuffix(":")
        else { return nil }
        let port = parts.port ?? Self.defaultPort
        guard (1...65_535).contains(port) else { return nil }
        self.init(host: host, port: port)
    }

    public var text: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    // The port only where it isn't the usual one.
    public var shortText: String { port == Self.defaultPort ? host : text }
}
