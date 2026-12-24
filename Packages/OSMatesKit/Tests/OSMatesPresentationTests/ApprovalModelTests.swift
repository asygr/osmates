import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesPresentation

@MainActor
@Suite(.timeLimit(.minutes(1))) struct ApprovalModelTests {
    final class Questions: AgentAccessService, Sendable {
        let pending = Mutex<[[ApprovalRequest]]>([])
        let answers = Mutex<[(ApprovalID, ApprovalAnswer)]>([])
        let asked = Mutex(0)
        let failure = Mutex<ServiceError?>(nil)

        func permissions() async throws -> AgentPermissions { AgentPermissions() }
        func grant(_ request: GrantRequest) async throws -> PermissionGrant { throw CancellationError() }
        func revoke(_ request: RevokeRequest) async throws -> Int { 0 }
        func approvals(after sequence: UInt64?, waiting wait: Duration) async throws -> [ApprovalRequest] {
            asked.withLock { $0 += 1 }
            let next = pending.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            guard let next else {
                try await Task.sleep(for: .seconds(30))
                return []
            }
            return next
        }
        func answer(_ id: ApprovalID, with answer: ApprovalAnswer) async throws {
            if let failure = failure.withLock({ $0 }) { throw failure }
            answers.withLock { $0.append((id, answer)) }
        }
        func waitForApproval(_ id: ApprovalID, waiting wait: Duration, keepingOpen: Bool) async throws -> Bool { true }
        func machineAccess() async throws -> [VirtualMachineID: MachineAccess] { [:] }
    }

    static func question(
        _ sequence: UInt64, state: ApprovalState = .pending, id: ApprovalID = ApprovalID(),
        kind: AgentClient.Kind = .team, subject: ApprovalSubject = .machine(VirtualMachineID(), name: "dev", shares: [])
    ) -> ApprovalRequest {
        ApprovalRequest(
            id: id, sequence: sequence, client: AgentClient(key: "k", kind: kind, name: "claude-code"),
            subject: subject, createdAt: Date(timeIntervalSince1970: 1), state: state)
    }

    // The app follows questions from its launch to its quit, also while no window shows (ADR-0111).
    @Test func followsOnce() async throws {
        let questions = Questions()
        questions.pending.withLock { $0 = [[Self.question(1)]] }
        let model = ApprovalModel(access: questions)
        let caller = Task { model.follow() }
        let following = await caller.value
        caller.cancel()

        #expect(model.follow() == following)
        try await eventually(timeout: .seconds(10)) {
            model.questions.count == 1 && questions.asked.withLock { $0 } == 2
        }
        #expect(!following.isCancelled)
        following.cancel()
    }

    @Test func aQuestionAnsweredElsewhereGoes() {
        let id = ApprovalID()
        var withdrawn: [ApprovalID] = []
        let model = ApprovalModel(access: Questions(), alerts: .init(withdraw: { withdrawn.append($0) }))
        model.take([Self.question(1, id: id)])
        #expect(model.questions.map(\.id) == [id])

        model.take([Self.question(2, state: .denied, id: id)])
        #expect(model.questions.isEmpty && withdrawn == [id])
    }

    @Test func aQuestionNobodyAnswersIsANotificationAfterThirtySeconds() async throws {
        let clock = ManualClock()
        var reminded: [ApprovalID] = []
        let model = ApprovalModel(
            access: Questions(), alerts: .init(remind: { reminded.append($0.id) }), clock: clock)
        let first = Self.question(1)
        model.take([first])
        try await eventually(timeout: .seconds(10)) { clock.sleepers == 1 }

        clock.advance(by: .seconds(20))
        let second = Self.question(2)
        model.take([second])
        try await eventually(timeout: .seconds(10)) { clock.sleepers == 2 }
        #expect(reminded.isEmpty)

        clock.advance(by: .seconds(10))
        try await eventually(timeout: .seconds(10)) { reminded == [first.id] }
        #expect(clock.sleepers == 1)

        clock.advance(by: .seconds(20))
        try await eventually(timeout: .seconds(10)) { reminded == [first.id, second.id] }
    }

    @Test func anAnswerWithdrawsTheNotificationAndTheWaitForIt() async throws {
        let clock = ManualClock()
        let access = Questions()
        var reminded: [ApprovalID] = []
        var withdrawn: [ApprovalID] = []
        let model = ApprovalModel(
            access: access,
            alerts: .init(remind: { reminded.append($0.id) }, withdraw: { withdrawn.append($0) }), clock: clock)
        let late = Self.question(1)
        model.take([late])
        try await eventually(timeout: .seconds(10)) { clock.sleepers == 1 }
        clock.advance(by: .seconds(30))
        try await eventually(timeout: .seconds(10)) { reminded == [late.id] }

        try await model.answer(late.id, with: .allow(.always))
        #expect(withdrawn == [late.id] && access.answers.withLock { $0.map(\.0) } == [late.id])

        let early = Self.question(2)
        model.take([early])
        try await eventually(timeout: .seconds(10)) { clock.sleepers == 1 }
        try await model.answer(early.id, with: .deny)
        try await eventually(timeout: .seconds(10)) { clock.sleepers == 0 }
        clock.advance(by: .seconds(60))
        #expect(reminded == [late.id] && withdrawn == [late.id, early.id])
    }

    @Test func anAnswerThatFailsKeepsTheQuestion() async {
        let access = Questions()
        access.failure.withLock { $0 = .remoteUnavailable("away") }
        let model = ApprovalModel(access: access)
        let question = Self.question(1)
        model.take([question])
        await #expect(throws: ServiceError.self) { try await model.answer(question.id, with: .deny) }
        #expect(model.questions == [question])
    }
}
