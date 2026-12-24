import Foundation

// What the QR code on the Mac holds. Only the app's own scanner makes one of these: a page or a message can hold the
// same link, and would pair the device with somebody else's computer.
public struct PairingLink: Hashable, Sendable {
    public enum Unreadable: Error {
        // Another app's code, or one with a name, a key or an address no Mac makes.
        case notAPairingCode
        // The Mac's OSMates is newer: this device needs an update.
        case laterVersion
    }

    static let version = 1

    public var name: String
    // SHA-256 of the SubjectPublicKeyInfo of the Mac's TLS key.
    public var tlsKeyHash: Data
    public var secret: Data
    // host:port, IPv6 in brackets.
    public var addresses: [String]

    public init(name: String, tlsKeyHash: Data, secret: Data, addresses: [String]) {
        self.name = name
        self.tlsKeyHash = tlsKeyHash
        self.secret = secret
        self.addresses = addresses
    }

    public var url: URL? {
        var components = URLComponents()
        components.scheme = "osmates"
        components.host = "pair"
        components.queryItems =
            [
                URLQueryItem(name: "v", value: String(Self.version)), URLQueryItem(name: "n", value: name),
                URLQueryItem(name: "k", value: tlsKeyHash.base64URL), URLQueryItem(name: "s", value: secret.base64URL),
            ] + addresses.map { URLQueryItem(name: "a", value: $0) }
        return components.url
    }

    public init(_ url: URL) throws(Unreadable) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "osmates",
            parts.host == "pair", parts.path.isEmpty, parts.port == nil, parts.user == nil, parts.fragment == nil
        else { throw .notAPairingCode }
        let values = Dictionary(grouping: parts.queryItems ?? [], by: \.name).mapValues { $0.compactMap(\.value) }
        func one(_ name: String) -> String? { values[name]?.count == 1 ? values[name]?.first : nil }
        guard let version = one("v").flatMap({ Int($0) }), version > 0 else { throw .notAPairingCode }
        guard version == Self.version else { throw .laterVersion }

        guard let name = one("n")?.printable, (1...64).contains(name.unicodeScalars.count),
            let key = one("k").flatMap({ Data(base64URL: $0) }), key.count == 32,
            let secret = one("s").flatMap({ Data(base64URL: $0) }), secret.count == 32,
            let addresses = values["a"], (1...8).contains(addresses.count), addresses.allSatisfy(Self.isAddress)
        else { throw .notAPairingCode }
        self.init(name: name, tlsKeyHash: key, secret: secret, addresses: addresses)
    }

    // A host and a port, and nothing a URL could hide beside them.
    private static func isAddress(_ text: String) -> Bool {
        guard text.utf8.count <= 260, let parts = URLComponents(string: "https://\(text)"), let host = parts.host,
            !host.isEmpty, let port = parts.port, (1...65_535).contains(port)
        else { return false }
        return text == "\(host):\(port)"
    }
}
