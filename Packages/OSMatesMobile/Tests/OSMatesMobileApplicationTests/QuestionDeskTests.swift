import Foundation
import OSMatesMobileDomain
import OSMatesMobileTesting
import Testing

@testable import OSMatesMobileApplication

@Suite(.timeLimit(.minutes(1))) struct QuestionDeskTests {
    let connector = ScriptedConnector()
    let link = FakeLink()
    let signer = FakeSigner(known: [.sample()])
    let store = MemoryQuestionStore()
    let notices = FakeNotices()
    let clock = ManualClock()
    let question = AgentQuestion.sample()

    init() { link.set(questions: [question]) }

    func library(isStarted: Bool = true) async throws -> MacLibrary {
        let library = MacLibrary(
            store: MemoryStore([.sample()]), connector: connector, paths: FakePaths(), clock: clock)
        guard isStarted else { return library }
        connector.answer(link)
        await library.start()
        link.send(.caughtUp)
        #expect(try await eventually { await library.current.first?.questions.isEmpty == false })
        return library
    }

    func desk(
        _ library: MacLibrary, _ cloud: FakeCloud = FakeCloud(), clock: any Clock<Duration> = ContinuousClock()
    ) -> QuestionDesk {
        QuestionDesk(
            library: library, signer: signer, cloud: cloud, store: store, notices: notices, clock: clock)
    }

    // The Mac said before that it reads this iCloud.
    static let shared = KeptQuestions(
        wantsNotifications: true, sharedAccounts: ["studio": "me"], subscribedAccounts: ["me"])

    static let ready = CloudState.ready(account: "me")

    @Test func aConnectedMacGetsTheAnswerAndSaysHowItEnded() async throws {
        let library = try await library()
        let desk = desk(library)
        let outcome = try await desk.answer(.session, to: question)
        guard case .ended(let ended) = outcome else { return #expect(Bool(false), "\(outcome)") }
        #expect(ended.closing?.reason == .allowed)
        #expect(link.questionAnswers.map(\.isConfirmed) == [false])
        #expect(await library.current.first?.questions.first?.closing != nil)
        #expect(await store.kept.answers.isEmpty)
    }

    @Test func moreThanTheQuickAllowIsConfirmedWithItsWords() async throws {
        let desk = desk(try await library())
        let always = QuestionAnswer(isAllowed: true, scopes: ["observe"], duration: "always")
        _ = try await desk.answer(always, to: question, reason: "why")
        #expect(link.questionAnswers.map(\.isConfirmed) == [true] && signer.reasons == ["why"])
    }

    @Test func withoutTheMacTheSameAnswerGoesToICloud() async throws {
        await store.save(Self.shared)
        let (library, cloud) = (try await library(), FakeCloud(Self.ready))
        let desk = desk(library, cloud)
        link.refuseAnswers(.unreachable)
        #expect(try await desk.answer(.deny, to: question) == .waiting)
        #expect(await cloud.sent == link.questionAnswers)
        #expect(await store.kept.answers == link.questionAnswers)
    }

    // Nobody would read it there, and the person would believe it was sent.
    @Test(arguments: [KeptQuestions(), KeptQuestions(wantsNotifications: true, sharedAccounts: ["studio": "other"])])
    func aMacThatReadsNoICloudGetsNoAnswerThere(_ kept: KeptQuestions) async throws {
        await store.save(kept)
        let cloud = FakeCloud(Self.ready)
        let desk = desk(try await library(), cloud)
        link.refuseAnswers(.unreachable)
        await #expect(throws: AnswerFailure.notSent(.unreachable)) { try await desk.answer(.deny, to: question) }
        #expect(await cloud.sent.isEmpty)
    }

    @Test func aMacThatRefusesNotificationsGetsNoAnswerThroughICloud() async throws {
        link.refuseNotifications(MacProblem(code: "notificationsUnavailable", title: "Another account."))
        await store.save(Self.shared)
        let cloud = FakeCloud(Self.ready)
        let desk = desk(try await library(), cloud)
        await desk.follow()
        link.refuseAnswers(.unreachable)
        await #expect(throws: AnswerFailure.notSent(.unreachable)) { try await desk.answer(.deny, to: question) }
        #expect(await cloud.sent.isEmpty)
        #expect(await store.kept.sharedAccounts.isEmpty)
    }

    @Test func aQuestionFromICloudIsAnsweredThere() async throws {
        let cloud = FakeCloud(Self.ready, questions: [question])
        let desk = desk(try await library(), cloud)
        await desk.refresh()
        link.refuseAnswers(.unreachable)
        #expect(try await desk.answer(.deny, to: question) == .waiting)
    }

    @Test func aRefusalDoesNotGoToICloud() async throws {
        await store.save(Self.shared)
        let cloud = FakeCloud(Self.ready)
        let desk = desk(try await library(), cloud)
        let problem = MacFailure.refused(MacProblem(code: "notOffered", title: "No."))
        link.refuseAnswers(problem)
        await #expect(throws: AnswerFailure.refused(problem)) { try await desk.answer(.session, to: question) }
        link.refuseAnswers(.refused(MacProblem(code: MacProblem.questionChanged, title: "Changed.")))
        await #expect(throws: AnswerFailure.gone) { try await desk.answer(.session, to: question) }
        #expect(await cloud.sent.isEmpty)
        #expect(await store.kept.answers.isEmpty)
    }

    // In case the first one arrived after all.
    @Test func theSameAnswerAgainIsTheSameToken() async throws {
        let desk = desk(try await library())
        link.refuseAnswers(.unreachable, .unreachable)
        await #expect(throws: AnswerFailure.notSent(.unreachable)) { try await desk.answer(.session, to: question) }
        #expect(await store.kept.answers.isEmpty)
        await #expect(throws: AnswerFailure.notSent(.unreachable)) { try await desk.answer(.session, to: question) }
        _ = try await desk.answer(.deny, to: question)
        #expect(link.questionAnswers.map(\.id) == ["a1", "a1", "a2"])
    }

    @Test func anAnswerInICloudGoesToTheMacOnceItIsBack() async throws {
        await store.save(Self.shared)
        let desk = desk(try await library(), FakeCloud(Self.ready))
        link.refuseAnswers(.unreachable)
        _ = try await desk.answer(.session, to: question)
        await desk.follow()
        await desk.follow()
        #expect(link.questionAnswers.map(\.id) == ["a1", "a1"])
        #expect(await store.kept.answers.isEmpty)
    }

    // The first is refused for good and the second only for now.
    @Test func anAnswerTheMacRefusesLaterIsNotSentAnymore() async throws {
        await store.save(Self.shared)
        let desk = desk(try await library(), FakeCloud(Self.ready))
        link.refuseAnswers(.unreachable, .refused(MacProblem(code: "auditUnavailable", title: "Not now.")))
        _ = try await desk.answer(.session, to: question)
        await desk.follow()
        #expect(await store.kept.answers.count == 1)

        let other = AgentQuestion.sample("q2")
        link.set(questions: [question, other])
        link.refuseAnswers(.unreachable, .refused(MacProblem(code: MacProblem.questionChanged, title: "Changed.")))
        _ = try await desk.answer(.session, to: other)
        await desk.follow()
        #expect(await store.kept.answers.map(\.question) == [question.reference])
    }

    // While one answer's way to the Mac hangs, another question comes and is answered.
    @Test func anAnswerGivenWhileTheNewsIsWorkedThroughIsKept() async throws {
        await store.save(Self.shared)
        let library = try await library()
        let desk = desk(library, FakeCloud(Self.ready))
        link.refuseAnswers(.unreachable)
        _ = try await desk.answer(.session, to: question)

        link.holdNextAnswer()
        let following = Task { await desk.follow() }
        #expect(try await eventually { link.questionAnswers.count == 2 })
        let new = AgentQuestion.sample("q2")
        link.set(questions: [question, new])
        link.send(.question)
        #expect(try await eventually { await library.current.first?.questions.count == 2 })
        link.refuseAnswers(.unreachable)
        #expect(try await desk.answer(.deny, to: new) == .waiting)
        await desk.follow()
        link.letAnswersGo()
        await following.value
        #expect(link.questionAnswers.filter { $0.question == new.reference }.count == 2)
        #expect(await notices.waiting["studio"]?.contains("q2") != true)
        #expect(await store.kept.answers.isEmpty)
    }

    @Test func aKeptAnswerIsReadAtTheNextStart() async throws {
        let answer = SentAnswer(
            id: "a9", question: question.reference, answer: .deny, isConfirmed: false, sealed: "s",
            expiresAt: .now + 60)
        var late = answer
        (late.question.questionID, late.expiresAt) = ("q0", .now - 1)
        await store.save(KeptQuestions(answers: [answer, late], wantsNotifications: true))
        let desk = desk(try await library(isStarted: false))
        await desk.refresh()
        var updates = desk.updates.makeAsyncIterator()
        let state = await updates.next()
        #expect(state?.answers == [question.reference: answer] && state?.wantsNotifications == true)
    }

    // MARK: - From a notification

    // The button of a notification starts the app without its list of Macs or a connection.
    @Test func aNotificationsAnswerMakesItsOwnConnection() async throws {
        let desk = desk(try await library(isStarted: false))
        connector.answer(link)
        await desk.answerFromNotification(token: question.token, isAllowed: true)
        #expect(link.questionAnswers.map(\.answer) == [.session] && link.isClosed)
    }

    @Test func aNotificationHasOnlyTheQuickAllow() async throws {
        var careful = AgentQuestion.sample("q2")
        careful.quickAllow = nil
        let signer = FakeSigner(known: [careful])
        let desk = QuestionDesk(
            library: try await library(), signer: signer, cloud: FakeCloud(), store: store, notices: notices)
        await desk.answerFromNotification(token: careful.token, isAllowed: true)
        await desk.answerFromNotification(token: "somebody else's", isAllowed: false)
        #expect(link.questionAnswers.isEmpty)
        #expect(await notices.lost == [.failed, .failed])
    }

    @Test func aNotificationSaysThatItsAnswerWentNowhere() async throws {
        let desk = desk(try await library(isStarted: false))
        connector.answer(.unreachable)
        await desk.answerFromNotification(token: question.token, isAllowed: false)
        #expect(await notices.lost == [.notSent])
    }

    @Test func aNotificationSaysWhyItsAnswerDidNotCount() async throws {
        let desk = desk(try await library())
        link.refuseAnswers(
            .refused(MacProblem(code: "auditUnavailable", title: "No.")),
            .refused(MacProblem(code: MacProblem.noSuchQuestion, title: "Gone.")))
        for _ in 0..<2 { await desk.answerFromNotification(token: question.token, isAllowed: true) }
        signer.fail(.keys(.locked))
        await desk.answerFromNotification(token: question.token, isAllowed: true)
        await desk.answerFromNotification(token: "unreadable", isAllowed: false)
        #expect(await notices.lost == [.refused, .gone, .failed, .failed])
    }

    // Before the system stops the app.
    @Test func aNotificationsAnswerHasOneDeadline() async throws {
        await store.save(Self.shared)
        let (cloud, deadline) = (FakeCloud(Self.ready), ManualClock())
        await cloud.hang()
        let desk = desk(try await library(), cloud, clock: deadline)
        link.refuseAnswers(.unreachable)
        let answer = Task { await desk.answerFromNotification(token: question.token, isAllowed: false) }
        #expect(await deadline.nextSleep() == QuestionDesk.notificationLimit)
        deadline.advance(by: QuestionDesk.notificationLimit)
        await answer.value
        #expect(await notices.lost == [.notSent])
    }

    @Test func aNotificationsAnswerThatIsStoppedSaysSo() async throws {
        await store.save(Self.shared)
        let cloud = FakeCloud(Self.ready)
        await cloud.hang()
        let desk = desk(try await library(), cloud)
        link.refuseAnswers(.unreachable)
        let answer = Task { await desk.answerFromNotification(token: question.token, isAllowed: false) }
        #expect(try await eventually { link.questionAnswers.count == 1 })
        answer.cancel()
        await answer.value
        #expect(await notices.lost == [.notSent])
    }

    // The Mac's connection hangs, as over a VPN that is off.
    @Test func iCloudGetsTheAnswerAfterFiveSeconds() async throws {
        let cloud = FakeCloud(Self.ready)
        let desk = desk(try await library(isStarted: false), cloud)
        let answer = Task { await desk.answerFromNotification(token: question.token, isAllowed: false) }
        #expect(await clock.nextSleep() == QuestionDesk.directLimit)
        clock.advance(by: QuestionDesk.directLimit)
        await answer.value
        #expect(await cloud.sent.count == 1)
        #expect(await notices.lost.isEmpty)
    }

    // MARK: - What the Macs say

    @Test func onlyWaitingQuestionsStayInNotificationCenter() async throws {
        // The Mac's clock alone ends a question, so one that is late here still waits.
        link.set(questions: [
            .sample(lasting: -60), AgentQuestion.sample("q2").closed(.denied, by: .otherDevice),
        ])
        await desk(try await library()).follow()
        #expect(await notices.waiting == ["studio": ["q1"]])
    }

    @Test func aMacIsToldOnceForAConnection() async throws {
        await store.save(KeptQuestions(wantsNotifications: true))
        let desk = desk(try await library(), FakeCloud(Self.ready))
        await desk.follow()
        await desk.follow()
        #expect(link.notifications.map(\.account) == ["me"] && link.notifications.map(\.isOn) == [true])
        #expect(await store.kept.sharedAccounts == ["studio": "me"])
    }

    @Test func aMomentWithoutICloudTurnsNothingOff() async throws {
        await store.save(Self.shared)
        let cloud = FakeCloud(.unavailable)
        let desk = desk(try await library(), cloud)
        await desk.follow()
        await desk.refresh()
        #expect(link.notifications.isEmpty)
        await cloud.set(Self.ready)
        await desk.refresh()
        await cloud.set(.ready(account: "another"))
        await desk.refresh()
        await cloud.set(.noAccount)
        await desk.refresh()
        #expect(link.notifications.map(\.account) == ["me", "another", nil])
        #expect(link.notifications.map(\.isOn) == [true, true, false])
    }

    @Test func iCloudIsAskedAgainByItself() async throws {
        await store.save(Self.shared)
        let (cloud, retries) = (FakeCloud(.unavailable), ManualClock())
        let desk = desk(try await library(), cloud, clock: retries)
        await desk.refresh()
        #expect(await retries.nextSleep() == QuestionDesk.firstRetry)
        await cloud.set(Self.ready)
        retries.advance(by: QuestionDesk.firstRetry)
        #expect(try await eventually { await desk.state.subscription == .on(account: "me") })
        #expect(link.notifications.map(\.isOn) == [true])
    }

    @Test func turningNotificationsOnAndOffTellsTheMacsAndICloud() async throws {
        let (library, cloud) = (try await library(), FakeCloud(Self.ready))
        let desk = desk(library, cloud)
        await desk.turnOnNotifications()
        #expect(await cloud.isSubscribed)
        #expect(await store.kept.wantsNotifications)
        await desk.turnOffNotifications()
        #expect(await !cloud.isSubscribed)
        #expect(await !store.kept.wantsNotifications)
        #expect(link.notifications.map(\.isOn) == [true, false])
    }

    @Test func whatICloudRefusesIsNotOnAndIsTriedAgain() async throws {
        let cloud = FakeCloud(Self.ready)
        await cloud.refuseSubscriptions()
        let desk = desk(try await library(), cloud)
        await desk.turnOnNotifications()
        #expect(await desk.state.subscription == .notTurnedOn)
        #expect(await !store.kept.wantsNotifications)
        #expect(link.notifications.last?.isOn != true)

        await cloud.refuseSubscriptions(false)
        await desk.turnOnNotifications()
        await cloud.refuseSubscriptions()
        await desk.turnOffNotifications()
        #expect(await desk.state.subscription == .notTurnedOff)
        #expect(await store.kept.subscribedAccounts == ["me"])
        await cloud.refuseSubscriptions(false)
        await desk.refresh()
        #expect(await !cloud.isSubscribed)
        #expect(await store.kept.subscribedAccounts.isEmpty)
    }

    @Test func anotherAccountIsSubscribedToo() async throws {
        await store.save(Self.shared)
        let cloud = FakeCloud(Self.ready)
        let desk = desk(try await library(), cloud)
        await desk.refresh()
        await desk.refresh()
        #expect(await cloud.subscribeCount == 1)
        await cloud.set(.ready(account: "another"))
        await desk.refresh()
        #expect(await cloud.subscribeCount == 2)
        #expect(await desk.state.subscription == .on(account: "another"))
    }

    @Test func aPersonWhoSaysNoIsNotToldTheyAreOn() async throws {
        let cloud = FakeCloud(Self.ready)
        let desk = QuestionDesk(
            library: try await library(), signer: signer, cloud: cloud, store: store,
            notices: FakeNotices(answer: .denied))
        await desk.turnOnNotifications()
        #expect(await !cloud.isSubscribed)
        #expect(await !store.kept.wantsNotifications)
    }
}
