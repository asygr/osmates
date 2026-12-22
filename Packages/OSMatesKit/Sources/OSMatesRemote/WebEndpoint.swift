import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// The browser's pages and `/v1/web/*` at one tailnet name, without sockets; a passkey is a device (ADR-0174).
public final class WebEndpoint: TailnetEndpoint, Sendable {
    public let site: TailnetName
    private let macName: String
    private let gate: WebGate
    private let passkeys: PasskeySignIn
    let requests: any RemoteDeviceRequests
    private let service: any RemotePasskeyHelperService
    private let sessions: WebSessions
    private let signer: (any PushSigner)?
    // A machine's view: the worker's socket osmatesd hands over, read and written as view messages.
    private let views: (any RemoteViewOpener)?
    private let viewChannel: (@Sendable (FileHandle) -> any ViewChannel)?
    private let activity: @Sendable () -> Void
    private let unauthenticated: RateLimit
    // Each passkey's control requests under way, one at a time for a machine and kind.
    let underWay = Mutex<[RemoteDeviceID: EventRequestsUnderWay]>([:])
    // A control request whose answer takes longer goes as a stream, so the browser's wait never times out.
    let answerWait: Duration
    // The authorization endpoint for cloud clients (ADR-0194).
    private let authorizer: CloudAuthorizer?

    public init(
        site: TailnetName, macName: String, requests: any RemoteDeviceRequests,
        service: any RemotePasskeyHelperService, sessions: WebSessions, signer: (any PushSigner)?,
        views: (any RemoteViewOpener)? = nil, viewChannel: (@Sendable (FileHandle) -> any ViewChannel)? = nil,
        authorizer: CloudAuthorizer? = nil, activity: @escaping @Sendable () -> Void = {},
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now }, answerWait: Duration = .seconds(10)
    ) {
        self.site = site
        self.macName = macName
        gate = WebGate(site: site)
        passkeys = PasskeySignIn(site: site, macName: macName, service: service, sessions: sessions)
        self.requests = requests
        self.service = service
        self.sessions = sessions
        self.signer = signer
        self.views = viewChannel == nil ? nil : views
        self.viewChannel = views == nil ? nil : viewChannel
        self.activity = activity
        self.answerWait = answerWait
        self.authorizer = authorizer
        unauthenticated = RateLimit(perSecond: TailnetListener.unauthenticatedPerSecond, clock: clock)
    }

    // MARK: - Before the body

    public func screen(_ head: HTTPHead) -> HTTPAnswer? {
        (gate.hostRefusal(of: head) ?? Self.methodRefusal(of: head) ?? gate.originRefusal(of: head)
            ?? Self.bodyRefusal(of: head)).map(Self.answer)
    }

    private static func methodRefusal(of head: HTTPHead) -> WebRefusal? {
        ["GET", "POST"].contains(head.method) ? nil : WebRefusal(405, "Not a method this takes.")
    }

    private static func bodyRefusal(of head: HTTPHead) -> WebRefusal? {
        guard head.method == "POST" else { return nil }
        guard head.value("Content-Type")?.lowercased().hasPrefix("application/json") == true else {
            return WebRefusal(415, "A request's body is JSON.")
        }
        if let length = head.value("Content-Length").flatMap(Int.init), length > TailnetListener.maximumBody {
            return WebRefusal(413, "The request is too large.")
        }
        return nil
    }

    // MARK: - Routes

    public func respond(to head: HTTPHead, body: Data, peer: String) async -> HTTPReply {
        guard head.method == "POST", Self.controlPaths.contains(head.path) else {
            return .answer(await answer(head, body: body))
        }
        return streamed(head, body: body)
    }

    // A request without a live session counts against the limit, whatever cookie it sends.
    func answer(_ head: HTTPHead, body: Data) async -> HTTPAnswer {
        let path = head.path
        let cookie = WebGate.cookie(in: head)
        let signedIn = await sessions.session(cookie)
        guard signedIn != nil || unauthenticated.admit() else { return Self.error(429, "Too many requests.") }
        if head.method == "GET", let page = WebPages.page(path, site: site) {
            return page
        }
        switch (head.method, path) {
        case ("POST", "/v1/web/passkeys/options"): return await passkeyOptions(body)
        case ("POST", "/v1/web/passkeys"): return await addPasskey(body)
        case ("POST", "/v1/web/session/options"): return await signInOptions()
        case ("POST", "/v1/web/session"): return await signIn(body)
        case ("GET", "/v1/web/me"):
            return Self.json(
                Me(
                    signedIn: signedIn != nil, mac: macName, push: signer != nil, view: views != nil,
                    cloud: authorizer != nil))
        default: break
        }
        guard let passkey = signedIn else { return Self.error(401, "Sign in with your passkey.") }
        activity()
        switch (head.method, path) {
        case ("POST", "/v1/web/session/end"):
            await sessions.end(cookie)
            return Self.json(["signedIn": false], cookie: "")
        case ("GET", "/v1/web/machines"): return await machines(as: passkey)
        case ("GET", "/v1/web/questions"): return await questions(as: passkey)
        case ("GET", "/v1/web/push"): return pushKey()
        case ("POST", "/v1/web/push"): return await subscribe(body, as: passkey)
        case ("POST", "/v1/web/push/remove"): return await unsubscribe(body, as: passkey)
        case ("GET", Self.viewPath): return viewRefusal(head)
        case ("POST", _) where Self.controlPaths.contains(path): return await perform(path, body, as: passkey)
        case ("POST", "/v1/web/oauth/request"): return await authorizationRequest(body, as: passkey)
        case ("POST", "/v1/web/oauth/answer"): return await authorizationAnswer(body, as: passkey)
        case ("POST", "/v1/web/oauth/poll"): return await authorizationPoll(body, as: passkey)
        case ("POST", _) where path.hasPrefix("/v1/web/questions/"):
            return await answerQuestion(String(path.dropFirst("/v1/web/questions/".count)), body, as: passkey)
        default:
            return Self.error(404, "Nothing is here.")
        }
    }

    // The page knows whether it is signed in, and what this Mac offers.
    struct Me: Encodable {
        var signedIn: Bool
        var mac: String
        var push: Bool
        var view: Bool
        var cloud: Bool
    }

    // MARK: Cloud clients

    struct QueryBody: Decodable {
        var query: String
    }

    struct ConsentBody: Decodable {
        var request: String
        var allow: Bool
        var profile: String?
    }

    struct StepAnswer: Encodable {
        var ask: CloudAuthorizer.Ask?
        var redirect: String?
        var waiting: Bool?
    }

    struct RequestBody: Decodable {
        var request: String
    }

    // The client's query as the page found it after `?`, for the signed-in passkey.
    private func authorizationRequest(_ body: Data, as passkey: RemoteDeviceID) async -> HTTPAnswer {
        guard let authorizer else { return Self.error(503, "This Mac serves no cloud clients.") }
        guard let request = Self.decode(QueryBody.self, body), request.query.utf8.count <= OAuthForm.maximumLength
        else { return Self.error(400, "That isn't a client's request.") }
        return Self.answer(await authorizer.begin(query: request.query, as: passkey))
    }

    // The page's Continue or Don't Allow; the Mac's answer to a Continue comes by polling.
    private func authorizationAnswer(_ body: Data, as passkey: RemoteDeviceID) async -> HTTPAnswer {
        guard let authorizer else { return Self.error(503, "This Mac serves no cloud clients.") }
        guard let request = Self.decode(ConsentBody.self, body),
            let profile = AgentProfile(rawValue: request.profile ?? AgentProfile.operator.rawValue)
        else { return Self.error(400, "That isn't an answer to a client's request.") }
        return Self.answer(
            await authorizer.answer(request.request, allow: request.allow, profile: profile, as: passkey))
    }

    // Until the Mac answers a Continue.
    private func authorizationPoll(_ body: Data, as passkey: RemoteDeviceID) async -> HTTPAnswer {
        guard let authorizer else { return Self.error(503, "This Mac serves no cloud clients.") }
        guard let request = Self.decode(RequestBody.self, body) else {
            return Self.error(400, "That isn't a client's request.")
        }
        return Self.answer(await authorizer.poll(request.request, as: passkey))
    }

    static func answer(_ step: CloudAuthorizer.Step) -> HTTPAnswer {
        switch step {
        case .ask(let ask): json(StepAnswer(ask: ask))
        case .redirect(let url): json(StepAnswer(redirect: url))
        case .waiting: json(StepAnswer(waiting: true))
        case .refused(let reason): error(400, reason)
        }
    }

    // MARK: Passkeys

    private func passkeyOptions(_ body: Data) async -> HTTPAnswer {
        guard let request = Self.decode(PasskeySignIn.Link.self, body) else {
            return Self.answer(PasskeySignIn.notALink)
        }
        do {
            return Self.json(try await passkeys.creationOptions(for: request))
        } catch {
            return Self.answer(error)
        }
    }

    private func addPasskey(_ body: Data) async -> HTTPAnswer {
        guard let request = Self.decode(PasskeySignIn.Registration.self, body) else {
            return Self.answer(PasskeySignIn.notARegistration)
        }
        do {
            return Self.json(["signedIn": true], cookie: try await passkeys.add(request))
        } catch {
            return Self.answer(error)
        }
    }

    private func signInOptions() async -> HTTPAnswer {
        Self.json(await passkeys.requestOptions())
    }

    private func signIn(_ body: Data) async -> HTTPAnswer {
        guard let request = Self.decode(PasskeySignIn.Assertion.self, body) else {
            return Self.answer(PasskeySignIn.notAnAssertion)
        }
        do {
            let cookie = try await passkeys.signIn(request)
            activity()
            return Self.json(["signedIn": true], cookie: cookie)
        } catch {
            return Self.answer(error)
        }
    }

    // MARK: The person's machines and questions

    private func machines(as passkey: RemoteDeviceID) async -> HTTPAnswer {
        do {
            let listed = try await requests.machines(as: passkey)
            return Self.json(listed.map(WebMachine.init))
        } catch {
            return Self.error(503, Self.message(error))
        }
    }

    private func questions(as passkey: RemoteDeviceID) async -> HTTPAnswer {
        do {
            let all = try await requests.questions(as: passkey, after: nil, waiting: .zero)
            return Self.json(
                all.filter { $0.state == .pending }.sorted { $0.sequence < $1.sequence }.map(WebQuestion.init))
        } catch {
            return Self.error(503, Self.message(error))
        }
    }

    struct AnswerBody: Decodable {
        var allow: Bool
        var duration: GrantDuration?
    }

    // Allow grants what the question asks, for the time chosen among those it offers; Don't Allow refuses it all.
    private func answerQuestion(_ name: String, _ body: Data, as passkey: RemoteDeviceID) async -> HTTPAnswer {
        guard let id = ApprovalID(name), let request = Self.decode(AnswerBody.self, body) else {
            return Self.error(400, "That isn't a question's answer.")
        }
        do {
            let all = try await requests.questions(as: passkey, after: nil, waiting: .zero)
            guard let question = all.first(where: { $0.id == id }), question.state == .pending else {
                return Self.error(404, "This question was answered or has expired.")
            }
            let answer: ApprovalAnswer
            if request.allow {
                if let duration = request.duration, !question.durations.contains(duration) {
                    return Self.error(400, "This question doesn't offer that time.")
                }
                let scopes: Set<AgentScope> = if case .grant(let grant) = question.subject { grant.needed } else { [] }
                answer = question.allowing(scopes: scopes, duration: request.duration ?? question.durations.first)
            } else {
                answer = .deny
            }
            try await requests.answer(id, with: answer, as: passkey)
            return Self.json(["answered": true])
        } catch {
            return Self.error(409, Self.message(error))
        }
    }

    // MARK: Web Push

    private func pushKey() -> HTTPAnswer {
        guard let signer, let key = try? signer.publicKey() else {
            return Self.error(503, "Notifications aren't available: the login keychain didn't give the key.")
        }
        return Self.json(["key": Base64URL.encode(key)])
    }

    struct SubscriptionBody: Decodable {
        struct Keys: Decodable {
            var p256dh: String
            var auth: String
        }
        var endpoint: String
        var keys: Keys
    }

    private func subscribe(_ body: Data, as passkey: RemoteDeviceID) async -> HTTPAnswer {
        guard let request = Self.decode(SubscriptionBody.self, body),
            let p256dh = Base64URL.decode(request.keys.p256dh), let auth = Base64URL.decode(request.keys.auth),
            let subscription = PushSubscription(endpoint: request.endpoint, p256dh: p256dh, auth: auth, addedAt: .now)
        else { return Self.error(400, "This browser's push service isn't one this Mac sends to.") }
        do {
            try await service.addPushSubscription(subscription, for: passkey)
            return Self.json(["push": true])
        } catch {
            return Self.error(503, Self.message(error))
        }
    }

    struct EndpointBody: Decodable {
        var endpoint: String
    }

    private func unsubscribe(_ body: Data, as passkey: RemoteDeviceID) async -> HTTPAnswer {
        guard let request = Self.decode(EndpointBody.self, body) else { return Self.error(400, "Not a subscription.") }
        do {
            try await service.removePushSubscription(request.endpoint, for: passkey)
            return Self.json(["push": false])
        } catch {
            return Self.error(503, Self.message(error))
        }
    }

    // MARK: Views

    static let viewPath = "/v1/web/view"

    // A signed-in browser's view: its passkey, the machine it names and the session that holds it.
    struct ViewTicket: Hashable, Sendable {
        let passkey: RemoteDeviceID
        let machine: String
        let cookie: String
    }

    // A view's WebSocket upgrade: the name, this origin, a live session and one machine. Nil leaves the request to
    // `answer`, whose status says why.
    func admitView(_ head: HTTPHead) async -> ViewTicket? {
        guard views != nil, head.method == "GET", head.path == Self.viewPath, screen(head) == nil,
            head.values("Origin") == [gate.origin], let machine = Self.viewMachine(of: head.target),
            let cookie = WebGate.cookie(in: head), let passkey = await sessions.session(cookie)
        else { return nil }
        return ViewTicket(passkey: passkey, machine: machine, cookie: cookie)
    }

    // `/v1/web/view` becomes a WebSocket only for a signed-in page of this origin.
    public func upgrade(_ head: HTTPHead) async -> (@Sendable (any DeviceChannel) async -> Void)? {
        guard let ticket = await admitView(head) else { return nil }
        return { await self.serveView(ticket, on: $0) }
    }

    // The upgrade `admitView` didn't take, or a GET that asked for none.
    private func viewRefusal(_ head: HTTPHead) -> HTTPAnswer {
        guard views != nil else { return Self.error(503, "This Mac serves no views.") }
        guard head.values("Origin") == [gate.origin] else { return Self.error(403, "Not this page's origin.") }
        guard Self.viewMachine(of: head.target) != nil else { return Self.error(400, "That isn't a machine to view.") }
        var answer = Self.error(426, "A view opens as a WebSocket.")
        answer.fields.append(HTTPField("Upgrade", "websocket"))
        return answer
    }

    // One `machine` of 1 to 256 bytes, and nothing else in the query.
    static func viewMachine(of target: String) -> String? {
        guard let components = URLComponents(string: target), components.path == viewPath,
            let items = components.queryItems, items.count == 1, items[0].name == "machine",
            let machine = items[0].value, (1...RemoteMachine.maximumReference).contains(machine.utf8.count)
        else { return nil }
        return machine
    }

    struct ViewOpening: Codable, Hashable {
        var opened: Bool?
        var error: String?
    }

    // osmatesd opens the view as the session's passkey. One text frame says `opened` or the error, as the API words
    // it, then the view's messages go both ways through the relay a paired Mac's take. The session's end, at Sign Out,
    // with its passkey, after its 12 hours or with the listener, ends the view as no longer allowed.
    func serveView(_ ticket: ViewTicket, on channel: any DeviceChannel) async {
        guard let views, let viewChannel else {
            return await refuseView("This Mac serves no views.", on: channel)
        }
        let (sessionEnded, ending) = AsyncStream.makeStream(of: Void.self)
        guard let hold = await sessions.hold(ticket.cookie, ended: { ending.finish() }) else {
            return await refuseView("Sign in with your passkey.", on: channel)
        }
        let socket: FileHandle
        do {
            socket = try await views.openView(of: ticket.machine, as: ticket.passkey)
        } catch {
            await sessions.release(hold.view, of: ticket.cookie)
            return await refuseView(Self.message(error), on: channel)
        }
        activity()
        let worker = viewChannel(socket)
        await channel.send(Self.encoded(ViewOpening(opened: true)))
        let relay = ViewRelay(activity: activity)
        let reader = StreamReader(channel)
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await relay.host(channel, reader: reader, worker: worker)
                return false
            }
            group.addTask {
                for await _ in sessionEnded {}
                return !Task.isCancelled
            }
            group.addTask {
                try? await Task.sleep(for: hold.left)
                return !Task.isCancelled
            }
            if await group.next() == true {
                await channel.send(binary: ViewMessage.ended(.notAllowed).encoded)
                worker.close()
                await channel.close(.normal)
            }
            ending.finish()
            group.cancelAll()
        }
        await sessions.release(hold.view, of: ticket.cookie)
    }

    private func refuseView(_ message: String, on channel: any DeviceChannel) async {
        await channel.send(Self.encoded(ViewOpening(error: message)))
        await channel.close(DeviceClose(code: 4000, reason: message))
    }

    // MARK: - Sessions held for the helper

    public func keep(open: Set<RemoteSessionID>, detached: [RemoteDetachedSession], sequence: UInt64) async {}

    public func sweep() async {
        await sessions.sweep()
    }

    public func drain() async -> [RemoteDetachedSession] { [] }

    public func closeAll() async {}

    // MARK: - Answers

    static func decode<Value: Decodable>(_ type: Value.Type, _ body: Data) -> Value? {
        guard body.count <= TailnetListener.maximumBody else { return nil }
        return try? JSONDecoder().decode(type, from: body)
    }

    static func encoded(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)) ?? Data("{}".utf8)
    }

    // The API's answers are never cached; `cookie` sets the session, and an empty one ends it.
    static func json(_ value: some Encodable, status: Int = 200, cookie: String? = nil) -> HTTPAnswer {
        var fields = WebHeaders.fields(type: "application/json")
        if let cookie { fields.append(WebGate.setCookie(cookie)) }
        return HTTPAnswer(status: status, fields: fields, body: encoded(value))
    }

    static func error(_ status: Int, _ message: String) -> HTTPAnswer {
        json(["error": message], status: status)
    }

    static func answer(_ refusal: WebRefusal) -> HTTPAnswer {
        error(refusal.status, refusal.message)
    }

    struct Refusal: Encodable {
        var error: String
        // ServiceError's code, which the page reads for a snapshot that changed.
        var code: String?
    }

    static func refused(_ error: any Error) -> HTTPAnswer {
        json(Refusal(error: message(error), code: (error as? ServiceError)?.encodedCase.rawValue), status: 409)
    }

    static func message(_ error: any Error) -> String {
        WebRefusal.message(error)
    }
}
