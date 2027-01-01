import OSMatesDomain

// A machine's proxy as the sheet's fields hold it; no kind is no proxy (ADR-0301).
public struct ProxyDraft: Hashable, Sendable {
    public var kind: NetworkProxy.Kind?
    public var host: String
    public var port: String
    public var username: String
    // Empty keeps the one the Keychain has for the same username.
    public var password = ""

    public init(_ proxy: NetworkProxy? = nil) {
        kind = proxy?.kind
        host = proxy?.host ?? ""
        port = proxy.map { String($0.port) } ?? ""
        username = proxy?.username ?? ""
    }
}

// What the fields are: not filled yet, a change, or why they are none.
public enum ProxyCheck: Hashable, Sendable {
    case blank
    case proxy(NetworkProxy?, password: String?)
    case refused(NetworkProxyError)

    public var isComplete: Bool {
        if case .proxy = self { true } else { false }
    }
}
