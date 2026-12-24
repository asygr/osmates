import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesPresentation

@MainActor
@Suite(.timeLimit(.minutes(1))) struct AgentQuestionsTests {
    let channel = FakeLineChannel()
    let clock = ManualClock()

    func questions() async throws -> (AgentQuestions, ApprovalModelTests.Questions) {
        let local = ApprovalModelTests.Questions()
        let channel = channel
        let remoteMacs = RemoteMacsModel(
            devices: FakeRemoteDeviceService(
                devices: RemoteDevices(thisMac: nil, paired: [], reached: [RemoteMacsModelTests.studio])),
            connect: { _ in channel },
            timing: RemoteMacsModel.Timing(devices: .milliseconds(20), retry: .milliseconds(20)))
        await remoteMacs.reload()
        let approvals = ApprovalModel(access: local)
        return (AgentQuestions(approvals: approvals, remoteMacs: remoteMacs, clock: clock), local)
    }

    func ask(_ question: ApprovalRequest, on questions: AgentQuestions) async throws {
        let count = questions.all.count
        channel.deliver(DeviceFrames.encode(DeviceEvent.questions([question])))
        try await eventually(timeout: .seconds(5)) { questions.all.count == count + 1 }
    }

    @Test func thisMacsQuestionsComeFirstUntilAnotherIsAskedFor() async throws {
        let (questions, _) = try await questions()
        let first = ApprovalModelTests.question(1)
        let second = ApprovalModelTests.question(2)
        questions.approvals.take([first, second])
        let paired = ApprovalModelTests.question(3)
        try await ask(paired, on: questions)

        #expect(questions.all.map(\.question.id) == [first.id, second.id, paired.id])
        #expect(questions.current?.question.id == first.id && questions.others == 2)
        let fromStudio = try #require(questions.all.last)
        #expect(fromStudio.macName == "Studio" && fromStudio.mac == RemoteMacsModelTests.studio.id)

        #expect(questions.bringFirst(fromStudio.id))
        #expect(questions.all.map(\.question.id) == [paired.id, first.id, second.id])
        #expect(!questions.bringFirst(.init(ApprovalID())), "one no longer open")
        #expect(!questions.bringFirst(.init(paired.id)), "that Mac's, not this one's")
        #expect(questions.current?.id == fromStudio.id)
    }

    @Test func aQuestionTakesAnAnswerOnlyAfterASecondOnScreen() async throws {
        let (questions, _) = try await questions()
        let shown = WaitingQuestion(ApprovalModelTests.question(1))
        questions.approvals.take([shown.question])

        let showing = Task { await questions.appeared(shown) }
        try await eventually(timeout: .seconds(5)) { clock.sleepers == 1 }
        clock.advance(by: .milliseconds(999))
        #expect(!questions.isAnswerable(shown) && clock.sleepers == 1)
        clock.advance(by: .milliseconds(1))
        await showing.value
        #expect(questions.isAnswerable(shown))

        let next = WaitingQuestion(ApprovalModelTests.question(2))
        let taking = Task { await questions.appeared(next) }
        try await eventually(timeout: .seconds(5)) { clock.sleepers == 1 }
        #expect(!questions.isAnswerable(next) && !questions.isAnswerable(shown))
        clock.advance(by: .seconds(1))
        await taking.value
        #expect(questions.isAnswerable(next))

        questions.disappeared()
        #expect(!questions.isAnswerable(next), "a second again when the panel comes back")
    }

    @Test func aQuestionTakenOffScreenBeforeItsSecondStaysUnanswerable() async throws {
        let (questions, _) = try await questions()
        let shown = WaitingQuestion(ApprovalModelTests.question(1))
        let showing = Task { await questions.appeared(shown) }
        try await eventually(timeout: .seconds(5)) { clock.sleepers == 1 }
        showing.cancel()
        await showing.value
        clock.advance(by: .seconds(1))
        #expect(!questions.isAnswerable(shown))
    }

    @Test func eachQuestionIsAnsweredWhereItWasAsked() async throws {
        let (questions, local) = try await questions()
        let mine = ApprovalModelTests.question(1)
        questions.approvals.take([mine])
        let paired = ApprovalModelTests.question(2)
        try await ask(paired, on: questions)

        try await questions.answer(try #require(questions.current).id, with: .deny)
        #expect(local.answers.withLock { $0.map(\.0) } == [mine.id])

        let remote = try #require(questions.current)
        #expect(remote.mac == RemoteMacsModelTests.studio.id)
        let answering = Task { try await questions.answer(remote.id, with: .allow(.session)) }
        try await eventually(timeout: .seconds(5)) {
            channel.sent == [DeviceFrames.encode(DeviceEventRequest.answer(paired.id, .allow(.session)))]
        }
        channel.deliver(DeviceFrames.encode(DeviceEvent.answered(paired.id, failure: nil)))
        try await answering.value
        #expect(questions.current == nil && questions.others == 0)
    }

    @Test func aNotificationsAllowGivesTheLengthItNamed() async throws {
        let (questions, local) = try await questions()
        let known = ApprovalModelTests.question(1)
        let unsigned = ApprovalModelTests.question(2, kind: .unsigned)
        questions.approvals.take([known, unsigned])

        await questions.allow(.init(known.id))
        await questions.allow(.init(unsigned.id))
        #expect(
            local.answers.withLock { $0.map(\.1) } == [.allow(known.durations[0]), .allow(unsigned.durations[0])])
        #expect(known.durations[0] == .always && unsigned.durations[0] == .day)
        #expect(questions.current == nil)
    }

    @Test func aNotificationNeverAllowsADeletion() async throws {
        let (questions, local) = try await questions()
        let deletion = ApprovalModelTests.question(
            1, subject: .deleteMachine(VirtualMachineID(), name: "dev", snapshots: 2))
        let other = ApprovalModelTests.question(2)
        questions.approvals.take([other, deletion])
        var presented = 0
        questions.present = { presented += 1 }

        await questions.allow(.init(deletion.id))
        #expect(local.answers.withLock { $0.isEmpty } && presented == 1)
        #expect(questions.current?.question.id == deletion.id)
        await questions.deny(.init(deletion.id))
        #expect(local.answers.withLock { $0.map(\.1) } == [.deny])
    }

    @Test func aNotificationsAnswerThatFailsShowsTheQuestionWithWhy() async throws {
        let (questions, local) = try await questions()
        let mine = ApprovalModelTests.question(1)
        let second = ApprovalModelTests.question(2)
        questions.approvals.take([mine, second])
        var presented = 0
        questions.present = { presented += 1 }
        local.failure.withLock { $0 = .remoteUnavailable("osmatesd did not answer") }

        let id = WaitingQuestion.ID(second.id)
        await questions.deny(id)
        #expect(presented == 1 && questions.current?.id == id)
        #expect(questions.failures[id]?.description.contains("osmatesd did not answer") == true)

        local.failure.withLock { $0 = nil }
        try await questions.answer(id, with: .deny)
        #expect(questions.failures.isEmpty && questions.current?.question.id == mine.id)
    }
}
