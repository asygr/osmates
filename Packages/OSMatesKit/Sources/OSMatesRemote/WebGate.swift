import Foundation
import OSMatesApplication
import OSMatesDomain

// Why a request of a browser isn't served: an HTTP status and words for the person.
struct WebRefusal: Error, Hashable {
    let status: Int
    let message: String

    init(_ status: Int, _ message: String) {
        self.status = status
        self.message = message
    }

    static func message(_ error: any Error) -> String {
        guard let error = error as? ServiceError else { return "This Mac didn't answer." }
        switch error {
        case .deviceNotAllowed(let reason): return reason
        case .remoteUnavailable(let reason): return reason.description
        default: return error.description
        }
    }
}

// Whose request at the tailnet name is served, before its body is read, and the cookie of its session (ADR-0174).
struct WebGate {
    let site: TailnetName

    var origin: String { TailnetListener.origin(site) }

    func hostRefusal(of head: HTTPHead) -> WebRefusal? {
        guard head.values("Host").count == 1, head.value("Host")?.lowercased() == TailnetListener.host(site) else {
            return WebRefusal(421, "This page is served at \(TailnetListener.host(site)) only.")
        }
        return nil
    }

    // A browser names the origin of every request but a GET of its own page.
    func originRefusal(of head: HTTPHead) -> WebRefusal? {
        let isOurs =
            head.method == "GET" ? head.value("Origin").map { $0 == origin } ?? true : head.values("Origin") == [origin]
        return isOurs ? nil : WebRefusal(403, "Not this page's origin.")
    }

    static func cookie(in head: HTTPHead) -> String? {
        for field in head.values("Cookie") {
            for pair in field.split(separator: ";") {
                let parts = pair.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
                if parts.count == 2, parts[0] == TailnetListener.cookie { return String(parts[1]) }
            }
        }
        return nil
    }

    // An empty value ends the session.
    static func setCookie(_ value: String) -> HTTPField {
        let lifetime = value.isEmpty ? 0 : Int(TailnetListener.sessionLifetime.components.seconds)
        return HTTPField(
            "Set-Cookie",
            "\(TailnetListener.cookie)=\(value); Secure; HttpOnly; SameSite=Strict; Path=/; Max-Age=\(lifetime)")
    }
}
