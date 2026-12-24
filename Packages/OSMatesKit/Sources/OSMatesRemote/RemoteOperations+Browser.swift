import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// What only the page at the tailnet name has: passkeys and their sessions, Web Push, and cloud clients' requests.
struct BrowserServices: Sendable {
    let signIn: PasskeySignIn
    let sessions: BrowserSessions
    let service: any RemotePasskeyHelperService
    let push: any PushSigner
    let authorizer: CloudAuthorizer?

    // Asked by the one kind of caller that has it.
    func session() throws -> BrowserSession {
        guard let session = RemoteCaller.current?.session else { throw Self.signInNeeded }
        return session
    }

    static let signInNeeded = ProblemError(401, .signInNeeded, "Sign in with your passkey.")
    static let turnedOff = ProblemError(409, .turnedOff, "The browser page is off on this Mac.")
}

extension RemoteOperations {
    private var page: BrowserServices {
        get throws {
            guard let browser else { throw ProblemError(404, .noSuchOperation, "This Mac doesn't know the request.") }
            return browser
        }
    }

    // MARK: - Passkeys

    func getPasskeyOptions(
        _ input: Operations.GetPasskeyOptions.Input
    ) async throws -> Operations.GetPasskeyOptions.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        let (ticket, options) = try page.signIn.creationOptions(for: body.code)
        return .ok(.init(body: .json(.init(ticket: ticket, publicKey: .init(additionalProperties: options)))))
    }

    func addPasskey(_ input: Operations.AddPasskey.Input) async throws -> Operations.AddPasskey.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        var check = FieldCheck()
        check.name(body.name, "/name")
        try check.finish()
        let passkey = try await serving {
            try await page.signIn.add(body.credential, named: body.name, code: body.code, ticket: body.ticket)
        }
        let (cookie, session) = try signedIn(passkey)
        return .ok(.init(headers: .init(setCookie: cookie), body: .json(session)))
    }

    func getSessionOptions(
        _ input: Operations.GetSessionOptions.Input
    ) async throws -> Operations.GetSessionOptions.Output {
        let (ticket, options) = try page.signIn.requestOptions()
        return .ok(.init(body: .json(.init(ticket: ticket, publicKey: .init(additionalProperties: options)))))
    }

    func getSession(_ input: Operations.GetSession.Input) async throws -> Operations.GetSession.Output {
        _ = try page
        let session = RemoteCaller.current?.session
        return .ok(.init(body: .json(.init(isSignedIn: session != nil, expiresAt: session?.expiresAt.wholeSeconds))))
    }

    func signInWithPasskey(
        _ input: Operations.SignInWithPasskey.Input
    ) async throws -> Operations.SignInWithPasskey.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        let passkey = try await serving { try await page.signIn.signIn(body.credential, ticket: body.ticket) }
        let (cookie, session) = try signedIn(passkey)
        return .ok(.init(headers: .init(setCookie: cookie), body: .json(session)))
    }

    // A browser that signs in again leaves its last session.
    private func signedIn(_ passkey: RemoteDeviceID) throws -> (cookie: String, Components.Schemas.Session) {
        let sessions = try page.sessions
        if let old = RemoteCaller.current?.session { sessions.end(old) }
        let (cookie, session) = sessions.open(passkey, from: RemoteCaller.current?.address ?? "")
        return (BrowserGate.cookie(cookie), .init(isSignedIn: true, expiresAt: session.expiresAt.wholeSeconds))
    }

    func signOut(_ input: Operations.SignOut.Input) async throws -> Operations.SignOut.Output {
        try page.sessions.end(page.session())
        return .noContent
    }

    func confirmWithPasskey(
        _ input: Operations.ConfirmWithPasskey.Input
    ) async throws -> Operations.ConfirmWithPasskey.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        let session = try page.session()
        _ = try await answer(
            .confirm(
                PasskeyAssertion(body.credential), ticket: body.ticket, by: session.passkey, session: session.id))
        return .noContent
    }

    // MARK: - Web Push

    func getPushKey(_ input: Operations.GetPushKey.Input) async throws -> Operations.GetPushKey.Output {
        do {
            let key = try page.push.publicKey()
            return .ok(.init(body: .json(.init(publicKey: Base64URL.encode(key)))))
        } catch is DeviceKeyFailure {
            throw ProblemError(
                409, .notificationsUnavailable, "This Mac can't read its key for notifications in the keychain.")
        }
    }

    func addPushSubscription(
        _ input: Operations.AddPushSubscription.Input
    ) async throws -> Operations.AddPushSubscription.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        guard let url = URL(string: body.endpoint), PushSubscription.isService(url) else {
            throw ProblemError(409, .pushServiceUnknown, "This Mac doesn't know the browser's push service.")
        }
        guard let p256dh = Base64URL.decode(body.keys.p256dh), let auth = Base64URL.decode(body.keys.auth),
            let subscription = PushSubscription(
                endpoint: body.endpoint, p256dh: p256dh, auth: auth, addedAt: .now)
        else { throw Self.unreadable }
        let passkey = try page.session().passkey
        try await serving { try await page.service.addPushSubscription(subscription, for: passkey) }
        return .created(.init(body: .json(.init(id: subscription.id))))
    }

    func removePushSubscription(
        _ input: Operations.RemovePushSubscription.Input
    ) async throws -> Operations.RemovePushSubscription.Output {
        let passkey = try page.session().passkey
        try await serving { try await page.service.removePushSubscription(input.path.subscriptionId, for: passkey) }
        return .noContent
    }

    // The passkey or the page went while the request was on its way.
    private func serving<Result>(_ work: () async throws -> Result) async throws -> Result {
        do {
            return try await work()
        } catch ServiceError.deviceNotAllowed {
            throw BrowserServices.signInNeeded
        } catch ServiceError.remoteUnavailable {
            throw BrowserServices.turnedOff
        }
    }

    // MARK: - Cloud clients

    func startAuthorization(
        _ input: Operations.StartAuthorization.Input
    ) async throws -> Operations.StartAuthorization.Output {
        guard case .json(let body) = input.body, body.query.utf8.count <= 8192 else { throw Self.unreadable }
        let passkey = try page.session().passkey
        return .created(
            .init(body: .json(try await authorization { try await $0.begin(query: body.query, as: passkey) })))
    }

    func getAuthorization(
        _ input: Operations.GetAuthorization.Input
    ) async throws -> Operations.GetAuthorization.Output {
        let wait = input.query.wait ?? 0
        guard (0...30).contains(wait) else { throw Self.unreadable }
        let passkey = try page.session().passkey
        return .ok(
            .init(
                body: .json(
                    try await authorization {
                        try await $0.request(input.path.authorizationId, as: passkey, waiting: .seconds(wait))
                    })))
    }

    func answerAuthorization(
        _ input: Operations.AnswerAuthorization.Input
    ) async throws -> Operations.AnswerAuthorization.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        guard let profile = AgentProfile(rawValue: body.profile ?? AgentProfile.operator.rawValue) else {
            throw Self.unreadable
        }
        let passkey = try page.session().passkey
        return .ok(
            .init(
                body: .json(
                    try await authorization {
                        try await $0.answer(
                            input.path.authorizationId, continues: body.continues, profile: profile, as: passkey)
                    })))
    }

    private func authorization(
        _ work: (CloudAuthorizer) async throws -> CloudAuthorizer.Shown
    ) async throws -> Components.Schemas.Authorization {
        do {
            guard let authorizer = try page.authorizer else { throw CloudAuthorizer.Refusal.off }
            return .init(try await work(authorizer))
        } catch CloudAuthorizer.Refusal.off {
            throw ProblemError(409, .cloudClientsOff, "Cloud clients are off on this Mac.")
        } catch CloudAuthorizer.Refusal.invalid(let reason) {
            throw ProblemError(409, .clientRequestInvalid, reason)
        }
    }
}

extension Components.Schemas.Authorization {
    init(_ shown: CloudAuthorizer.Shown) {
        self.init(id: shown.id, state: .init(.asks), clientName: GuestText.printable(shown.client.name))
        clientHost = shown.client.redirectHost
        documentHost = shown.client.documentHost
        isOnThisComputer = shown.client.localhostOnly ? true : nil
        profiles = AgentProfile.allCases.map { .init(value: $0.rawValue, title: Self.title(of: $0)) }
        switch shown.step {
        case .asks: break
        case .waitsForMac: state = .init(.waitsForMac)
        case .done(let redirect):
            state = .init(.done)
            self.redirect = redirect
        }
    }

    private static func title(of profile: AgentProfile) -> String {
        switch profile {
        case .readOnly: "Read Only"
        case .operator: "Operator"
        case .full: "Full"
        }
    }
}

extension RemoteDecision {
    // Nil for a scope or a duration this Mac doesn't know.
    init?(_ given: Components.Schemas.GivenDecision) {
        let scopes = given.scopes?.map { scope in
            (scope.value2 ?? scope.value1?.rawValue).flatMap { AgentScope(rawValue: $0) }
        }
        let duration = given.duration.map { duration in
            (duration.value2 ?? duration.value1?.rawValue).flatMap { GrantDuration(rawValue: $0) }
        }
        guard scopes?.contains(nil) != true, duration != .some(nil) else { return nil }
        self.init(isAllowed: given.isAllowed, scopes: scopes?.compactMap(\.self), duration: duration ?? nil)
    }
}
