import CryptoKit
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import NIOEmbedded
import OSMatesApplication
import OSMatesDomain
import OSMatesPlatform
import OSMatesTesting

@testable import OSMatesRemote

// A tailnet peer's request to the page's name, with an osmatesd that admits everything; the first byte's low bit adds a
// session. A cloud client's request is begun before it, and `req-begun` stands for its ID (ADR-0103, ADR-0278).
enum TailnetHTTPFuzz {
    // HTTPTypes has one too.
    private typealias Field = OSMatesApplication.HTTPField

    static let site = fixed(TailnetName("studio.tail1234.ts.net"))
    static let host = TailnetListener.host(site)
    static let origin = TailnetListener.origin(site)
    static let passkey = fixed(RemoteDeviceID("key-0123456789ab"))
    static let signer = FakePushSigner()
    static let key = P256.Signing.PrivateKey().publicKey.derRepresentation
    static let statuses: Set<Int> = [
        200, 201, 202, 204, 304, 400, 401, 404, 405, 409, 410, 413, 415, 421, 429, 503,
    ]
    static let document = "https://claude.ai/oauth/mcp-oauth-client-metadata"
    static let redirect = "https://claude.ai/api/mcp/auth_callback"
    static let clientDocument =
        #"{"client_id":"\#(document)","client_name":"Claude","redirect_uris":["\#(redirect)"]}"#
    static let challenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
    static let begun = "req-begun"
    static let query = [
        "response_type=code", "client_id=" + OAuthForm.escaped(document), "redirect_uri=" + OAuthForm.escaped(redirect),
        "code_challenge=" + challenge, "code_challenge_method=S256", "state=st",
    ].joined(separator: "&")

    // Admits every request, and knows nothing that one asks for.
    struct Daemon: DeviceCallService {
        let calls = Shared<[DeviceCall]>([])

        var requests: [DeviceRequest] {
            calls.withLock { $0.compactMap { if case .begin(let request) = $0 { request } else { nil } } }
        }

        func answer(_ call: DeviceCall) async throws -> DeviceReply {
            calls.withLock { $0.append(call) }
            if case .begin = call { return .admission(.run(UUID())) }
            return .refused(.noSuchQuestion)
        }
    }

    // What the request reached, for the seeds' own test.
    struct Reached {
        var status = 0
        var calls: [DeviceCall]
        var requests: [DeviceRequest]
        var helper: FakePasskeyHelper
        var clients: FakeCloudClients
    }

    static func fixed<Value>(_ value: Value?) -> Value {
        guard let value else { fatalError("tailnet-http: a fixed value doesn't parse") }
        return value
    }

    // `METHOD TARGET`, then `Name: value` lines up to an empty line, then the body.
    static func request(_ bytes: ArraySlice<UInt8>) -> (HTTPHead, Data) {
        let text = String(decoding: bytes, as: UTF8.self)
        let parts = text.components(separatedBy: "\n\n")
        var lines = (parts.first ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let start = lines.isEmpty ? [] : lines.removeFirst().split(separator: " ", maxSplits: 1).map(String.init)
        let fields = lines.compactMap { line -> Field? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return Field(
                String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        let head = HTTPHead(method: start.first ?? "", target: start.dropFirst().first ?? "", fields: fields)
        return (head, Data(parts.dropFirst().joined(separator: "\n\n").utf8))
    }

    static let target = FuzzTarget(
        name: "tailnet-http", maximumSize: 4096,
        tokens: [
            "GET /", "POST /", "DELETE /", "/v1/session", "/v1/session/options", "/v1/passkeys", "/v1/passkeys/options",
            "/v1/confirmations", "/v1/push-subscriptions", "/v1/authorizations", "/answer", "/v1/machines", "/views",
            "/v1/questions", "/v1/pairings", "/v1/mac", "/hello", "apr-0123456789ab", "/passkeys/new", "/approve/",
            "/view/", "/app/app.js", "%20", "%2F", "\n\n", "; ", begun, "Host: studio.tail1234.ts.net:7332",
            "Origin: https://studio.tail1234.ts.net:7332", "Content-Type: application/json", "Content-Length: ",
            "Cookie: __Host-osm=", "Idempotency-Key: ", "If-None-Match: ", #""code":"#, #""ticket":"#,
            #""credential":{"#, #""clientDataJSON":"#, #""authenticatorData":"#, #""publicKey":"#, #""signature":"#,
            #""name":"#, #""digest":"#, #""decision":{"isAllowed":true"#, #""duration":"#,
            #""endpoint":"#, "https://web.push.apple.com/", #""keys":{"p256dh":"#, #""auth":"#, #""query":"#,
            #""continues":true"#, #""profile":"#, #""operator""#, #""full""#, "response_type=code", "client_id=",
            "redirect_uri=", "code_challenge=", "code_challenge_method=S256", "resource=", "state=",
            OAuthForm.escaped(document), OAuthForm.escaped(redirect),
        ].map { Array($0.utf8) },
        seeds: seeds
    ) { bytes in
        let input = Array(bytes)
        let done = DispatchSemaphore(value: 0)
        Task {
            do { _ = try await run(input) } catch { fatalError("tailnet-http: \(error)") }
            done.signal()
        }
        done.wait()
    }

    @discardableResult static func run(_ input: [UInt8]) async throws -> Reached? {
        guard let first = input.first else { return nil }
        var (head, body) = request(input.dropFirst())
        let (daemon, helper, clients) = (Daemon(), FakePasskeyHelper(), FakeCloudClients())
        let sessions = BrowserSessions(service: FixedCalls(), screens: FakeRemoteViewOpener()) { ViewSocket($0) }
        sessions.follow(
            [
                TailnetPasskey(
                    Passkey(
                        id: passkey, name: "iPhone", site: site, credential: Data(repeating: 7, count: 16),
                        publicKey: key, addedAt: .now))
            ], sequence: 1)
        let (cookie, session) = sessions.open(passkey, from: "100.64.0.9")
        if first & 1 == 1 { head.fields.append(Field("Cookie", "\(TailnetListener.cookie)=\(cookie)")) }

        clients.answerConsents(with: .success("osc_fuzz"))
        let documents = FakeClientDocuments([document: Data(clientDocument.utf8)])
        let authorizer = CloudAuthorizer(site: site, service: clients, documents: documents, enabled: { true })
        let asked = try await authorizer.begin(query: query, as: passkey)
        head.target.replace(begun, with: asked.id)
        while let range = body.range(of: Data(begun.utf8)) { body.replaceSubrange(range, with: Data(asked.id.utf8)) }

        guard let request = parsed(head, body) else { return nil }
        let page = try BrowserSite(
            site, macName: "Studio", service: helper, calls: daemon, sessions: sessions, push: signer,
            authorizer: authorizer, rates: RemoteRequestRates(limits: .init(strangers: .max)))
        let isOpen = page.gate.refusal(of: BrowserGate.Head(request.head)) == nil
        let isSignedIn = BrowserGate.session(in: BrowserGate.Head(request.head)) == cookie
        let response = await page.respond(to: request, from: "100.64.0.9", on: NIOAsyncTestingChannel())
        let answer = Collector()
        // Without an end.
        if response.headers[.contentType] != "text/event-stream" { try await response.body.write(answer) }
        check(response, answer.data)

        let reached = Reached(
            status: response.status.code, calls: daemon.calls.withLock(\.self), requests: daemon.requests,
            helper: helper, clients: clients)
        let cookies = response.headers[values: .setCookie]
        guard helper.registrations.isEmpty, helper.signIns.isEmpty else {
            fatalError("tailnet-http: a passkey was added or signed in without its authenticator's signature")
        }
        guard cookies.allSatisfy({ $0.hasPrefix("\(TailnetListener.cookie)=;") }) else {
            fatalError("tailnet-http: a request without a passkey's signature got a session")
        }
        guard isOpen, isSignedIn else {
            guard daemon.calls.withLock({ $0.isEmpty }), helper.subscriptions.isEmpty, helper.removed.isEmpty,
                clients.calls.consents.isEmpty, documents.fetches == 1
            else { fatalError("tailnet-http: a request without a session, or of another page, reached osmatesd") }
            return reached
        }
        guard reached.requests.allSatisfy({ $0.device == passkey && $0.session == session.id }) else {
            fatalError("tailnet-http: a session's request reached osmatesd as another caller")
        }
        guard (helper.subscriptions.map(\.0) + helper.removed.map(\.0)).allSatisfy({ $0 == passkey }) else {
            fatalError("tailnet-http: a subscription for another passkey")
        }
        try await check(clients, of: authorizer, asked.id, request, answer.data)
        return reached
    }

    // A Continue is the only way to osmatesd's question, about the very request the page began, and the browser is sent
    // to the client's redirect URI alone.
    private static func check(
        _ clients: FakeCloudClients, of authorizer: CloudAuthorizer, _ id: String, _ request: Request, _ answer: Data
    ) async throws {
        let object = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any]
        var redirects = [object?["redirect"] as? String].compactMap(\.self)
        let shown = try await authorizer.request(id, as: passkey, waiting: .zero)
        let last =
            shown.step == .waitsForMac
            ? try await authorizer.request(id, as: passkey, waiting: .seconds(2)).step : shown.step
        guard last != .waitsForMac else { fatalError("tailnet-http: the Mac's answer never reached the page") }
        if case .done(let url) = last { redirects.append(url) }
        guard redirects.allSatisfy({ $0.hasPrefix(redirect + "?") }) else {
            fatalError("tailnet-http: a redirect to another place than the client's redirect URI")
        }
        guard let consent = clients.calls.consents.first else { return }
        guard clients.calls.consents.count == 1, request.method == .post, request.uri.path.hasSuffix("/answer"),
            consent.passkey == passkey, consent.client.clientID == document, consent.redirectURI == redirect,
            consent.challenge == challenge
        else { fatalError("tailnet-http: osmatesd was asked to allow another request than the one continued") }
    }

    private static func parsed(_ head: HTTPHead, _ body: Data) -> Request? {
        guard let method = HTTPRequest.Method(rawValue: head.method), head.target.hasPrefix("/") else { return nil }
        var made = HTTPRequest(method: method, scheme: "https", authority: nil, path: head.target)
        for field in head.fields {
            if made.authority == nil, field.name.lowercased() == "host" {
                made.authority = field.value
            } else if let name = HTTPTypes.HTTPField.Name(field.name) {
                made.headerFields.append(HTTPTypes.HTTPField(name: name, value: field.value))
            }
        }
        return Request(head: made, body: RequestBody(buffer: ByteBuffer(bytes: body)))
    }

    // Every answer carries the page's policy, and an API's body is JSON.
    private static func check(_ response: Response, _ body: Data) {
        guard statuses.contains(response.status.code) else {
            fatalError("tailnet-http: an answer of \(response.status.code)")
        }
        guard response.headers[.contentSecurityPolicy]?.hasPrefix("default-src 'none'") == true,
            response.headers[.cacheControl] != nil
        else { fatalError("tailnet-http: an answer without its policy") }
        let type = response.headers[.contentType] ?? ""
        if type.contains("json"), !type.contains("manifest"), !body.isEmpty,
            (try? JSONSerialization.jsonObject(with: body)) == nil
        {
            fatalError("tailnet-http: a JSON answer that isn't JSON")
        }
    }

    private final class Collector: ResponseBodyWriter {
        private(set) var data = Data()

        func write(_ buffer: ByteBuffer) async throws { data.append(contentsOf: buffer.readableBytesView) }
        func finish(_ trailingHeaders: HTTPFields?) async throws {}
    }

    static func seed(_ label: String, session: Bool, _ text: String) -> FuzzSeed {
        FuzzSeed(label, [session ? 1 : 0] + Array(text.utf8))
    }

    static let base64 = "AAECAwQFBgcICQoLDA0ODw"
    // RFC 8291's example user agent key.
    static let userAgentKey = "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"

    static let seeds: [FuzzSeed] = [
        seed(
            "page", session: false,
            """
            GET /approve/apr-0123456789ab
            Host: studio.tail1234.ts.net:7332


            """),
        seed(
            "file", session: false,
            """
            GET /app/app.js
            Host: Studio.tail1234.ts.net:7332


            """),
        seed(
            "session", session: false,
            """
            GET /v1/session
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332


            """),
        seed(
            "machines-forged-cookie", session: false,
            """
            GET /v1/machines
            Host: studio.tail1234.ts.net:7332
            Cookie: theme=dark; __Host-osm=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA


            """),
        seed(
            "passkey-options", session: false,
            """
            POST /v1/passkeys/options
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"code":"AAAAAAAAAAAAAAAAAAAAAA"}
            """),
        seed(
            "registration", session: false,
            """
            POST /v1/passkeys
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"ticket":"\(base64)","code":"AAAAAAAAAAAAAAAAAAAAAA","name":"iPhone",\
            "credential":{"id":"BwcHBwcHBwcHBwcHBwcHBw","rawId":"BwcHBwcHBwcHBwcHBwcHBw","type":"public-key",\
            "clientExtensionResults":{},"response":{"clientDataJSON":"\(base64)","authenticatorData":"\(base64)",\
            "publicKey":"\(base64)"}}}
            """),
        seed(
            "sign-in", session: false,
            """
            POST /v1/session
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json; charset=utf-8

            {"ticket":"\(base64)","credential":{"id":"BwcHBwcHBwcHBwcHBwcHBw","rawId":"BwcHBwcHBwcHBwcHBwcHBw",\
            "type":"public-key","clientExtensionResults":{},"response":{"clientDataJSON":"\(base64)",\
            "authenticatorData":"\(base64)","signature":"\(base64)"}}}
            """),
        seed(
            "sign-out", session: true,
            """
            DELETE /v1/session
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332


            """),
        seed(
            "rebound-host", session: true,
            """
            POST /v1/questions/apr-0123456789ab/answer
            Host: attacker.example:7332
            Origin: https://attacker.example:7332
            Content-Type: application/json

            {"digest":"d","decision":{"isAllowed":true}}
            """),
        seed(
            "cross-site", session: true,
            """
            POST /v1/machines/dev/shutdown
            Host: studio.tail1234.ts.net:7332
            Origin: https://attacker.example


            """),
        seed(
            "machines", session: true,
            """
            GET /v1/machines?cursor=
            Host: studio.tail1234.ts.net:7332


            """),
        seed(
            "questions", session: true,
            """
            GET /v1/questions
            Host: studio.tail1234.ts.net:7332


            """),
        seed(
            "answer", session: true,
            """
            POST /v1/questions/apr-0123456789ab/answer
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"digest":"\(base64)","decision":{"isAllowed":true,"duration":"24h"}}
            """),
        seed(
            "confirmation", session: true,
            """
            POST /v1/confirmations
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"ticket":"\(base64)","credential":{"id":"BwcHBwcHBwcHBwcHBwcHBw","rawId":"BwcHBwcHBwcHBwcHBwcHBw",\
            "type":"public-key","clientExtensionResults":{},"response":{"clientDataJSON":"\(base64)",\
            "authenticatorData":"\(base64)","signature":"\(base64)"}}}
            """),
        seed(
            "force-stop", session: true,
            """
            POST /v1/machines/dev/force-stop
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Idempotency-Key: "0B5C6A2E-4D1F-4C83-9D2B-7A1E5F3C9B10"


            """),
        seed(
            "view", session: true,
            """
            POST /v1/machines/dev/views
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332


            """),
        seed(
            "subscribe", session: true,
            """
            POST /v1/push-subscriptions
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"endpoint":"https://web.push.apple.com/QGuQ","expirationTime":null,"keys":{"p256dh":"\(userAgentKey)",\
            "auth":"BTBZMqHH6r4Tts7J_aSIgg"}}
            """),
        seed(
            "unsubscribe", session: true,
            """
            DELETE /v1/push-subscriptions/\(base64)
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332


            """),
        seed(
            "authorization", session: true,
            """
            POST /v1/authorizations
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"query":"\(query)"}
            """),
        seed(
            "authorization-continue", session: true,
            """
            POST /v1/authorizations/req-begun/answer
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"continues":true,"profile":"full"}
            """),
        seed(
            "authorization-cancel", session: true,
            """
            POST /v1/authorizations/req-begun/answer
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"continues":false}
            """),
        seed(
            "authorization-continue-no-session", session: false,
            """
            POST /v1/authorizations/req-begun/answer
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"continues":true,"profile":"full"}
            """),
        seed(
            "pairing", session: true,
            """
            POST /v1/pairings
            Host: studio.tail1234.ts.net:7332
            Origin: https://studio.tail1234.ts.net:7332
            Content-Type: application/json

            {"method":"scan"}
            """),
    ]
}
