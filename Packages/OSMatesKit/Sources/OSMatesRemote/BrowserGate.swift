import Foundation
import HTTPTypes
import NIOHTTP1
import OSMatesDomain
import OSMatesRemoteProtocol

// Whose request at the tailnet name is served, before its body is read, and the cookie of its session
// (docs/remote-protocol.md, Browsers).
struct BrowserGate: Sendable {
    // What the gate reads of a request, and of a WebSocket's handshake.
    struct Head {
        var isRead: Bool
        var hosts: [String]
        var origins: [String]
        var cookies: [String]
    }

    let site: TailnetName

    // The page's name stands in every URL it uses, so another one is a name somebody points at this Mac.
    func refusal(of head: Head) -> ProblemError? {
        guard head.hosts.count == 1, head.hosts.first?.lowercased() == TailnetListener.host(site) else {
            return ProblemError(421, .invalidRequest, "This page is at \(TailnetListener.host(site)).")
        }
        // A browser names the origin of every request but a read of its own page.
        guard head.origins == [TailnetListener.origin(site)] || head.isRead && head.origins.isEmpty else {
            return ProblemError(400, .invalidRequest, "The request isn't this page's.")
        }
        return nil
    }

    static func session(in head: Head) -> String? {
        for field in head.cookies {
            for pair in field.split(separator: ";") {
                let parts = pair.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
                if parts.count == 2, parts[0] == TailnetListener.cookie { return String(parts[1]) }
            }
        }
        return nil
    }

    static func cookie(_ value: String) -> String {
        let lifetime = Int(TailnetListener.sessionLifetime / .seconds(1))
        return "\(TailnetListener.cookie)=\(value); Secure; HttpOnly; SameSite=Strict; Path=/; Max-Age=\(lifetime)"
    }
}

extension BrowserGate.Head {
    // NIO takes the first Host out of the fields, and leaves any other in.
    init(_ request: HTTPRequest) {
        isRead = request.method == .get || request.method == .head
        hosts = [request.authority].compactMap(\.self) + Self.values("Host", of: request)
        origins = Self.values("Origin", of: request)
        cookies = Self.values("Cookie", of: request)
    }

    init(_ head: HTTPRequestHead) {
        // A socket says where it comes from, though its handshake is a GET.
        isRead = false
        hosts = head.headers["host"]
        origins = head.headers["origin"]
        cookies = head.headers["cookie"]
    }

    private static func values(_ name: String, of request: HTTPRequest) -> [String] {
        HTTPField.Name(name).map { request.headerFields[values: $0] } ?? []
    }
}
