import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import OSMatesBrowserPage
import OSMatesDomain
import OSMatesRemoteProtocol

// The page's own files and what every answer to a browser says of itself.
struct BrowserFiles: Sendable {
    // Each is the one document, whose script reads the path.
    private static let pages: Set = ["/", "/passkeys/new", "/oauth/authorize"]

    let site: TailnetName

    func answer(_ request: HTTPRequest) throws -> Response {
        let path = String(request.path?.prefix { $0 != "?" } ?? "/")
        guard let file = Self.file(at: path) else {
            throw ProblemError(404, .noSuchOperation, "There is no such page.")
        }
        guard request.method == .get || request.method == .head else {
            throw ProblemError(405, .noSuchOperation, "This can only be read.", fields: [(.allow, "GET, HEAD")])
        }
        var fields = HTTPFields()
        fields[.contentType] = file.type
        fields[.date] = Date.now.formatted(.http)
        if path == "/app/worker.js", let name = HTTPField.Name("Service-Worker-Allowed") { fields[name] = "/" }
        let response = Response(
            status: .ok, headers: fields, body: ResponseBody(byteBuffer: ByteBuffer(bytes: file.bytes)))
        return request.method == .head ? response.createHeadResponse() : response
    }

    private static func file(at path: String) -> BrowserPage.File? {
        let names = path.split(separator: "/", omittingEmptySubsequences: false)
        // `/view/<machine>` and `/approve/<question>`.
        if pages.contains(path) || names.count == 3 && ["view", "approve"].contains(names[1]) && !names[2].isEmpty {
            return BrowserPage.document
        }
        return BrowserPage.files[path]
    }

    // Scripts and styles come from /app/ alone, so nothing an operation answers can run as one.
    private var policy: String {
        let app = TailnetListener.origin(site) + "/app/"
        return "default-src 'none'; script-src \(app); style-src \(app); img-src 'self' blob:; media-src blob:; "
            + "connect-src 'self' wss://\(TailnetListener.host(site)); worker-src \(app); manifest-src 'self'; "
            + "frame-ancestors 'none'; base-uri 'none'; form-action 'none'; "
            + "require-trusted-types-for 'script'; trusted-types osmates"
    }

    func protect(_ fields: inout HTTPFields) {
        for (name, value) in [
            ("Content-Security-Policy", policy), ("X-Content-Type-Options", "nosniff"),
            ("Referrer-Policy", "no-referrer"), ("Cross-Origin-Opener-Policy", "same-origin"),
            ("Cross-Origin-Resource-Policy", "same-origin"),
        ] {
            if let name = HTTPField.Name(name) { fields[name] = value }
        }
        // A machine's picture is asked for again with its tag.
        if fields[.eTag] == nil { fields[.cacheControl] = "no-store" }
    }
}
