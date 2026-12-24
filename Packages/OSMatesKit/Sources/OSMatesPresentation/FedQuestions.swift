import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// Another Mac's questions, for the model that shows this Mac's too.
final class FedQuestions: AgentAccessService, Sendable {
    private struct State {
        var shown: [ApprovalID: ApprovalRequest] = [:]
        var batches: [[ApprovalRequest]] = []
    }

    private let send: @Sendable (ApprovalID, ApprovalAnswer) async throws -> Void
    private let state = Mutex(State())

    init(send: @escaping @Sendable (ApprovalID, ApprovalAnswer) async throws -> Void) {
        self.send = send
    }

    // One that left the list ended without a word.
    func show(_ questions: [ApprovalRequest]) {
        let now = Dictionary(questions.map { ($0.id, $0) }) { $1 }
        state.withLock { state in
            var news = questions.filter { state.shown[$0.id] != $0 }
            for gone in state.shown.values where now[gone.id] == nil && !gone.state.isFinal {
                var ended = gone
                ended.state = .expired
                news.append(ended)
            }
            state.shown = now
            guard !news.isEmpty else { return }
            state.batches.append(news.sorted { $0.createdAt < $1.createdAt })
        }
    }

    func approvals(after sequence: UInt64?, waiting wait: Duration) async throws -> [ApprovalRequest] {
        let deadline = ContinuousClock.now + wait
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let batch = state.withLock({ $0.batches.isEmpty ? nil : $0.batches.removeFirst() }) { return batch }
            try await Task.sleep(for: .milliseconds(100))
        }
        return []
    }

    func answer(_ id: ApprovalID, with answer: ApprovalAnswer) async throws { try await send(id, answer) }

    private static let notHere = ServiceError.deviceNotAllowed("a paired Mac only lists and answers its questions")

    func permissions() async throws -> AgentPermissions { throw Self.notHere }
    func grant(_ request: GrantRequest) async throws -> PermissionGrant { throw Self.notHere }
    func revoke(_ request: RevokeRequest) async throws -> Int { throw Self.notHere }
    func waitForApproval(_ id: ApprovalID, waiting wait: Duration, keepingOpen: Bool) async throws -> Bool {
        throw Self.notHere
    }
    func machineAccess() async throws -> [VirtualMachineID: MachineAccess] { throw Self.notHere }
}
