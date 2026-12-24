import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// The authorization endpoint on the tailnet page: a signed-in passkey's browser brings a client's request, the page
// shows who asks and where its code goes, and the Mac gives the last word (ADR-0194). A problem with the client or its
// redirect URI is shown and never redirected (RFC 6749 section 4.1.2.1); any later one goes back to the client with
// the issuer (RFC 9207).
public actor CloudAuthorizer {
    public enum Refusal: Error, Hashable, Sendable {
        case off
        // Shown on the page: the client or its redirect URI isn't one to send anything to, or the request is over.
        case invalid(String)
    }

    public enum Step: Hashable, Sendable {
        case asks
        case waitsForMac
        // The client's redirect, with a code or an error.
        case done(String)
    }

    // A request as the page reads it, as often as it asks.
    public struct Shown: Hashable, Sendable {
        public var id: String
        public var step: Step
        public var client: CloudClientFacts
    }

    private struct Request {
        let passkey: RemoteDeviceID
        let client: CloudClientFacts
        let redirectURI: String
        let redirectGiven: Bool
        // Nil for a request that goes back to its client with an error at once.
        let checked: OAuthAuthorization.Checked?
        let state: String?
        var step = Result<Step, Refusal>.success(.asks)
        var until: ContinuousClock.Instant
    }

    static let maximumRequests = 16
    // A metadata document is fetched again after this.
    static let documentKept: Duration = .seconds(5 * 60)
    static let expired = Refusal.invalid("This request ran out. Start again in the client.")

    private let site: TailnetName
    private let service: any CloudClientHelperService
    private let documents: any ClientDocumentSource
    private let enabled: @Sendable () async -> Bool
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let poll: Duration
    private var requests: [String: Request] = [:]
    private var fetched: [String: (data: Data, until: ContinuousClock.Instant)] = [:]

    public init(
        site: TailnetName, service: any CloudClientHelperService, documents: any ClientDocumentSource,
        enabled: @escaping @Sendable () async -> Bool, poll: Duration = .milliseconds(100),
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.site = site
        self.service = service
        self.documents = documents
        self.enabled = enabled
        self.poll = poll
        self.clock = clock
    }

    var issuer: String { CloudListener.issuer(site) }

    public func begin(query: String, as passkey: RemoteDeviceID) async throws(Refusal) -> Shown {
        guard await enabled() else { throw .off }
        let authorization: OAuthAuthorization
        do {
            authorization = try OAuthAuthorization(query: query)
        } catch {
            throw .invalid(error.reason)
        }
        let (registration, documentHost) = try await client(authorization.clientID)
        guard let redirect = authorization.redirect(among: registration.redirectURIs),
            let redirectHost = OAuthRedirect.host(of: redirect)
        else { throw .invalid("The redirect URI isn't one the client registered.") }
        let facts = CloudClientFacts(
            clientID: authorization.clientID, name: registration.name, redirectHost: redirectHost,
            documentHost: documentHost,
            localhostOnly: registration.redirectURIs.allSatisfy(OAuthRedirect.isLoopback))
        let until = clock() + CloudListener.requestLifetime
        switch authorization.check(resource: CloudListener.resource(site)) {
        case .failure(let error):
            let answer = OAuthAuthorization.answer(
                redirect, error: error, state: authorization.state, issuer: issuer)
            return try keep(
                Request(
                    passkey: passkey, client: facts, redirectURI: redirect, redirectGiven: true, checked: nil,
                    state: authorization.state, step: .success(.done(answer)), until: until))
        case .success(let checked):
            return try keep(
                Request(
                    passkey: passkey, client: facts, redirectURI: redirect,
                    redirectGiven: authorization.redirectURI != nil, checked: checked, state: authorization.state,
                    until: until))
        }
    }

    private func client(
        _ id: String
    ) async throws(Refusal) -> (registration: CloudRegistration, documentHost: String?) {
        if CloudClientRecord.isID(id) {
            guard let client = try? await service.cloudClient(id) else {
                throw .invalid("This Mac doesn't know the client. Add the connector again in the client.")
            }
            return (
                CloudRegistration(
                    name: client.name, redirectURIs: client.redirectURIs, authMethod: client.authMethod), nil
            )
        }
        guard ClientMetadataDocument.isDocumentURL(id) else {
            throw .invalid("The client_id isn't one this Mac takes.")
        }
        guard let data = try? await document(id) else {
            throw .invalid("The client's metadata document couldn't be read from its address.")
        }
        switch ClientMetadataDocument.client(data, url: id) {
        case .failure(let error): throw .invalid(error.reason)
        case .success(let found): return (found, URLComponents(string: id)?.host?.lowercased())
        }
    }

    private func keep(_ request: Request) throws(Refusal) -> Shown {
        let now = clock()
        requests = requests.filter { $0.value.until > now }
        if requests.count >= Self.maximumRequests {
            // One the Mac is asked about stays.
            let oldest = requests.filter { $0.value.step != .success(.waitsForMac) }
                .min { $0.value.until < $1.value.until }
            guard let oldest else { throw .invalid("Too many clients ask at once. Try again in a while.") }
            requests[oldest.key] = nil
        }
        let id = PasskeyInvite.makeCode()
        requests[id] = request
        return try shown(id, as: request.passkey)
    }

    private func shown(_ id: String, as passkey: RemoteDeviceID) throws(Refusal) -> Shown {
        guard let request = requests[id], request.passkey == passkey,
            request.until > clock() || request.step == .success(.waitsForMac)
        else { throw Self.expired }
        return Shown(id: id, step: try request.step.get(), client: request.client)
    }

    // Where the request stands, once the Mac answered or `wait` is over.
    public func request(_ id: String, as passkey: RemoteDeviceID, waiting wait: Duration) async throws(Refusal) -> Shown
    {
        let deadline = ContinuousClock.now + wait
        while true {
            let shown = try shown(id, as: passkey)
            guard shown.step == .waitsForMac, ContinuousClock.now < deadline,
                (try? await Task.sleep(for: poll)) != nil
            else { return shown }
        }
    }

    // Continue asks the Mac, and `request` says what it answered. Don't Allow on either side sends the client
    // access_denied. The same answer again changes nothing.
    public func answer(
        _ id: String, continues: Bool, profile: AgentProfile, as passkey: RemoteDeviceID
    ) async throws(Refusal) -> Shown {
        let shown = try shown(id, as: passkey)
        guard shown.step == .asks, let request = requests[id], let checked = request.checked else { return shown }
        guard continues else {
            requests[id]?.step = .success(denied(request, "The person didn't allow the client."))
            return try self.shown(id, as: passkey)
        }
        requests[id]?.step = .success(.waitsForMac)
        Task {
            let step = await self.consent(request, checked, profile: profile, as: passkey)
            self.answered(id, step)
        }
        return try self.shown(id, as: passkey)
    }

    // The page has a while to read what the Mac took minutes to say.
    private func answered(_ id: String, _ step: Result<Step, Refusal>) {
        requests[id]?.step = step
        requests[id]?.until = clock() + CloudListener.requestLifetime
    }

    private func denied(_ request: Request, _ reason: String) -> Step {
        .done(
            OAuthAuthorization.answer(
                request.redirectURI, error: OAuthError(.accessDenied, reason), state: request.state, issuer: issuer))
    }

    private func consent(
        _ request: Request, _ checked: OAuthAuthorization.Checked, profile: AgentProfile, as passkey: RemoteDeviceID
    ) async -> Result<Step, Refusal> {
        do {
            let code = try await service.requestCloudConsent(
                CloudConsentRequest(
                    client: request.client, redirectURI: request.redirectURI, redirectGiven: request.redirectGiven,
                    challenge: checked.challenge, resource: checked.resource, scope: checked.scope, profile: profile,
                    passkey: passkey))
            return .success(
                .done(OAuthAuthorization.answer(request.redirectURI, code: code, state: request.state, issuer: issuer)))
        } catch ServiceError.deviceNotAllowed {
            return .success(denied(request, "The client wasn't allowed on the Mac."))
        } catch {
            return .failure(.invalid(CloudEndpoint.message(error)))
        }
    }

    private func document(_ url: String) async throws -> Data {
        let now = clock()
        fetched = fetched.filter { $0.value.until > now }
        if let kept = fetched[url] { return kept.data }
        let data = try await documents.document(url)
        if fetched.count < Self.maximumRequests {
            fetched[url] = (data, now + Self.documentKept)
        }
        return data
    }
}

// URLSession without cookies, caches or redirects, to a name whose every address is on the internet: a client's URL
// can't aim this Mac at its own loopback, its networks, the tailnet or a machine (ADR-0194, the client ID metadata
// document draft's section 6.5).
public final class URLSessionClientDocuments: NSObject, ClientDocumentSource, URLSessionTaskDelegate, Sendable {
    private let session: URLSession

    public override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        session = URLSession(configuration: configuration)
        super.init()
    }

    public struct Refused: Error, Hashable, Sendable {
        public var reason: String
    }

    public func document(_ url: String) async throws -> Data {
        guard ClientMetadataDocument.isDocumentURL(url), let target = URL(string: url), let host = target.host()
        else { throw Refused(reason: "not a metadata document's URL") }
        let addresses = await Self.addresses(of: host)
        guard !addresses.isEmpty, addresses.allSatisfy(Self.isPublic) else {
            throw Refused(reason: "the name doesn't resolve to the internet alone")
        }
        var request = URLRequest(url: target)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw Refused(reason: "the address didn't answer with the document")
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= ClientMetadataDocument.maximumSize else {
                throw Refused(reason: "the document is too large")
            }
        }
        return data
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }

    static func isPublic(_ address: OSMatesDomain.IPAddress) -> Bool {
        guard address.isGloballyReachable else { return false }
        switch address {
        case .ipv4(let v4): return !(224...239).contains(v4.octets[0])
        case .ipv6(let v6): return !v6.isMulticast
        }
    }

    // getaddrinfo off Swift's threads, which it would block.
    static func addresses(of host: String) async -> [OSMatesDomain.IPAddress] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_socktype = SOCK_STREAM
                var results: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, "443", &hints, &results) == 0 else {
                    continuation.resume(returning: [])
                    return
                }
                defer { freeaddrinfo(results) }
                var found: [OSMatesDomain.IPAddress] = []
                var next = results
                while let entry = next {
                    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(
                        entry.pointee.ai_addr, entry.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0,
                        NI_NUMERICHOST) == 0
                    {
                        let text = String(
                            decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        if let address = OSMatesDomain.IPAddress(text.split(separator: "%").first ?? "") {
                            found.append(address)
                        }
                    }
                    next = entry.pointee.ai_next
                }
                continuation.resume(returning: found)
            }
        }
    }
}
