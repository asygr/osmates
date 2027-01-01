import Foundation

// Where a VPN Compatible machine's connections leave the Mac through; the Keychain keeps the password (ADR-0301).
public struct NetworkProxy: Codable, Hashable, Sendable, CustomStringConvertible {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        // RFC 1928, with the username and password of RFC 1929.
        case socks5
        // CONNECT of RFC 9110, with Basic authentication.
        case http

        public var title: String {
            switch self {
            case .socks5: "SOCKS5"
            case .http: "HTTP"
            }
        }
    }

    // RFC 1929 counts each in one byte.
    public static let longestCredential = 255

    public var kind: Kind
    public var host: String
    public var port: UInt16
    public var username: String?

    public init(kind: Kind, host: String, port: UInt16, username: String? = nil) {
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
    }

    // `socks5://host:port` or `http://host:port`, with `user@` before the host for a proxy that asks who you are.
    public init(parsing text: String) throws(NetworkProxyError) {
        guard let address = URLComponents(string: text),
            let kind = address.scheme.flatMap({ Kind(rawValue: $0.lowercased()) }),
            let host = address.host, address.path.isEmpty || address.path == "/", address.query == nil,
            address.fragment == nil
        else { throw .notAnAddress }
        guard address.password == nil else { throw .passwordInAddress }
        guard let port = address.port.flatMap(UInt16.init(exactly:)) else { throw .invalidPort }
        self.init(
            kind: kind, host: host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), port: port,
            username: address.user)
        try validate()
    }

    public func validate() throws(NetworkProxyError) {
        guard Self.isHost(host) else { throw .invalidHost(host) }
        guard port > 0 else { throw .invalidPort }
        // Basic authentication ends the name at its first colon (RFC 7617 2).
        if let username, !Self.isCredential(username) || (kind == .http && username.contains(":")) {
            throw .invalidUsername
        }
    }

    // A username and a password come together.
    public static func check(password: String?, for proxy: NetworkProxy?) throws(NetworkProxyError) {
        switch (proxy?.username, password) {
        case (let username?, nil): throw .needsPassword(username: username)
        case (nil, _?): throw .passwordWithoutUsername
        case (_?, let password?): guard isCredential(password) else { throw .invalidPassword }
        case (nil, nil): break
        }
    }

    private static func isHost(_ host: String) -> Bool {
        if IPAddress(host) != nil { return true }
        guard let name = try? DomainName(host), let last = name.labels.last else { return false }
        return !last.allSatisfy(\.isNumber)
    }

    private static func isCredential(_ text: String) -> Bool {
        (1...longestCredential).contains(text.utf8.count)
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    // `host:port`, an IPv6 address in brackets.
    public var endpoint: String {
        IPv6Address(host) == nil ? "\(host):\(port)" : "[\(host)]:\(port)"
    }

    // Without the username, which the events and the audit trail have no need of.
    public var description: String {
        "\(kind.rawValue)://\(endpoint)"
    }
}

// What a running machine's proxy does instead of taking its connections, in the order of osmates-net's numbers.
public enum ProxyProblem: String, Codable, Hashable, Sendable, CaseIterable {
    case unreachable
    case notOfKind
    case refusesSignIn
}

public enum NetworkProxyError: Error, Codable, Hashable, Sendable, Worded {
    case needsVPNCompatible
    case notAnAddress
    case passwordInAddress
    case invalidHost(String)
    case invalidPort
    case invalidUsername
    case invalidPassword
    case needsPassword(username: String)
    case passwordWithoutUsername
    // A start of a machine whose password the Keychain does not have.
    case passwordGone(machine: String)

    public func description(in words: Wording) -> String {
        switch self {
        case .needsVPNCompatible:
            words("Only a machine on the VPN Compatible network goes out through a proxy.")
        case .notAnAddress:
            words("Give the proxy as socks5://host:port or http://host:port.")
        case .passwordInAddress:
            words("Leave the password out of the proxy's address, where other programs could read it.")
        case .invalidHost(let host):
            words("\(host) is not a proxy's host name or address.")
        case .invalidPort:
            words("Give the proxy's port, a number from 1 to 65535.")
        case .invalidUsername:
            words(
                """
                The proxy's username can have at most 255 bytes, no control characters and, for an HTTP proxy, no colon.
                """)
        case .invalidPassword:
            words("The proxy's password can have at most 255 bytes and no control characters.")
        case .needsPassword(let username):
            words("Give the password the proxy takes for \(username).")
        case .passwordWithoutUsername:
            words("The proxy's password needs a username.")
        case .passwordGone(let machine):
            words(
                """
                The password of \(machine)'s proxy is not in this Mac's keychain. Enter it again in Machine Settings > \
                Network.
                """)
        }
    }
}
