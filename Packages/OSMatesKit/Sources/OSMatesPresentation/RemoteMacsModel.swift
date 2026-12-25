import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

@MainActor
@Observable
public final class RemoteMacsModel {
    public struct Mac: Identifiable, Hashable, Sendable {
        public var id: RemoteDeviceID
        public var name: String
        public var reachable: Bool
        public var machines: [RemoteMachine]
        public var problem: Explanation?
    }

    public struct Alerts {
        public var remind: @MainActor (WaitingQuestion) -> Void
        public var withdraw: @MainActor (ApprovalID) -> Void

        public init(
            remind: @escaping @MainActor (WaitingQuestion) -> Void = { _ in },
            withdraw: @escaping @MainActor (ApprovalID) -> Void = { _ in }
        ) {
            self.remind = remind
            self.withdraw = withdraw
        }
    }

    public private(set) var macs: [Mac] = []
    // Each Mac's questions, answered there.
    public private(set) var approvals: [RemoteDeviceID: ApprovalModel] = [:]
    @ObservationIgnored private let feed: any OtherMacsFeed
    @ObservationIgnored private let alerts: Alerts
    @ObservationIgnored private var fed: [RemoteDeviceID: (questions: FedQuestions, reading: Task<Void, Never>)] = [:]
    @ObservationIgnored private var following: Task<Void, Never>?

    public init(feed: any OtherMacsFeed, alerts: Alerts = Alerts()) {
        self.feed = feed
        self.alerts = alerts
    }

    // Sign In from the password the other Mac keeps, typed there; it takes up to 3 minutes (ADR-0034, ADR-0174).
    public func signIn(_ machine: VirtualMachineID, on mac: RemoteDeviceID, assumingLocked: Bool) async throws
        -> Verification.Status
    {
        try await feed.signIn(machine, on: mac, locked: assumingLocked)
    }

    public func control(_ change: PersonControl, of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws {
        try await feed.control(change, of: machine, on: mac)
    }

    public func sessionUndo(of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws -> RemoteSessionUndo? {
        try await feed.sessionUndo(of: machine, on: mac)
    }

    // A refusal for a newer session snapshot asks the person again, as the machine's window does (ADR-0077 point 10).
    public func undoAgentSession(
        of machine: VirtualMachineID, on mac: RemoteDeviceID, from undo: RemoteSessionUndo,
        confirming confirm: (RemoteSessionUndo) async -> Bool
    ) async throws {
        var undo = undo
        while await confirm(undo) {
            if try await feed.undoSession(of: machine, on: mac, expecting: undo.snapshot) { return }
            guard let next = try await feed.sessionUndo(of: machine, on: mac), next.snapshot != undo.snapshot
            else { throw ServiceError.remoteUnavailable("the agent's session changed") }
            undo = next
        }
    }

    // A shutdown waits for the guest, Windows' updates included (ADR-0060).
    public func power(_ action: RemoteMachinePower, of machine: VirtualMachineID, on mac: RemoteDeviceID)
        async throws
    {
        try await feed.power(action, of: machine, on: mac)
    }

    // Once for the app's life, as the person's own questions are followed (ADR-0111).
    @discardableResult
    public func follow() -> Task<Void, Never> {
        if let following { return following }
        let task = Task { [weak self, feed] in
            for await macs in feed.macs() { self?.show(macs) }
        }
        following = task
        return task
    }

    // Each Mac's list is whole, so a question that isn't in it any more ended.
    private func show(_ list: [OtherMac]) {
        for gone in fed.keys where !list.contains(where: { $0.id == gone }) {
            fed.removeValue(forKey: gone)?.reading.cancel()
            for question in approvals.removeValue(forKey: gone)?.questions ?? [] { alerts.withdraw(question.id) }
        }
        macs = list.map {
            Mac(id: $0.id, name: $0.name, reachable: $0.isReachable, machines: $0.machines, problem: $0.problem)
        }
        for mac in list {
            let questions: FedQuestions
            if let known = fed[mac.id] {
                questions = known.questions
            } else {
                let (id, name) = (mac.id, mac.name)
                questions = FedQuestions { [feed] question, answer in
                    try await feed.answer(question, on: id, with: answer)
                }
                let model = ApprovalModel(
                    access: questions,
                    alerts: ApprovalModel.Alerts(
                        remind: { [alerts] question in
                            alerts.remind(WaitingQuestion(question, mac: id, macName: name))
                        },
                        withdraw: { [alerts] id in alerts.withdraw(id) }))
                approvals[id] = model
                fed[id] = (questions, model.follow())
            }
            // What a Mac out of reach asked may be answered there meanwhile.
            if mac.isReachable { questions.show(mac.questions) }
        }
    }
}
