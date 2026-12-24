import Foundation
import HTTPTypes
import OSMatesBrowserPage
import OSMatesExpectations
import OSMatesRemoteAPI
import OSMatesScreenWire
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication
@testable import OSMatesDomain
@testable import OSMatesRemote

// A browser at the tailnet name: the gate, the page, its passkey and session, and what osmatesd then lets it do
// (docs/remote-protocol.md section 12, ADR-0278).
@Suite(.timeLimit(.minutes(1))) struct BrowserSiteTests {
    let mac: BrowserMac
    let authenticator = WebAuthenticator()

    init() throws { mac = try BrowserMac() }

    // MARK: - The gate

    @Test func onlyThisNameAndThisPageAreServed() async throws {
        let browser = mac.browser()
        for host in ["studio.tail1234.ts.net", "evil.example:7332", "100.101.102.103:7332", ""] {
            let answer = try await browser.send(browser.request(.get, "/", host: host))
            #expect(answer.status == 421, "\(host)")
        }
        for method in [HTTPRequest.Method.post, .put, .patch, .delete] {
            for origin in [nil, "https://evil.example", "null", BrowserMac.origin + "/"] {
                let answer = try await browser.send(browser.request(method, "/v1/session/options", origin: origin))
                #expect(answer.status == 400, "\(method) \(origin ?? "no origin")")
            }
        }
        #expect(try await browser.send(browser.request(.get, "/", origin: nil)).status == 200)
        #expect(try await browser.send(browser.request(.get, "/", origin: "https://evil.example")).status == 400)
    }

    // MARK: - The page

    @Test func thePageComesWithAPolicyThatRunsItsOwnFilesAlone() async throws {
        let browser = mac.browser()
        let app = BrowserMac.origin + "/app/"
        for path in ["/", "/passkeys/new", "/oauth/authorize?a=b", "/approve/apr-0123456789ab", "/view/abc"] {
            let answer = try await browser.send(browser.request(.get, path, origin: nil))
            #expect(answer.status == 200 && answer.body == Data(BrowserPage.document.bytes), "\(path)")
            #expect(answer.fields[.contentType] == "text/html; charset=utf-8")
        }
        for path in BrowserPage.files.keys {
            let answer = try await browser.send(browser.request(.get, path, origin: nil))
            #expect(answer.status == 200 && !answer.body.isEmpty, "\(path)")
        }
        for path in ["/", "/app/app.js", "/hello", "/v1/machines", "/nothing"] {
            let answer = try await browser.send(browser.request(.get, path, origin: nil))
            let policy = try #require(answer.fields[.contentSecurityPolicy])
            #expect(policy.hasPrefix("default-src 'none'; script-src \(app); style-src \(app); "), "\(path)")
            for rule in [
                "frame-ancestors 'none'", "base-uri 'none'", "require-trusted-types-for 'script'",
                "connect-src 'self' wss://\(BrowserMac.host);",
            ] { #expect(policy.contains(rule), "\(path) \(rule)") }
            #expect(!policy.contains("unsafe") && !policy.contains("data:"))
            #expect(answer.fields[.cacheControl] == "no-store" && answer.fields[.xContentTypeOptions] == "nosniff")
        }
        for path in ["/view", "/view/", "/view/a/b", "/app/", "/app/nothing.js", "/app.js", "/mcp"] {
            #expect(try await browser.send(browser.request(.get, path, origin: nil)).status == 404, "\(path)")
        }
        #expect(try await browser.send(browser.request(.post, "/")).status == 405)
        let head = try await browser.send(browser.request(.head, "/app/app.js", origin: nil))
        #expect(head.status == 200 && head.body.isEmpty)
    }

    // MARK: - Passkeys and sessions

    @Test func aLinksCodeAddsAPasskeyAndSignsTheBrowserIn() async throws {
        var browser = mac.browser()
        let code = PasskeyInvite.makeCode()
        let options = try await browser.send(.post, "/v1/passkeys/options", ["code": code])
        #expect(options.status == 200)
        let publicKey = try #require(options.json["publicKey"] as? [String: Any])
        #expect((publicKey["rp"] as? [String: String])?["id"] == BrowserMac.name.rawValue)
        #expect((publicKey["authenticatorSelection"] as? [String: Any])?["userVerification"] as? String == "required")
        #expect((publicKey["pubKeyCredParams"] as? [[String: Any]])?.map { $0["alg"] as? Int } == [-7])

        let added = try await browser.send(.post, "/v1/passkeys", authenticator.create(options.json, code: code))
        #expect(added.status == 200 && added.json["isSignedIn"] as? Bool == true, "\(added.json)")
        let cookie = try #require(added.fields[.setCookie])
        #expect(cookie.hasPrefix("__Host-osm="))
        #expect(cookie.hasSuffix("; Secure; HttpOnly; SameSite=Strict; Path=/; Max-Age=43200"))
        #expect(mac.helper.registrations.map(\.code) == [code])
        #expect(mac.helper.registrations.first?.credential == authenticator.credential)
        #expect(try await browser.send(.get, "/v1/session").json["isSignedIn"] as? Bool == true)

        var again = mac.browser()
        let repeated = try await again.send(.post, "/v1/passkeys", authenticator.create(options.json, code: code))
        #expect(repeated.status == 410 && repeated.problem == "ticketExpired")
        #expect(try await again.send(.post, "/v1/passkeys/options", ["code": "short"]).problem != nil)
        mac.helper.refuse(.deviceNotAllowed("the link was used"))
        let used = try await again.send(.post, "/v1/passkeys/options", ["code": code])
        let refused = try await again.send(.post, "/v1/passkeys", authenticator.create(used.json, code: code))
        #expect(refused.status == 409 && refused.problem == "inviteInvalid" && again.cookie == nil)
    }

    @Test func aSignInVerifiesThePasskeyAndOsmatesdTakesItsCounter() async throws {
        mac.know([authenticator])
        var browser = mac.browser()
        #expect(try await browser.send(.get, "/v1/machines").problem == "signInNeeded")
        #expect(try await browser.send(.get, "/v1/session").json["isSignedIn"] as? Bool == false)
        var counted = authenticator
        counted.count = 3
        let options = try await browser.send(.post, "/v1/session/options")
        let publicKey = try #require(options.json["publicKey"] as? [String: Any])
        #expect(publicKey["allowCredentials"] == nil, "no credential's ID goes to a browser that hasn't signed in")
        #expect(publicKey["userVerification"] as? String == "required")
        #expect(try await browser.send(.post, "/v1/session", counted.get(options.json)).status == 200)
        #expect(mac.helper.signIns.map(\.1) == [3])
        let machines = try await browser.send(.get, "/v1/machines")
        #expect(machines.status == 200 && (machines.json["items"] as? [Any])?.isEmpty == true, "\(machines.json)")

        // A signature by another key, or a counter osmatesd refuses, signs nobody in.
        var stranger = mac.browser()
        let other = try await stranger.send(.post, "/v1/session/options").json
        let forged = try WebAuthenticator().get(other)
        #expect(try await stranger.send(.post, "/v1/session", forged).problem == "passkeyInvalid")
        mac.helper.refuse(.deviceNotAllowed("the counter went back"))
        let third = try await stranger.send(.post, "/v1/session/options").json
        #expect(try await stranger.send(.post, "/v1/session", counted.get(third)).problem == "passkeyInvalid")
        #expect(stranger.cookie == nil)

        #expect(try await browser.send(.delete, "/v1/session").status == 204)
        #expect(try await browser.send(.get, "/v1/machines").problem == "signInNeeded")
    }

    @Test func aRemovedPasskeyReadsNothingMoreEvenBeforeTheHelperKnows() async throws {
        mac.know([authenticator])
        var browser = mac.browser(authenticator)
        #expect(try await browser.send(.get, "/v1/machines").status == 200)
        mac.access.passkeys(are: [])
        #expect(try await browser.send(.get, "/v1/machines").status == 401)
        mac.know([])
        #expect(try await browser.send(.get, "/v1/session").json["isSignedIn"] as? Bool == false)
    }

    // MARK: - Who may call what

    @Test func aBrowserHasTheOperationsTheDocumentGivesItAndNoOthers() async throws {
        mac.know([authenticator])
        // Each request a second after the last, or the rate would answer.
        let clock = Shared(ContinuousClock.now)
        let site = try BrowserSite(
            BrowserMac.name, macName: "Studio", service: mac.helper, calls: mac.daemon, sessions: mac.sessions,
            push: FakePushSigner(),
            rates: RemoteRequestRates(clock: {
                clock.withLock {
                    $0 += .seconds(1)
                    return $0
                }
            }))
        for operation in try RemoteAPITests.operations() where operation.id != "streamEvents" {
            let rule = try #require(OperationRule.all[operation.id])
            let session = mac.sessions.open(authenticator.id, from: "100.64.0.9")
            for cookie in [nil, session.cookie] {
                let browser = BrowserMac.Browser(site: site, cookie: cookie)
                let answer = try await browser.send(
                    browser.request(operation.method, operation.path, body: Data("{}".utf8)))
                let mayCall = rule.allows(cookie == nil ? .anyone : .browser) && rule.allows(.browser)
                let refusals = ["signInNeeded", "callerNotAllowed"]
                #expect(
                    refusals.contains(answer.problem ?? "") != mayCall,
                    "\(operation.id) \(cookie == nil ? "signed out" : "signed in"): \(answer.status) \(answer.json)")
                #expect(answer.status != 500 && answer.status != 403, "\(operation.id)")
            }
        }
    }

    @Test func requestsWithoutASessionAreLimitedWhateverCookieTheySend() async throws {
        let mac = try BrowserMac(rates: RemoteRequestRates(clock: { [now = ContinuousClock.now] in now }))
        mac.know([authenticator])
        var stranger = mac.browser()
        stranger.cookie = Base64URL.encode(Data(count: 32))
        for _ in 0..<20 { #expect(try await stranger.send(.get, "/v1/session").status == 200) }
        #expect(try await stranger.send(.get, "/v1/session").status == 429)
        var signedIn = mac.browser(authenticator)
        #expect(try await signedIn.send(.get, "/v1/session").status == 200)
    }

    // MARK: - Confirming

    @Test func aRiskyRequestRunsOnceForEachUseOfThePasskey() async throws {
        mac.know([authenticator])
        var browser = mac.browser(authenticator)
        var other = mac.browser(authenticator)
        let path = "/v1/machines/dev/force-stop"
        let key = UUID().uuidString

        let asked = try await browser.send(.post, path, key: key)
        #expect(asked.status == 401 && asked.problem == "confirmationRequired")
        let confirmation = try #require(asked.json["confirmation"] as? [String: Any])
        let publicKey = try #require(confirmation["publicKey"] as? [String: Any])
        #expect(publicKey["userVerification"] as? String == "required")
        #expect((publicKey["allowCredentials"] as? [Any])?.count == 1)
        let signed = try authenticator.get(confirmation)
        #expect(try await other.send(.post, "/v1/confirmations", signed).problem == "ticketExpired", "another session")
        #expect(try await browser.send(.post, "/v1/confirmations", signed).status == 204)
        #expect(try await browser.send(.post, "/v1/confirmations", signed).problem == "ticketExpired", "once")

        // For this request alone, of this session.
        #expect(try await other.send(.post, path, key: key).problem == "confirmationRequired")
        #expect(
            try await browser.send(.post, "/v1/machines/prod/force-stop", key: key).problem == "confirmationRequired")
        #expect(try await browser.send(.post, path, key: key).problem == "noSuchMachine")
        #expect(try await browser.send(.post, path, key: UUID().uuidString).problem == "confirmationRequired")

        let again = try await browser.send(.post, path, key: UUID().uuidString)
        let next = try #require(again.json["confirmation"] as? [String: Any])
        let forged = try WebAuthenticator().get(next)
        #expect(try await browser.send(.post, "/v1/confirmations", forged).problem == "passkeyInvalid")
        #expect(
            try await browser.send(.post, "/v1/confirmations", authenticator.get(next)).problem == "ticketExpired",
            "a ticket has one try")
    }

    // MARK: - Web Push

    @Test func aBrowserSubscribesToItsPushServiceOnly() async throws {
        mac.know([authenticator])
        var browser = mac.browser(authenticator)
        let key = try await browser.send(.get, "/v1/push-subscriptions").json["publicKey"] as? String
        #expect(Base64URL.decode(key ?? "")?.count == 65)
        let keys = [
            "p256dh": "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4",
            "auth": "BTBZMqHH6r4Tts7J_aSIgg",
        ]
        let elsewhere = try await browser.send(
            .post, "/v1/push-subscriptions", ["endpoint": "https://evil.example/a", "keys": keys])
        #expect(elsewhere.status == 409 && elsewhere.problem == "pushServiceUnknown")
        let added = try await browser.send(
            .post, "/v1/push-subscriptions",
            ["endpoint": "https://web.push.apple.com/abc", "keys": keys, "expirationTime": NSNull()])
        let id = try #require(added.json["id"] as? String)
        #expect(added.status == 201 && mac.helper.subscriptions.map(\.1.id) == [id])
        #expect(try await browser.send(.delete, "/v1/push-subscriptions/\(id)").status == 204)
        #expect(mac.helper.removed.map(\.1) == [id] && mac.helper.removed.map(\.0) == [authenticator.id])
    }

    // MARK: - Cloud clients

    @Test func aCloudClientsRequestIsReadContinuedAndSentBack() async throws {
        let clients = FakeCloudClients()
        clients.answerConsents(with: .success("osc_code"))
        let url = "https://claude.ai/oauth/mcp-oauth-client-metadata"
        let document = Data(
            #"{"client_id":"\#(url)","client_name":"Claude","redirect_uris":["\#(CloudClientsWebTests.redirect)"]}"#
                .utf8)
        let mac = try BrowserMac(
            authorizer: CloudAuthorizer(
                site: BrowserMac.name, service: clients, documents: FakeClientDocuments([url: document]),
                enabled: { true }))
        mac.know([authenticator])
        var browser = mac.browser(authenticator)
        let asked = try await browser.send(.post, "/v1/authorizations", ["query": CloudClientsWebTests.query(url)])
        #expect(asked.status == 201 && asked.json["state"] as? String == "asks")
        #expect(asked.json["clientName"] as? String == "Claude" && asked.json["documentHost"] as? String == "claude.ai")
        #expect((asked.json["profiles"] as? [Any])?.count == AgentProfile.allCases.count)
        let path = "/v1/authorizations/\(try #require(asked.json["id"] as? String))"
        #expect(try await browser.send(.post, path + "/answer", ["continues": true, "profile": "full"]).status == 200)
        let done = try await browser.send(.get, path + "?wait=10")
        #expect((done.json["redirect"] as? String)?.hasPrefix(CloudClientsWebTests.redirect + "?code=osc_code") == true)
        #expect(clients.calls.consents.map(\.passkey) == [authenticator.id])

        let wrong = try await browser.send(.post, "/v1/authorizations", ["query": "client_id=nobody"])
        #expect(wrong.status == 409 && wrong.problem == "clientRequestInvalid")
        self.mac.know([authenticator])
        var off = self.mac.browser(authenticator)
        #expect(try await off.send(.post, "/v1/authorizations", ["query": ""]).problem == "cloudClientsOff")
    }

    // MARK: - The listener

    static func upgrade(_ path: String, cookie: String?, origin: String = BrowserMac.origin) -> String {
        "GET \(path) HTTP/1.1\r\nHost: \(BrowserMac.host)\r\nOrigin: \(origin)\r\n"
            + (cookie.map { "Cookie: __Host-osm=\($0)\r\n" } ?? "")
            + "Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n"
            + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Protocol: \(ScreenWire.subprotocol)\r\n\r\n"
    }

    @Test func aScreenOpensForTheSessionThatAskedAndEndsWithIt() async throws {
        mac.know([authenticator])
        let listener = try await BrowserListener(
            port: 0, security: .plain, site: mac.site, machineNetworks: [], admits: { _, _ in true })
        let page = try await LoopbackPeer.connected(to: listener.port)
        try await page.send("GET / HTTP/1.1\r\nHost: \(BrowserMac.host)\r\nConnection: close\r\n\r\n")
        let (text, closed) = await page.readUntilClosed()
        #expect(text.hasPrefix("HTTP/1.1 200") && closed)

        var browser = mac.browser(authenticator)
        let ticket = try await browser.send(.post, "/v1/machines/build-01/views")
        #expect(ticket.status == 201, "\(ticket.json)")
        let path = try #require(ticket.json["path"] as? String)
        let cookie = try #require(browser.cookie)
        for (other, origin) in [
            (nil, BrowserMac.origin), (cookie, "https://evil.example"),
            (mac.sessions.open(authenticator.id, from: "100.64.0.9").cookie, BrowserMac.origin),
        ] {
            let refused = try await WebSocketProbe(port: listener.port)
            try await refused.send(Data(Self.upgrade(path, cookie: other, origin: origin).utf8))
            #expect(try await !refused.head().hasPrefix("HTTP/1.1 101"))
        }
        let socket = try await WebSocketProbe(port: listener.port)
        try await socket.send(Data(Self.upgrade(path, cookie: cookie).utf8))
        #expect(try await socket.head().hasPrefix("HTTP/1.1 101"))
        #expect(mac.daemon.world.views.workers.count == 1)

        mac.know([])
        var frame = try await socket.frame()
        while frame.opcode == 9 { frame = try await socket.frame() }
        #expect(frame.opcode == 8)
        #expect(Array(frame.payload.prefix(2)) == [UInt8(ScreenClose.deviceRemoved.rawValue >> 8), 0xA1])
        await listener.close()
    }
}
