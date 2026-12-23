import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Synchronization

// Holds only the operations a test or the demo needs.
public final class FakeAPI: UnimplementedOperations {
    typealias Schemas = Components.Schemas

    struct State {
        var contents: FakeContents
        var startCount = 0
        var jobCount = 0
        // How often each machine's settings changed, for their ETag.
        var settingsVersions: [String: Int] = [:]
        // What the next job of a kind fails with.
        var failures: [JobKind: ProblemError] = [:]
        // To go on with a creation that stopped.
        var requests: [String: Components.Schemas.NewMachine] = [:]
        var clipboard = ""
        var answers = 0
        var uploads: [String: Data] = [:]
    }

    private static let longestClipboard = 16 << 20

    public let events = EventLog(run: "r1")
    public let desk: PairingDesk
    public let screens: FakeScreens
    private let passkeys: Confirmations
    let now: @Sendable () -> Date
    let state: Mutex<State>

    init(contents: FakeContents, passkeys: Confirmations, now: @escaping @Sendable () -> Date) {
        self.passkeys = passkeys
        self.now = now
        var contents = contents
        if contents.pace != nil { contents.updateActions() }
        state = Mutex(State(contents: contents))
        desk = PairingDesk(name: contents.name, now: now)
        screens = FakeScreens(looks: contents.screens, now: now)
    }

    public var startCount: Int { state.withLock { $0.startCount } }
    public var answerCount: Int { state.withLock { $0.answers } }

    // Changes a machine and says so, as something on the Mac would.
    public func change(_ machineID: String, _ body: (inout Components.Schemas.Machine) -> Void) {
        let changed = state.withLock { state -> Schemas.Machine? in
            guard let index = state.contents.machines.firstIndex(where: { $0.summary.id == machineID }) else {
                return nil
            }
            body(&state.contents.machines[index])
            if state.contents.pace != nil { state.contents.updateActions() }
            return state.contents.machines[index]
        }
        guard let changed else { return }
        screens.follow(changed)
        events.publish(.init(.machineChanged), .init(machineId: machineID, changed: [.init(.summary)]))
    }

    // What the Mac says of itself.
    public func changeMac(_ body: (inout FakeContents) -> Void) {
        state.withLock { body(&$0.contents) }
        events.publish(.init(.macChanged), .init())
    }

    // A machine is deleted, or moves to another Mac.
    public func removeMachine(_ machineID: String) {
        state.withLock { $0.contents.machines.removeAll { $0.summary.id == machineID } }
        events.publish(.init(.machineDeleted), .init(machineId: machineID))
    }

    public func removeAllMachines() { state.withLock { $0.contents.machines = [] } }

    public func failNext(_ kind: Components.Schemas.JobKind.Value1Payload, with problem: ProblemError) {
        state.withLock { $0.failures[kind] = problem }
    }

    func machine(_ id: String) throws -> Schemas.Machine {
        guard let machine = state.withLock({ $0.contents.machines.first { $0.summary.id == id } }) else {
            throw Self.noMachine()
        }
        return machine
    }

    // The cursor is the last one's ID.
    static func page<Item>(
        _ items: [Item], _ limit: Int?, _ cursor: String?, id: (Item) -> String
    ) -> (items: [Item], next: String?) {
        let start = cursor.map { cursor in (items.firstIndex { id($0) == cursor } ?? -1) + 1 } ?? 0
        let page = items.dropFirst(start).prefix(limit ?? 100)
        return (Array(page), page.last.map(id) == items.last.map(id) ? nil : page.last.map(id))
    }

    static func noMachine() -> ProblemError {
        ProblemError(404, .noSuchMachine, "This machine isn't on this Mac.")
    }

    // MARK: - Reading

    public func getHello(_ input: Operations.GetHello.Input) async throws -> Operations.GetHello.Output {
        let isPaired = Caller.current.map { $0.kind != .anyone } ?? false
        return .ok(.init(body: .json(.init(apiVersions: [1], isPaired: isPaired))))
    }

    public func getMac(_ input: Operations.GetMac.Input) async throws -> Operations.GetMac.Output {
        let contents = state.withLock { $0.contents }
        return .ok(
            .init(
                body: .json(
                    .init(
                        id: desk.signingKey.publicKey.thumbprint, name: contents.name, model: contents.model,
                        macOSVersion: contents.macOSVersion, appVersion: contents.appVersion,
                        capabilities: contents.capabilities.map { .init($0) },
                        addresses: contents.addresses,
                        limits: .init(
                            cpuCount: 12, memoryBytes: 64 << 30, runningMacOSMachines: 2, viewsPerMachine: 4),
                        volumes: [.init(id: "internal", name: "Macintosh HD", isAttached: true, isDefault: true)]))))
    }

    public func removeDevice(_ input: Operations.RemoveDevice.Input) async throws -> Operations.RemoveDevice.Output {
        if let caller = Caller.current { desk.remove(caller.id) }
        return .noContent
    }

    public func listMachines(_ input: Operations.ListMachines.Input) async throws -> Operations.ListMachines.Output {
        let machines = state.withLock { $0.contents.machines.map(\.summary) }
        let (page, next) = Self.page(machines, input.query.limit, input.query.cursor) { $0.id }
        return .ok(.init(body: .json(.init(items: page, nextCursor: next))))
    }

    public func getMachine(_ input: Operations.GetMachine.Input) async throws -> Operations.GetMachine.Output {
        .ok(.init(body: .json(try machine(input.path.machineId))))
    }

    public func getMachineUsage(_ input: Operations.GetMachineUsage.Input) async throws
        -> Operations.GetMachineUsage.Output
    {
        let machine = try machine(input.path.machineId)
        guard let usage = state.withLock({ $0.contents.usage[machine.summary.id] }) else {
            throw ProblemError(503, .serviceUnavailable, "The sizes can't be read now.")
        }
        return .ok(.init(body: .json(usage)))
    }

    public func getMachinePicture(_ input: Operations.GetMachinePicture.Input) async throws
        -> Operations.GetMachinePicture.Output
    {
        let id = try machine(input.path.machineId).summary.id
        guard let picture = state.withLock({ $0.contents.pictures[id] }) else {
            throw ProblemError(404, .noPicture, "There is no picture of this machine.")
        }
        let tag = "\"p\(picture.version)\""
        if input.headers.ifNoneMatch == tag { return .notModified(.init()) }
        return .ok(.init(headers: .init(eTag: tag), body: .png(HTTPBody(picture.png))))
    }

    public func getPairing(_ input: Operations.GetPairing.Input) async throws -> Operations.GetPairing.Output {
        let wait = input.query.wait ?? 0
        guard (0...30).contains(wait), let caller = Caller.current else {
            throw ProblemError(400, .invalidRequest, "The request can't be read.")
        }
        let pairing = try await desk.pairing(input.path.pairingId, by: caller, wait: .seconds(wait))
        return .ok(.init(body: .json(pairing)))
    }

    public func cancelPairing(_ input: Operations.CancelPairing.Input) async throws -> Operations.CancelPairing.Output {
        if let caller = Caller.current { desk.cancel(input.path.pairingId, by: caller) }
        return .noContent
    }

    public func startPairing(_ input: Operations.StartPairing.Input) async throws -> Operations.StartPairing.Output {
        guard case .json(let request) = input.body, let caller = Caller.current else {
            throw ProblemError(400, .invalidRequest, "No certificate.")
        }
        return .created(.init(body: .json(try desk.start(request, by: caller))))
    }

    public func revealPairingNonce(_ input: Operations.RevealPairingNonce.Input) async throws
        -> Operations.RevealPairingNonce.Output
    {
        guard case .json(let body) = input.body, let caller = Caller.current else {
            throw ProblemError(400, .invalidRequest, "No certificate.")
        }
        return .ok(.init(body: .json(try desk.reveal(body.nonce, of: input.path.pairingId, by: caller))))
    }

    // MARK: - Acting

    public func confirmWithPasskey(_ input: Operations.ConfirmWithPasskey.Input) async throws
        -> Operations.ConfirmWithPasskey.Output
    {
        guard case .json(let body) = input.body, let caller = Caller.current else {
            throw ProblemError(400, .invalidRequest, "No ticket.")
        }
        // Checking the assertion is WebAuthn's, not the contract's.
        guard passkeys.confirm(body.ticket, by: caller) else {
            throw ProblemError(410, .ticketExpired, "This confirmation is over.")
        }
        return .noContent
    }

    public func setClipboard(_ input: Operations.SetClipboard.Input) async throws -> Operations.SetClipboard.Output {
        guard case .plainText(let body) = input.body else { throw ProblemError(400, .invalidRequest, "No text.") }
        let text = try await String(collecting: body, upTo: Self.longestClipboard)
        state.withLock { $0.clipboard = text }
        return .noContent
    }

    public func getClipboard(_ input: Operations.GetClipboard.Input) async throws -> Operations.GetClipboard.Output {
        .ok(.init(body: .plainText(HTTPBody(state.withLock { $0.clipboard }))))
    }

    // MARK: - Files, questions, events, sockets

    public func uploadFile(_ input: Operations.UploadFile.Input) async throws -> Operations.UploadFile.Output {
        guard case .binary(let body) = input.body else { throw ProblemError(400, .invalidRequest, "No file.") }
        var data = Data()
        for try await chunk in body { data += chunk }
        let file = data
        state.withLock { $0.uploads[input.query.name] = file }
        return .created(
            .init(
                body: .json(
                    .init(name: input.query.name, kind: .init(.file), sizeBytes: Int64(file.count)))))
    }

    public func downloadFile(_ input: Operations.DownloadFile.Input) async throws -> Operations.DownloadFile.Output {
        guard let data = state.withLock({ $0.uploads[input.query.path] }) else {
            throw ProblemError(404, .noSuchFile, "There is no such file.")
        }
        let name = input.query.path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let disposition = "attachment; filename*=UTF-8''\(name)"
        guard let range = input.headers.range?.firstMatch(of: /^bytes=(\d+)-$/), let start = Int(range.1),
            start < data.count
        else {
            return .ok(
                .init(
                    headers: .init(eTag: "\"f1\"", xContentTypeOptions: "nosniff", contentDisposition: disposition),
                    body: .binary(HTTPBody(data))))
        }
        return .partialContent(
            .init(
                headers: .init(
                    eTag: "\"f1\"", xContentTypeOptions: "nosniff", contentDisposition: disposition,
                    contentRange: "bytes \(start)-\(data.count - 1)/\(data.count)"),
                body: .binary(HTTPBody(Data(data[start...])))))
    }

    private static func question(at now: Date) -> Schemas.Question {
        .init(
            id: "q1", kind: .init(.useMachine), title: "Allow “Claude Code” to use “Debian”?",
            summary: [.init(text: "Use “Debian”")], agent: .init(name: "Claude Code", identity: .init(.signed)),
            durations: [.init(duration: .init(.session), title: "For This Session")], risk: .init(.ordinary),
            askedAt: now, expiresAt: now + 600,
            useMachine: .init(needed: [.init(scope: .init(.observe), title: "See the screen")], offered: []))
    }

    public func answerQuestion(_ input: Operations.AnswerQuestion.Input) async throws
        -> Operations.AnswerQuestion.Output
    {
        switch input.body {
        case .json(let answer):
            // The fake's question has no quickAllow.
            guard !answer.decision.isAllowed else {
                throw ProblemError(409, .notOffered, "This Allow needs a confirmation.")
            }
        case .applicationJose(let body):
            // Opening the token needs the keys of both sides, which a fake doesn't have.
            let token = try await String(collecting: body, upTo: 64 * 1024)
            guard token.split(separator: ".", omittingEmptySubsequences: false).count == 5 else {
                throw ProblemError(400, .badToken, "The answer can't be read.")
            }
        }
        return .ok(.init(body: .json(close(.denied))))
    }

    // A token is the caller's proof and a browser's was asked for before, so both only close the question here. A server
    // also has to see that the token's signature is the confirmation key's.
    public func confirmAnswer(_ input: Operations.ConfirmAnswer.Input) async throws -> Operations.ConfirmAnswer.Output {
        .ok(.init(body: .json(close(.allowed))))
    }

    private func close(_ reason: Schemas.Closing.ReasonPayload.Value1Payload) -> Schemas.QuestionEntry {
        let now = now()
        state.withLock { $0.answers += 1 }
        return .init(
            question: Self.question(at: now), digest: "d",
            closing: .init(reason: .init(reason), at: now, by: Caller.current?.id, isByCaller: true))
    }

    public func streamEvents(_ input: Operations.StreamEvents.Input) async throws -> Operations.StreamEvents.Output {
        let stream = events.stream(after: input.headers.lastEventID, for: Caller.current?.id ?? "")
            .asEncodedServerSentEventsWithJSONData()
        return .ok(.init(body: .textEventStream(HTTPBody(stream, length: .unknown, iterationBehavior: .single))))
    }

    // Reached only without an Upgrade field: the server takes an upgrade before the generated handlers.
    public func openSocket(_ input: Operations.OpenSocket.Input) async throws -> Operations.OpenSocket.Output {
        .upgradeRequired(.init())
    }
}
