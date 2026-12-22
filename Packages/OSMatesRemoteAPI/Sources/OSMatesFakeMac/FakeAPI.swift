import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Synchronization

// The generated half refuses every operation, so FakeAPI holds only those a test or the demo needs.
protocol UnimplementedOperations: APIProtocol {}

public final class FakeAPI: UnimplementedOperations {
    typealias Schemas = Components.Schemas

    private struct State {
        var machines = ["m1": "Debian", "m2": "Windows 11", "m3": "Ubuntu CI"]
        var runs = 0
        var name = "Debian"
        var clipboard = ""
        var answers = 0
        var uploads: [String: Data] = [:]
    }

    private static let picture = Data([0x89, 0x50, 0x4E, 0x47])
    private static let longestClipboard = 16 << 20

    public let events = EventLog(run: "r1")
    public let desk: PairingDesk
    private let passkeys: Confirmations
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    init(passkeys: Confirmations, now: @escaping @Sendable () -> Date) {
        self.passkeys = passkeys
        self.now = now
        desk = PairingDesk(name: "Mac Studio", now: now)
    }

    public var startCount: Int { state.withLock { $0.runs } }
    public var answerCount: Int { state.withLock { $0.answers } }

    private static func summary(
        _ id: String, _ name: String, state: Schemas.MachineState.Value1Payload = .off
    ) -> Schemas.MachineSummary {
        let running = ProblemError(409, .machineRunning, "“\(name)” is running. Shut it down first.").problem
        return .init(
            id: id, name: name, state: .init(state), isTemplate: false,
            actions: [
                .init(kind: .init(.start), isAvailable: state == .off, risk: .init(.ordinary)),
                .init(
                    kind: .init(.delete), isAvailable: state == .off, risk: .init(.confirm),
                    problem: state == .off ? nil : running),
            ])
    }

    private func job(
        _ id: String, _ kind: Schemas.JobKind.Value1Payload, _ machineID: String
    ) -> Components.Responses.JobStarted {
        let now = now()
        return .init(
            headers: .init(location: "/v1/jobs/\(id)"),
            body: .json(
                .init(
                    id: id, kind: .init(kind), title: "Working", state: .init(.running), machineId: machineID,
                    canCancel: false, createdAt: now, updatedAt: now)))
    }

    private static func noMachine() -> ProblemError {
        ProblemError(404, .noSuchMachine, "This machine isn't on this Mac.")
    }

    // MARK: - Reading

    public func getHello(_ input: Operations.GetHello.Input) async throws -> Operations.GetHello.Output {
        let isPaired = Caller.current.map { $0.kind != .anyone } ?? false
        return .ok(.init(body: .json(.init(apiVersions: [1], isPaired: isPaired))))
    }

    public func listMachines(_ input: Operations.ListMachines.Input) async throws -> Operations.ListMachines.Output {
        let machines = state.withLock { $0.machines }.sorted { $0.key < $1.key }
        let after = input.query.cursor ?? ""
        let page = machines.filter { $0.key > after }.prefix(input.query.limit ?? 100)
        let hasMore = page.last.map { $0.key != machines.last?.key } ?? false
        return .ok(
            .init(
                body: .json(
                    .init(
                        items: page.map { Self.summary($0.key, $0.value) }, nextCursor: hasMore ? page.last?.key : nil))
            ))
    }

    public func getMachine(_ input: Operations.GetMachine.Input) async throws -> Operations.GetMachine.Output {
        guard let name = state.withLock({ $0.machines[input.path.machineId] }) else { throw Self.noMachine() }
        return .ok(
            .init(
                body: .json(
                    .init(
                        summary: Self.summary(input.path.machineId, name, state: .running),
                        displays: [.init(id: 1, width: 1920, height: 1200, isPrimary: true)],
                        keyCombinations: [.init(title: "Ctrl+Alt+Delete", usages: [0xE0, 0xE2, 0x4C])],
                        guest: .init(agentState: .init(.running)),
                        hardware: .init(sharedFolders: [], usbDevices: [])))))
    }

    public func getMachinePicture(_ input: Operations.GetMachinePicture.Input) async throws
        -> Operations.GetMachinePicture.Output
    {
        if input.headers.ifNoneMatch == "\"p1\"" { return .notModified(.init()) }
        return .ok(.init(headers: .init(eTag: "\"p1\""), body: .png(HTTPBody(Self.picture))))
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

    public func takeControl(_ input: Operations.TakeControl.Input) async throws -> Operations.TakeControl.Output {
        .ok(.init(body: .json(.init(name: "Claude Code", isPaused: true))))
    }

    public func releaseSnapshot(_ input: Operations.ReleaseSnapshot.Input) async throws
        -> Operations.ReleaseSnapshot.Output
    {
        .ok(
            .init(
                body: .json(
                    .init(
                        id: input.path.snapshotId, title: "Before the update",
                        createdAt: now(), contents: .init(.disk),
                        origin: .init(.person), isKept: false, hasPicture: false))))
    }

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

    public func startMachine(_ input: Operations.StartMachine.Input) async throws -> Operations.StartMachine.Output {
        guard state.withLock({ $0.machines[input.path.machineId] }) != nil else { throw Self.noMachine() }
        let run = state.withLock { state in
            state.runs += 1
            return state.runs
        }
        return .accepted(job("j\(run)", .start, input.path.machineId))
    }

    public func deleteMachine(_ input: Operations.DeleteMachine.Input) async throws -> Operations.DeleteMachine.Output {
        guard input.query.snapshotCount == 3 else {
            throw ProblemError(409, .changedSinceShown, "The machine has other snapshots now.")
        }
        guard state.withLock({ $0.machines.removeValue(forKey: input.path.machineId) }) != nil else {
            throw Self.noMachine()
        }
        return .accepted(job("d1", .delete, input.path.machineId))
    }

    public func undoAgentSession(_ input: Operations.UndoAgentSession.Input) async throws
        -> Operations.UndoAgentSession.Output
    {
        guard case .json(let body) = input.body, body.snapshotId == "s1" else {
            throw ProblemError(409, .changedSinceShown, "A newer session began.")
        }
        return .accepted(job("u1", .undo, input.path.machineId))
    }

    public func updateSettings(_ input: Operations.UpdateSettings.Input) async throws
        -> Operations.UpdateSettings.Output
    {
        let (name, tag) = try state.withLock { state in
            guard input.headers.ifMatch == "\"\(state.name)\"" else {
                throw ProblemError(412, .changedSinceShown, "The settings changed since you opened them.")
            }
            guard case .applicationMergePatchJson(let patch) = input.body else { return (state.name, state.name) }
            if patch.cpuCount != nil {
                throw ProblemError(409, .settingNeedsMachineOff, "Shut down “\(state.name)” to change this.")
            }
            state.name = patch.name ?? state.name
            return (state.name, state.name)
        }
        return .ok(
            .init(
                headers: .init(eTag: "\"\(tag)\""),
                body: .json(
                    .init(name: .init(value: name, editing: .init(changes: .init(.anyTime), isEditable: true))))))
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
