import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesScreenWire
import OpenAPIRuntime

// The operations this Mac has. Another one answers `noSuchOperation`.
struct RemoteOperations: UnimplementedOperations {
    let service: any DeviceCallService
    // At the tailnet name alone.
    let browser: BrowserServices?
    private let devicesEvents: RemoteEvents
    private let devicesSockets: RemoteSockets?

    init(
        service: any DeviceCallService, events: RemoteEvents? = nil, sockets: RemoteSockets? = nil,
        browser: BrowserServices? = nil
    ) {
        self.service = service
        self.browser = browser
        devicesEvents = events ?? RemoteEvents(service: service)
        devicesSockets = sockets
    }

    // A browser's end with its session, so the session has its own.
    var events: RemoteEvents { RemoteCaller.current?.session?.events ?? devicesEvents }
    private var sockets: RemoteSockets? { RemoteCaller.current?.session?.sockets ?? devicesSockets }

    func getHello(_ input: Operations.GetHello.Input) async throws -> Operations.GetHello.Output {
        .ok(.init(body: .json(.init(apiVersions: [1], isPaired: RemoteCaller.current?.id != nil))))
    }

    func getMac(_ input: Operations.GetMac.Input) async throws -> Operations.GetMac.Output {
        guard case .mac(let mac) = try await answer(.mac(RemoteCaller.current?.id)) else {
            throw Self.otherReply
        }
        return .ok(.init(body: .json(.init(mac))))
    }

    // MARK: - Pairing

    // Only a certificate's key pairs.
    private func pairingCaller() throws -> DevicePairingDesk.Caller {
        guard let caller = RemoteCaller.current, let key = caller.key else { throw Self.unreadable }
        return .init(key: key, address: caller.address)
    }

    func startPairing(_ input: Operations.StartPairing.Input) async throws -> Operations.StartPairing.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        let request = try DevicePairingRequest(body)
        return .created(
            .init(
                body: .json(try await pairing(.startPairing(request, by: pairingCaller())))))
    }

    func revealPairingNonce(
        _ input: Operations.RevealPairingNonce.Input
    ) async throws -> Operations.RevealPairingNonce.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        var check = FieldCheck()
        let nonce = check.nonce(body.nonce, "/nonce")
        try check.finish()
        guard let nonce else { throw Self.unreadable }
        let id = try pairingID(input.path.pairingId)
        return .ok(.init(body: .json(try await pairing(.revealNonce(nonce, of: id, by: pairingCaller().key)))))
    }

    func getPairing(_ input: Operations.GetPairing.Input) async throws -> Operations.GetPairing.Output {
        let wait = input.query.wait ?? 0
        guard (0...30).contains(wait) else { throw Self.unreadable }
        let id = try pairingID(input.path.pairingId)
        return .ok(.init(body: .json(try await pairing(.pairing(id, by: pairingCaller().key, wait: .seconds(wait))))))
    }

    func cancelPairing(_ input: Operations.CancelPairing.Input) async throws -> Operations.CancelPairing.Output {
        if let id = UUID(uuidString: input.path.pairingId) {
            _ = try await answer(.cancelPairing(id, by: pairingCaller().key))
        }
        return .noContent
    }

    private func pairing(_ call: DeviceCall) async throws -> Components.Schemas.Pairing {
        guard case .pairing(let pairing, let paired) = try await answer(call) else { throw Self.otherReply }
        if paired != nil { try await RemoteCaller.untilPaired() }
        return .init(pairing, paired)
    }

    private func pairingID(_ text: String) throws -> UUID {
        guard let id = UUID(uuidString: text) else { throw ProblemError(.noSuchPairing) }
        return id
    }

    // MARK: - The caller

    func getDevice(_ input: Operations.GetDevice.Input) async throws -> Operations.GetDevice.Output {
        .ok(.init(body: .json(try await device(.device(caller())))))
    }

    func updateDevice(_ input: Operations.UpdateDevice.Input) async throws -> Operations.UpdateDevice.Output {
        guard case .applicationMergePatchJson(let body) = input.body else { throw Self.unreadable }
        // A patch without a name changes nothing.
        guard let name = body.name else { return .ok(.init(body: .json(try await device(.device(caller()))))) }
        var check = FieldCheck()
        check.name(name, "/name")
        try check.finish()
        return .ok(.init(body: .json(try await device(change(.rename(name))))))
    }

    func removeDevice(_ input: Operations.RemoveDevice.Input) async throws -> Operations.RemoveDevice.Output {
        _ = try await answer(change(.remove))
        return .noContent
    }

    func addWatch(_ input: Operations.AddWatch.Input) async throws -> Operations.AddWatch.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        return .created(.init(body: .json(try await device(change(.addWatch(DeviceWatchRequest(body)))))))
    }

    func removeWatch(_ input: Operations.RemoveWatch.Input) async throws -> Operations.RemoveWatch.Output {
        if let watch = RemoteDeviceID(input.path.watchId) {
            _ = try await answer(change(.removeWatch(watch)))
        }
        return .noContent
    }

    private func device(_ call: DeviceCall) async throws -> Components.Schemas.Device {
        guard case .device(let listing) = try await answer(call) else { throw Self.otherReply }
        return .init(listing)
    }

    private func change(_ change: DeviceChange) throws -> DeviceCall {
        guard let run = RemoteCaller.run else { throw ProblemError(.notAdmitted) }
        return .change(change, run: run)
    }

    func caller() throws -> RemoteDeviceID {
        guard let id = RemoteCaller.current?.id else { throw ProblemError(.notPaired) }
        return id
    }

    func getNotifications(_ input: Operations.GetNotifications.Input) async throws -> Operations.GetNotifications.Output
    {
        .ok(.init(body: .json(try await notifications(.notifications(caller())))))
    }

    func setNotifications(_ input: Operations.SetNotifications.Input) async throws -> Operations.SetNotifications.Output
    {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        var check = FieldCheck()
        if let account = body.cloudAccount, Data(base64URL: account)?.count != 32 {
            check.fails("/cloudAccount", "A SHA-256 in base64url.")
        }
        try check.finish()
        let change = try change(.notify(wanted: body.questions, account: body.cloudAccount))
        return .ok(.init(body: .json(try await notifications(change))))
    }

    private func notifications(_ call: DeviceCall) async throws -> Components.Schemas.Notifications {
        guard case .notifications(let state) = try await answer(call) else { throw Self.otherReply }
        return .init(state)
    }

    // MARK: - Agents' questions

    func listQuestions(_ input: Operations.ListQuestions.Input) async throws -> Operations.ListQuestions.Output {
        let limit = input.query.limit ?? 100
        guard (1...200).contains(limit) else { throw Self.unreadable }
        guard case .questions(var entries) = try await answer(.questions(for: caller())) else { throw Self.otherReply }
        // The cursor is the last page's last question. One that is gone meanwhile has no next page.
        if let cursor = input.query.cursor {
            guard let last = entries.firstIndex(where: { $0.question.id == cursor }) else { throw Self.unreadable }
            entries.removeFirst(last + 1)
        }
        let page = entries.prefix(limit)
        return .ok(
            .init(
                body: .json(
                    .init(
                        items: try page.map { try .init($0) },
                        nextCursor: page.count < entries.count ? page.last?.question.id : nil))))
    }

    func getQuestion(_ input: Operations.GetQuestion.Input) async throws -> Operations.GetQuestion.Output {
        .ok(.init(body: .json(try await question(.question(input.path.questionId, for: caller())))))
    }

    func answerQuestion(_ input: Operations.AnswerQuestion.Input) async throws -> Operations.AnswerQuestion.Output {
        .ok(.init(body: .json(try await question(answer(input.body, to: input.path.questionId, by: .answer)))))
    }

    func confirmAnswer(_ input: Operations.ConfirmAnswer.Input) async throws -> Operations.ConfirmAnswer.Output {
        .ok(.init(body: .json(try await question(answer(input.body, to: input.path.questionId, by: .confirmed)))))
    }

    // osmatesd opens and checks a device's token, and what brought it says nothing of it. A browser has no key to sign
    // one with: its session is the proof, and its passkey for `confirmAnswer`.
    private func answer(
        _ body: Components.RequestBodies.Answer, to question: String, by way: RemoteAnswerWay
    ) async throws -> DeviceCall {
        guard let run = RemoteCaller.run else { throw ProblemError(.notAdmitted) }
        let token: HTTPBody
        switch body {
        case .json(let answer):
            guard let decision = RemoteDecision(answer.decision) else { throw Self.unreadable }
            return .browserAnswer(decision, digest: answer.digest, to: question, run: run)
        case .applicationJose(let body): token = body
        }
        let data = try await BodyLimit.collect(token, upTo: BodyLimit.json)
        guard let token = String(data: data, encoding: .utf8) else { throw ProblemError(.badToken) }
        return .answer(token, to: question, way: way, run: run)
    }

    private func question(_ call: DeviceCall) async throws -> Components.Schemas.QuestionEntry {
        guard case .question(let entry) = try await answer(call) else { throw Self.otherReply }
        return try .init(entry)
    }

    // MARK: - A machine's screen

    func openView(_ input: Operations.OpenView.Input) async throws -> Operations.OpenView.Output {
        guard let sockets else {
            throw ProblemError(503, .serviceUnavailable, "This Mac serves no screens.", fields: [(.retryAfter, "5")])
        }
        guard let run = RemoteCaller.run else { throw ProblemError(.notAdmitted) }
        let device = try caller()
        let ticket: RemoteSockets.Ticket
        do {
            ticket = try await sockets.ticket(for: input.path.machineId, as: device, run: run)
        } catch let error as ServiceError {
            throw Self.problem(of: error) ?? error
        }
        return .created(
            .init(
                body: .json(
                    .init(path: ticket.path, _protocol: ScreenWire.subprotocol, expiresAt: ticket.expiresAt))))
    }

    // Reached only without an upgrade the connection took: a ticket stays good for one.
    func openSocket(_ input: Operations.OpenSocket.Input) async throws -> Operations.OpenSocket.Output {
        guard sockets?.holds(input.path.ticketId, for: RemoteCaller.current?.id) ?? false else {
            throw ProblemError(404, .noSuchTicket, "The ticket was used, ran out or belongs to somebody else.")
        }
        return .upgradeRequired(.init())
    }

    private static func problem(of error: ServiceError) -> ProblemError? {
        switch error {
        case .noSuchMachine: ProblemError(404, .noSuchMachine, "This Mac has no such machine.")
        case .remoteViewUnavailable(_, .notRunning):
            ProblemError(409, .machineNotRunning, "The machine isn't running.")
        case .remoteViewUnavailable(_, .noDisplay): ProblemError(409, .noDisplay, "The machine has no display.")
        case .remoteViewUnavailable(_, .tooManyViews):
            ProblemError(409, .tooManyViews, "Other viewers have every place at the machine's screen.")
        case .deviceNotAllowed: ProblemError(.notAdmitted)
        default: nil
        }
    }

    // MARK: -

    static let unreadable = ProblemError(.unreadable)
    static let otherReply = ProblemError(500, .internalError, "Something went wrong on this Mac.")

    func answer(_ call: DeviceCall) async throws -> DeviceReply {
        let reply = try await service.answer(call)
        if case .refused(let reason) = reply { throw ProblemError(reason) }
        return reply
    }
}
