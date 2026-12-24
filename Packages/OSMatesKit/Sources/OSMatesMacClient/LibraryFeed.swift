import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesMobileApplication
import OSMatesMobileDomain

// The client's library of Macs in the words the Mac's app has for one.
public struct LibraryFeed: OtherMacsFeed {
    // Beside Touch ID or the password, by what is confirmed.
    public struct Reasons: Sendable {
        public var allow: @Sendable (_ mac: String) -> String
        public var undo: @Sendable (_ machine: String, _ mac: String) -> String
        public var signIn: @Sendable (_ machine: String, _ mac: String) -> String
        public var power: @Sendable (_ machine: String, _ mac: String) -> String

        public init(
            allow: @escaping @Sendable (String) -> String, undo: @escaping @Sendable (String, String) -> String,
            signIn: @escaping @Sendable (String, String) -> String,
            power: @escaping @Sendable (String, String) -> String
        ) {
            self.allow = allow
            self.undo = undo
            self.signIn = signIn
            self.power = power
        }
    }

    // How often a job's end is asked for.
    static let look = Duration.milliseconds(500)

    private let library: MacLibrary
    private let signer: any AnswerSigning
    private let reasons: Reasons

    public init(library: MacLibrary, signer: any AnswerSigning, reasons: Reasons) {
        self.library = library
        self.signer = signer
        self.reasons = reasons
    }

    public func macs() -> AsyncStream<[OtherMac]> {
        let updates = library.updates
        return AsyncStream { continuation in
            let task = Task {
                for await contents in updates {
                    guard case .macs(let macs) = contents else { continue }
                    continuation.yield(macs.compactMap(OtherMac.init))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func snapshot(_ mac: RemoteDeviceID) async throws -> MacSnapshot {
        guard let snapshot = await library.connected(mac.rawValue) else {
            throw ServiceError.remoteUnavailable("that Mac can't be reached now")
        }
        return snapshot
    }

    private func catching<Value>(_ mac: String, _ body: () async throws(MacFailure) -> Value) async throws -> Value {
        do { return try await body() } catch { throw ServiceFailure(explanation: Explanation(error, mac: mac)) }
    }

    public func answer(_ id: ApprovalID, on mac: RemoteDeviceID, with answer: ApprovalAnswer) async throws {
        let snapshot = try await snapshot(mac)
        guard let question = snapshot.questions.last(where: { $0.closing == nil && $0.approval?.id == id }),
            let request = ApprovalRequest(question)
        else { throw ServiceError.remoteUnavailable("“\(snapshot.mac.name)” no longer asks this") }
        if case .allow(_, _, _, let shown?) = answer, shown != request.sequence {
            throw ServiceError.remoteUnavailable("the question changed since it was shown")
        }
        let given = QuestionAnswer(RemoteDecision(answer, to: request.subject))
        let isConfirmed = question.needsConfirmation(given)
        try await catching(snapshot.mac.name) { () async throws(MacFailure) in
            _ = try await library.confirming(reasons.allow(snapshot.mac.name), on: snapshot.id) {
                link throws(MacFailure) in
                try await link.send(
                    try await signer.sign(given, to: question, of: snapshot.mac, isConfirmed: isConfirmed))
            }
        }
    }

    public func control(_ change: PersonControl, of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws {
        let snapshot = try await snapshot(mac)
        let id = machine.description
        try await catching(snapshot.mac.name) { () async throws(MacFailure) in
            switch change {
            case .pause:
                try await library.read(snapshot.id) { link throws(MacFailure) in try await link.takeControl(of: id) }
            case .resume:
                try await library.read(snapshot.id) { link throws(MacFailure) in try await link.returnControl(of: id) }
            case .end:
                _ = try await library.carryOut(.machine(id, .endSession), on: snapshot.id, key: OrderKey())
            }
        }
    }

    public func sessionUndo(
        of machine: VirtualMachineID, on mac: RemoteDeviceID
    ) async throws -> RemoteSessionUndo? {
        let snapshot = try await snapshot(mac)
        let id = machine.description
        return try await catching(snapshot.mac.name) { () async throws(MacFailure) -> RemoteSessionUndo? in
            do throws(MacFailure) {
                return RemoteSessionUndo(
                    try await library.read(snapshot.id) { link throws(MacFailure) in try await link.sessionUndo(of: id)
                    })
            } catch {
                guard case .refused(let problem) = error, problem.code == "nothingToUndo" else { throw error }
                return nil
            }
        }
    }

    public func undoSession(
        of machine: VirtualMachineID, on mac: RemoteDeviceID, expecting expected: UUID
    ) async throws -> Bool {
        let snapshot = try await snapshot(mac)
        let name = snapshot.machines?.first { $0.id == machine.description }?.name ?? ""
        return try await catching(snapshot.mac.name) { () async throws(MacFailure) -> Bool in
            do throws(MacFailure) {
                try await finish(
                    .machine(machine.description, .undoSession(snapshotID: expected.uuidString.lowercased())),
                    on: snapshot, reason: reasons.undo(name, snapshot.mac.name))
                return true
            } catch {
                guard case .refused(let problem) = error, problem.code == "changedSinceShown" else { throw error }
                return false
            }
        }
    }

    public func signIn(
        _ machine: VirtualMachineID, on mac: RemoteDeviceID, locked: Bool
    ) async throws -> Verification.Status {
        let snapshot = try await snapshot(mac)
        let name = snapshot.machines?.first { $0.id == machine.description }?.name ?? ""
        try await catching(snapshot.mac.name) { () async throws(MacFailure) in
            try await finish(
                .machine(machine.description, .signIn(isLocked: locked)), on: snapshot,
                reason: reasons.signIn(name, snapshot.mac.name))
        }
        return .verified
    }

    public func power(
        _ action: RemoteMachinePower, of machine: VirtualMachineID, on mac: RemoteDeviceID
    ) async throws {
        let snapshot = try await snapshot(mac)
        let name = snapshot.machines?.first { $0.id == machine.description }?.name ?? ""
        let order: OSMatesMobileDomain.MachineOrder =
            switch action {
            case .start: .start
            case .shutDown: .shutDown
            case .suspend: .suspend
            }
        try await catching(snapshot.mac.name) { () async throws(MacFailure) in
            try await finish(
                .machine(machine.description, order), on: snapshot, reason: reasons.power(name, snapshot.mac.name))
        }
    }

    // Returns once the job ended there, with why it failed. The same key is the same order after a cut.
    private func finish(_ order: MacOrder, on mac: MacSnapshot, reason: String) async throws(MacFailure) {
        guard case .job(var job) = try await library.carryOut(order, on: mac.id, key: OrderKey(), reason: reason)
        else { return }
        while true {
            switch job.state {
            case .succeeded, .other: return
            case .cancelled:
                throw .refused(MacProblem(code: "cancelled", title: "“\(mac.mac.name)” stopped it.", detail: nil))
            case .failed(let problem):
                throw .refused(problem ?? MacProblem(code: "failed", title: job.title, detail: nil))
            case .running: break
            }
            guard (try? await Task.sleep(for: Self.look)) != nil else { return }
            job = try await library.read(mac.id) { [id = job.id] link throws(MacFailure) in try await link.job(id) }
        }
    }
}

extension Explanation {
    init(_ failure: MacFailure, mac: String) {
        if case .refused(let problem) = failure {
            self.init(code: problem.code, problem: problem.title, suggestion: problem.detail)
        } else {
            self.init(ServiceError.remoteUnavailable(failure.reason(mac)))
        }
    }
}

extension OtherMac {
    init?(_ snapshot: MacSnapshot) {
        guard let id = RemoteDeviceID(snapshot.id) else { return nil }
        self.init(
            id: id, name: snapshot.mac.name, isReachable: snapshot.state.isConnected && snapshot.isCurrent,
            machines: (snapshot.machines ?? []).compactMap(RemoteMachine.init),
            problem: snapshot.state.failure.map { $0.reason(snapshot.mac.name).sentence },
            questions: snapshot.questions.compactMap(ApprovalRequest.init))
    }
}

extension String {
    fileprivate var sentence: String {
        let start = prefix(1).uppercased() + dropFirst()
        return last.map { ".!?”".contains($0) } == true ? start : start + "."
    }
}

extension RemoteMachine {
    // Nil for a template, which has no window.
    init?(_ machine: MachineSummary) {
        guard !machine.isTemplate, let id = VirtualMachineID(machine.id) else { return nil }
        let system: GuestOperatingSystem? =
            switch machine.system {
            case .linux: .linux
            case .macOS: .macOS
            case .windows: .windows
            case .freeBSD: .freeBSD
            case .other: nil
            }
        self.init(
            id: id, name: machine.name, state: VirtualMachineState(machine.state), system: system,
            control: machine.agent.map { ControlSummary(holder: "“\($0.name)”", name: $0.name, isPaused: $0.isPaused) })
    }
}

extension VirtualMachineState {
    init(_ state: MachineState) {
        switch state {
        case .starting, .waitingToStart: self = .starting
        case .running: self = .running
        case .paused: self = .paused
        case .stopping: self = .stopping
        case .off: self = .stopped
        case .failed: self = .failed
        case .suspended: self = .suspended
        // Nothing here acts on a state it doesn't know.
        case .offline, .other: self = .offline
        }
    }
}

extension RemoteSessionUndo {
    init?(_ undo: SessionUndo) {
        guard let snapshot = UUID(uuidString: undo.snapshotID) else { return nil }
        let saved: SavedBeforeRevert? =
            switch undo.savesFirst {
            case .disk: .disk(runningWorkIsLost: undo.turnsOff)
            case .diskAndMemory: .wholeMachine
            case .nothing, .other: nil
            }
        self.init(snapshot: snapshot, createdAt: undo.returnsTo, agent: undo.agent, savedFirst: saved)
    }
}
