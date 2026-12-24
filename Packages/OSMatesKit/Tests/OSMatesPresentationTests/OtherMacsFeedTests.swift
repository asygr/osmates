import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesPresentation
import OSMatesTesting
import Testing

// The windows and sheets about other Macs over their remote API (ADR-0279).
@MainActor @Suite(.timeLimit(.minutes(1))) struct OtherMacsFeedTests {
    final class Feed: OtherMacsFeed {
        enum Call: Equatable {
            case answer(ApprovalID, RemoteDeviceID, ApprovalAnswer)
            case undo(UUID)
        }

        let calls = Locked<[Call]>([])
        // What sessionUndo gives, the current one last.
        let undos = Locked<[RemoteSessionUndo]>([])
        private let stream: AsyncStream<[OtherMac]>
        private let list: AsyncStream<[OtherMac]>.Continuation

        init() { (stream, list) = AsyncStream.makeStream(of: [OtherMac].self) }

        func show(_ macs: OtherMac...) { list.yield(macs) }

        func macs() -> AsyncStream<[OtherMac]> { stream }
        func answer(_ question: ApprovalID, on mac: RemoteDeviceID, with answer: ApprovalAnswer) async throws {
            calls.withLock { $0.append(.answer(question, mac, answer)) }
        }
        func control(_ change: PersonControl, of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws {}
        func sessionUndo(of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws -> RemoteSessionUndo? {
            undos.withLock { $0.last }
        }
        func undoSession(
            of machine: VirtualMachineID, on mac: RemoteDeviceID, expecting snapshot: UUID
        ) async throws -> Bool {
            calls.withLock { $0.append(.undo(snapshot)) }
            return undos.withLock { $0.last?.snapshot } == snapshot
        }
        func signIn(
            _ machine: VirtualMachineID, on mac: RemoteDeviceID, locked: Bool
        ) async throws -> Verification.Status { .verified }
        func power(_ action: RemoteMachinePower, of machine: VirtualMachineID, on mac: RemoteDeviceID) async throws {}
    }

    struct Conversation: OtherMacConversation {
        let digits = "042917"
        let cancelled: Locked<Bool>
        let answer: @Sendable () async throws -> DeviceReference

        func finish() async throws -> DeviceReference { try await answer() }
        func cancel() async { cancelled.withLock { $0 = true } }
    }

    struct Pairing: OtherMacPairing {
        let cancelled = Locked(false)
        var answer: @Sendable () async throws -> DeviceReference = {
            DeviceReference(
                id: OtherMacsFeedTests.studio, name: "Studio", fingerprint: DeviceFingerprint(spki: Data("studio".utf8))
            )
        }

        func ask(_ address: String) async throws -> any OtherMacConversation {
            guard address == "studio.local" else { throw ServiceError.remoteUnavailable("Nobody answers.") }
            return Conversation(cancelled: cancelled, answer: answer)
        }
    }

    struct SlowPairing: OtherMacPairing {
        let asked = Locked<CheckedContinuation<Void, Never>?>(nil)
        let cancelled = Locked(false)

        func ask(_ address: String) async throws -> any OtherMacConversation {
            await withCheckedContinuation { continuation in asked.withLock { $0 = continuation } }
            return Conversation(cancelled: cancelled) { throw CancellationError() }
        }
    }

    nonisolated static let studio = RemoteDeviceID("3Qm0bV5cYw7nJrT1kXhE9uLsA2dPfGz8oHiKjRtNe4M")!
    let feed = Feed()

    @Test func aMacsMachinesShowUntilItLeavesTheList() async throws {
        let model = RemoteMacsModel(feed: feed)
        model.follow()
        let machine = RemoteMachine(id: VirtualMachineID(), name: "dev", state: .running)
        feed.show(OtherMac(id: Self.studio, name: "Studio", isReachable: true, machines: [machine]))
        try await eventually(timeout: .seconds(10)) { model.macs.first?.machines == [machine] }
        // Out of reach, what is known of it stays.
        feed.show(
            OtherMac(
                id: Self.studio, name: "Studio", isReachable: false, machines: [machine],
                problem: Explanation(problem: "No answer.")))
        try await eventually(timeout: .seconds(10)) { model.macs.first?.reachable == false }
        #expect(model.macs.first?.machines == [machine] && model.macs.first?.problem?.problem == "No answer.")
        feed.show()
        try await eventually(timeout: .seconds(10)) { model.macs.isEmpty && model.approvals.isEmpty }
    }

    @Test func aQuestionIsAnsweredThereAndTakenAwayWhenItEndsElsewhere() async throws {
        let withdrawn = Locked<[ApprovalID]>([])
        let model = RemoteMacsModel(
            feed: feed,
            alerts: RemoteMacsModel.Alerts(withdraw: { id in withdrawn.withLock { $0.append(id) } }))
        let questions = AgentQuestions(
            approvals: ApprovalModel(access: FakeAgentAccess()), remoteMacs: model)
        model.follow()
        let (first, second) = (ApprovalModelTests.question(1), ApprovalModelTests.question(2))
        feed.show(OtherMac(id: Self.studio, name: "Studio", isReachable: true, questions: [first, second]))
        try await eventually(timeout: .seconds(10)) { questions.all.map(\.question) == [first, second] }
        #expect(questions.current?.macName == "Studio")

        try await questions.answer(WaitingQuestion.ID(first.id, mac: Self.studio), with: .deny)
        #expect(feed.calls.withLock { $0 } == [.answer(first.id, Self.studio, .deny)])
        // A Mac out of reach says nothing about its questions.
        feed.show(OtherMac(id: Self.studio, name: "Studio", isReachable: false))
        try await eventually(timeout: .seconds(10)) { model.macs.first?.reachable == false }
        #expect(questions.current?.question.id == second.id)
        feed.show(OtherMac(id: Self.studio, name: "Studio", isReachable: true))
        try await eventually(timeout: .seconds(10)) { questions.current == nil }
        #expect(withdrawn.withLock { $0 }.contains(second.id))
    }

    @Test func undoAsksAgainAboutANewerSnapshot() async throws {
        let model = RemoteMacsModel(feed: feed)
        func undo() -> RemoteSessionUndo {
            RemoteSessionUndo(snapshot: UUID(), createdAt: .now, agent: "agent", savedFirst: nil)
        }
        let (old, new) = (undo(), undo())
        feed.undos.withLock { $0 = [new] }
        var asked: [UUID] = []
        try await model.undoAgentSession(of: VirtualMachineID(), on: Self.studio, from: old) {
            asked.append($0.snapshot)
            return true
        }
        #expect(asked == [old.snapshot, new.snapshot])
        #expect(feed.calls.withLock { $0 } == [.undo(old.snapshot), .undo(new.snapshot)])
    }

    @Test func theDigitsAreComparedHereBeforeAnythingIsKept() async throws {
        let pairing = Pairing()
        let model = PairingModel(pairing: pairing)
        await model.join("studio.local")
        #expect(model.joining == .compare(digits: "042917"))
        model.leave()
        try await eventually(timeout: .seconds(10)) { pairing.cancelled.withLock { $0 } }
        #expect(model.joining == nil)

        await model.join("studio.local")
        await model.digitsMatch()
        #expect(model.joining == .kept(name: "Studio"))
    }

    @Test func anUndoThePersonCancelsSendsNothing() async throws {
        let model = RemoteMacsModel(feed: feed)
        let undo = RemoteSessionUndo(snapshot: UUID(), createdAt: .now, agent: "agent", savedFirst: nil)
        try await model.undoAgentSession(of: VirtualMachineID(), on: Self.studio, from: undo) { _ in false }
        #expect(feed.calls.withLock { $0 }.isEmpty)
    }

    // The sheet closed before the other Mac answered.
    @Test func aLateAnswerIsCancelledAndChangesNothing() async throws {
        let pairing = SlowPairing()
        let model = PairingModel(pairing: pairing)
        let joining = Task { await model.join("studio.local") }
        try await eventually(timeout: .seconds(10)) { pairing.asked.withLock { $0 != nil } }
        model.leave()
        pairing.asked.withLock { $0 }?.resume()
        await joining.value
        try await eventually(timeout: .seconds(10)) { pairing.cancelled.withLock { $0 } }
        #expect(model.joining == nil)
    }

    @Test func aPairingThatFailsSaysWhy() async {
        let refusing = Pairing { throw ServiceError.remoteUnavailable("Studio’s person said no.") }
        let model = PairingModel(pairing: refusing)
        for address in ["studio.local", "nobody.local"] {
            await model.join(address)
            await model.digitsMatch()
            guard case .failed? = model.joining else {
                Issue.record("\(String(describing: model.joining))")
                return
            }
        }
    }
}
