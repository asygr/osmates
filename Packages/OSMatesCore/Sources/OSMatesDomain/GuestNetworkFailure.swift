import Foundation

// Why the check of a guest's network found it cut off, or found nothing out (ADR-0078).
public enum GuestNetworkFailure: Codable, Hashable, Sendable, Worded {
    case macOffline
    // The Mac's name servers the guest tried, and the Mac's way to the internet.
    case macNameServersUnreachable([String], through: HostRoute)
    case noNameServer
    case nameServersSilent([NameLookup])
    case macHasNoNameServer
    case macNameServersBehind(HostRoute)
    // The agent's answer is in the worker's log (ADR-0102).
    case notChecked
    case filterNameServerSilent
    case allowedConnectionsSilent(Duration)
    case sharedNetworkNotMade(String)
    // By `host:port` (ADR-0301).
    case proxy(ProxyProblem, kind: NetworkProxy.Kind, at: String)

    public func description(in words: Wording) -> String {
        switch self {
        case .macOffline: words("the Mac is not connected to a network")
        case .macNameServersUnreachable(let servers, let route) where route.isTunnel:
            words(
                """
                the guest reached none of the Mac's name servers (\(words.list(servers))) on the Mac's way to the \
                internet, through \(route.interface), a tunnel such as a VPN
                """)
        case .macNameServersUnreachable(let servers, let route):
            words(
                """
                the guest reached none of the Mac's name servers (\(words.list(servers))) on the Mac's way to the \
                internet, through \(route.interface)
                """)
        case .noNameServer: words("the guest has no name server")
        case .nameServersSilent(let lookups):
            words(
                """
                none of the guest's name servers answered: \
                \(lookups.map { $0.description(in: words) }.joined(separator: ", "))
                """)
        case .macHasNoNameServer: words("the Mac has no name server")
        case .macNameServersBehind(let route) where route.isTunnel:
            words("the Mac's name servers are behind \(route.interface), a tunnel such as a VPN")
        case .macNameServersBehind(let route): words("the Mac's name servers are behind \(route.interface)")
        case .notChecked: words("the guest agent could not check it; the worker log has its answer")
        case .filterNameServerSilent: words("the network's DNS proxy did not answer the machine's filter")
        case .allowedConnectionsSilent(let limit):
            words("allowed connections off the network got no answer for \(words.duration(limit))")
        case .proxy(.unreachable, _, let endpoint):
            words("the proxy at \(endpoint) can't be reached")
        case .proxy(.notOfKind, let kind, let endpoint):
            words("\(endpoint) doesn't answer as the kind of proxy chosen, \(kind.title)")
        case .proxy(.refusesSignIn, _, let endpoint):
            words("the proxy at \(endpoint) refused the sign-in")
        case .sharedNetworkNotMade(let network): words("osmatesd could not make \(network) again.")
        }
    }
}

extension NameLookup: Worded {
    public func description(in words: Wording) -> String {
        switch (outcome, rcode) {
        case (.answered, _): words("\(server) answered")
        case (.failed, let code?): words("\(server) failed (response code \(code))")
        case (.failed, nil): words("\(server) failed")
        case (.timedOut, _): words("\(server) did not answer")
        case (.unreachable, _): words("\(server) was unreachable")
        }
    }
}
