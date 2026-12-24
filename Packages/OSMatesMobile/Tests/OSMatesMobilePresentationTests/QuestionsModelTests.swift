import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesMobileTesting
import Testing

@testable import OSMatesMobilePresentation

@Suite(.timeLimit(.minutes(1))) final class QuestionsModelTests {
    let connector = ScriptedConnector()
    let link = FakeLink()
    let question = AgentQuestion.sample()
    // Its questions get no news once it is gone.
    private var library: LibraryModel?

    init() { link.set(questions: [question]) }

    func library(
        _ cloud: FakeCloud = FakeCloud(), notices: FakeNotices = FakeNotices(), isReached: Bool = true
    ) async throws -> LibraryModel {
        let library = LibraryModel(
            desk: QuestionDesk(
                library: MacLibrary(
                    store: MemoryStore([.sample()]), connector: connector, paths: FakePaths(), clock: ManualClock()),
                signer: FakeSigner(), cloud: cloud, store: MemoryQuestionStore(), notices: notices),
            shells: FakeShells())
        // Each try takes one, an answer's own connection too.
        if isReached { connector.answer(link) } else { for _ in 0..<5 { connector.answer(.unreachable) } }
        library.start()
        link.send(.caughtUp)
        #expect(try await eventually { library.mac("studio")?.isCurrent == isReached })
        self.library = library
        return library
    }

    @Test func waitingQuestionsStandOldestFirstAndOthersApart() async throws {
        link.set(questions: [
            .sample("new"), .sample("old", askedAt: .now - 60),
            AgentQuestion.sample("late", askedAt: .now - 900).closed(.expired, by: .mac),
            AgentQuestion.sample("closed").closed(.allowed, by: .otherDevice),
        ])
        let questions = try await library().questions
        #expect(questions.waiting.map(\.id) == ["old", "new"])
        #expect(questions.earlier.map(\.id) == ["closed", "late"])
    }

    // This device's clock says nothing against a Mac that is connected.
    @Test func aConnectedMacSaysWhatWaits() async throws {
        let late = AgentQuestion.sample(askedAt: .now - 900)
        link.set(questions: [late])
        let questions = try await library().questions
        #expect(questions.waiting == [late])
        #expect(questions.timeLeft(of: late) == nil && questions.timeLeft(of: question) != nil)
    }

    // A Mac out of reach has no list, so iCloud's stands in for it.
    @Test func aQuestionOnlyInICloudIsShownForAMacOutOfReach() async throws {
        let cloud = FakeCloud(.ready(account: "me"), questions: [question])
        let questions = try await library(cloud, isReached: false).questions
        await questions.refresh()
        #expect(try await eventually { questions.waiting.map(\.id) == ["q1"] })
        #expect(await questions.answer(.deny, to: question, reason: ""))
        #expect(try await eventually { questions.status(of: question) == .sent(.deny) })
        #expect(questions.waiting.isEmpty)
    }

    @Test func anAnswerShowsHowItEnded() async throws {
        let questions = try await library().questions
        #expect(await questions.answer(.session, to: question, reason: ""))
        guard case .ended(let closing) = questions.status(of: question) else { return #expect(Bool(false)) }
        #expect(closing.reason == .allowed && closing.by == .thisDevice)
    }

    @Test func aFailureStaysAndACancelledConfirmationSaysNothing() async throws {
        let questions = try await library().questions
        link.refuseAnswers(.unreachable, .keys(.cancelled))
        #expect(await !questions.answer(.session, to: question, reason: ""))
        #expect(questions.failure(of: question) == .notSent(.unreachable))
        #expect(questions.status(of: question) == .waiting)
        #expect(await !questions.answer(.session, to: question, reason: ""))
        #expect(questions.failure(of: question) == nil)
    }

    @Test func onlyAQuestionThatCameWhileConnectedIsNews() async throws {
        let questions = try await library().questions
        #expect(questions.arrived == nil)
        link.set(questions: [question, .sample("q2")])
        link.send(.question)
        #expect(try await eventually { questions.arrived?.id == "q2" })
        link.set(questions: [question, AgentQuestion.sample("q2").closed(.withdrawn, by: .mac)])
        link.send(.question)
        #expect(try await eventually { questions.arrived == nil })
    }

    @Test func aQuestionsTimeIsUpWithoutAWordFromItsMac() async throws {
        let short = AgentQuestion.sample(lasting: 1.5)
        let questions = try await library(
            FakeCloud(.ready(account: "me"), questions: [short]), isReached: false
        ).questions
        await questions.refresh()
        #expect(try await eventually { questions.earlier.map(questions.status) == [.timeUp] })
        #expect(questions.waiting.isEmpty)
    }

    @Test func whatWasAllowedElsewhereIsSaid() {
        let always = QuestionAnswer(isAllowed: true, scopes: ["observe", "exec_admin"], duration: "always")
        let allowed = question.closed(.allowed, by: .otherDevice, decision: always)
        #expect(allowed.allowedDuration?.title == "Always")
        #expect(allowed.allowedScopes.map(\.id) == ["observe", "exec_admin"])
        let denied = question.closed(.denied, by: .otherDevice, decision: .deny)
        #expect(denied.allowedDuration == nil && denied.allowedScopes.isEmpty)
    }

    // MARK: - Notifications

    @Test(arguments: [
        (CloudState.notInThisBuild, NotificationPermission.allowed, QuestionsModel.Notifications.notInThisBuild),
        (.noAccount, .allowed, .noAccount), (.ready(account: "me"), .denied, .denied),
        (.ready(account: "me"), .notAsked, .off),
    ])
    func notificationsSayWhyTheyAreNotOn(
        _ cloud: CloudState, _ permission: NotificationPermission, _ expected: QuestionsModel.Notifications
    ) async throws {
        let questions = try await library(FakeCloud(cloud), notices: FakeNotices(permission)).questions
        await questions.refresh()
        #expect(try await eventually { questions.notifications == expected })
    }

    @Test func aMacThatCannotPushSaysWhy() async throws {
        let problem = MacProblem(code: "notInThisBuild", title: "Not in this build.")
        link.refuseNotifications(problem)
        let questions = try await library(FakeCloud(.ready(account: "me"))).questions
        await questions.setNotifications(true)
        #expect(try await eventually { questions.notifications == .on })
        #expect(try await eventually { questions.notificationIssues.map(\.issue) == [.problem(problem)] })
    }

    @Test func notificationsAreNotOnUntilICloudDidItsPart() async throws {
        let cloud = FakeCloud(.ready(account: "me"))
        await cloud.refuseSubscriptions()
        let questions = try await library(cloud).questions
        await questions.setNotifications(true)
        #expect(try await eventually { questions.notifications == .notTurnedOn })
    }

    @Test func aMacThatWasNotToldYetSaysSo() async throws {
        let questions = try await library(FakeCloud(.ready(account: "me")), isReached: false).questions
        await questions.setNotifications(true)
        #expect(try await eventually { questions.notificationIssues.map(\.issue) == [.notTold] })
    }

    // MARK: - A question's page

    @Test func theQuickAllowNeedsNoConfirmationAndMoreDoes() async throws {
        let model = QuestionModel(question, in: try await library().questions)
        #expect(model.allow == .session && !model.needsConfirmation)
        model.added = ["exec_admin"]
        #expect(model.needsConfirmation && model.allow.scopes == ["observe", "exec_admin"])
        model.added = []
        model.duration = "always"
        #expect(model.needsConfirmation)
    }
}
