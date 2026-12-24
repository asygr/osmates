import CryptoKit
import Foundation
import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobileTesting
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import Testing
import UserNotifications

@testable import OSMatesMobileClient
@testable import OSMatesMobileQuestions

// Questions of the fake Mac over TLS and as iCloud would carry them.
@Suite(.timeLimit(.minutes(1))) struct QuestionTests {
    let keys: MemoryKeys
    let server: TLSMac
    let mac: PairedMac
    let link: any MacLink
    let signer: AnswerSigner
    let records = FakeRecords()

    init() async throws {
        keys = try MemoryKeys()
        var contents = FakeContents()
        contents.questions[0].quickAllow = .init(.session)
        server = try await TLSMac(contents: contents)
        let secret = Data(repeating: 7, count: 32)
        server.desk.open(.scan(secret: secret))
        let pairing = PairingLink(
            name: "Mac Studio", tlsKeyHash: server.pin.sha256, secret: secret, addresses: [server.address.text])
        let client = PairingClient(keys: keys, agent: agent)
        let conversation = try await client.ask(
            .code(try client.code(in: #require(pairing.url).absoluteString)), as: phone, isFirst: true)
        server.desk.answer(allows: true)
        mac = try await conversation.allowed()
        conversation.close()
        link = try await MacConnector(keys: keys, agent: agent).connect(to: mac).link
        signer = AnswerSigner(keys: keys)
    }

    var questions: FakeQuestions { server.mac.api.questions }
    var mailbox: CloudMailbox { CloudMailbox(records: records, keys: keys) }

    func asked() async throws -> AgentQuestion { try await #require(try link.questions().first) }

    func answer(_ answer: QuestionAnswer, isConfirmed: Bool = false) async throws -> SentAnswer {
        try await signer.sign(answer, to: try await asked(), of: mac, isConfirmed: isConfirmed)
    }

    @Test func aQuestionArrivesWithWhatAnAllowGives() async throws {
        let question = try await asked()
        #expect(question.macID == mac.id && question.machineName == "Debian" && question.canBeAllowedHere)
        #expect(question.subject == .machine([]))
        #expect(question.quickAllow == .session && question.durations == [.session])
    }

    @Test func bothKeysAnswerWhatTheyMay() async throws {
        let ended = try await link.send(try await answer(.session))
        #expect(ended.closing?.reason == .allowed && ended.closing?.by == .thisDevice)

        questions.ask(try serverQuestion("q2") { $0.quickAllow = nil })
        let careful = try await #require(try link.questions().first { $0.id == "q2" })
        let quick = try await signer.sign(.session, to: careful, of: mac, isConfirmed: false)
        await #expect(throws: MacFailure.self) { try await link.send(quick) }
        let confirmed = try await signer.sign(.session, to: careful, of: mac, isConfirmed: true)
        #expect(try await link.send(confirmed).closing?.reason == .allowed)
    }

    func serverQuestion(
        _ id: String, _ change: (inout Components.Schemas.Question) -> Void = { _ in }
    ) throws -> Components.Schemas.Question {
        var question = FakeContents().questions[0]
        question.id = id
        change(&question)
        return question
    }

    @Test func anAnswerThatWasLateBringsWhoWasFirst() async throws {
        let late = try await answer(.session)
        questions.close("q1", as: .denied, by: "pad")
        let ended = try await link.send(late)
        #expect(ended.closing?.reason == .denied && ended.closing?.by == .otherDevice)
    }

    @Test func aQuestionOfALaterMacCanOnlyBeRefused() async throws {
        questions.ask(
            try serverQuestion("q2") {
                $0.critical = ["machine.camera"]
                $0.quickAllow = .init(.session)
            })
        let later = try await #require(try link.questions().first { $0.id == "q2" })
        #expect(!later.canBeAllowedHere && later.quickAllow == nil && later.summary == "Use “Debian”")
        let deny = try await signer.sign(.deny, to: later, of: mac, isConfirmed: false)
        #expect(try await link.send(deny).closing?.reason == .denied)
    }

    // Nobody can allow what the page doesn't say.
    @Test func aQuestionWithAPartMissingCanOnlyBeRefused() async throws {
        questions.ask(try serverQuestion("q2") { $0.machine = nil })
        questions.ask(try serverQuestion("q4") { $0.machineName = nil })
        questions.ask(
            try serverQuestion("q3") {
                $0.kind = .init(.file)
                $0.file = .init(path: "/a", access: .init(text: "sideways"))
            })
        let read = try await link.questions()
        for id in ["q2", "q3", "q4"] {
            let question = try #require(read.first { $0.id == id })
            #expect(!question.canBeAllowedHere && question.quickAllow == nil)
        }
    }

    @Test func aDeviceWithoutAPasscodeCannotConfirm() async throws {
        let signer = AnswerSigner(keys: try MemoryKeys(hasPasscode: false))
        let question = try await asked()
        await #expect(throws: MacFailure.cannotConfirm) {
            try await signer.sign(.session, to: question, of: mac, isConfirmed: true)
        }
    }

    // MARK: - iCloud

    func publish(_ id: String = "q1", isClosing: Bool = false) async throws {
        let device = mac.deviceID
        let envelope =
            isClosing
            ? try questions.closingEnvelope(of: id, for: device) : try questions.envelope(of: id, for: device)
        await records.put(
            QuestionRecord(
                kind: isClosing ? .closing : .question, name: isClosing ? QuestionRecordName.closing(of: id) : id,
                envelope: try #require(envelope)))
    }

    @Test func iCloudCarriesAQuestionThereAndItsAnswerBack() async throws {
        try await publish()
        let question = try await #require(try mailbox.questions(of: [mac]).first)
        #expect(question == (try await asked()))
        let answer = try await signer.sign(.session, to: question, of: mac, isConfirmed: false)
        try await mailbox.send(answer)
        let record = try #require(await records.records.values.first { $0.kind == .answer })
        #expect(record.name == QuestionRecordName.answer(answer.id, to: "q1"))
        try questions.receive(#require(record.envelope.tokens.first))
        #expect(try await asked().closing?.reason == .allowed)

        try await publish(isClosing: true)
        #expect(try await mailbox.questions(of: [mac]).first?.closing?.by == .thisDevice)
    }

    @Test func aLostReplyIsNoFailureAndATakenNameIsOne() async throws {
        let first = try await answer(.session)
        await records.loseNextReply()
        await #expect(throws: FakeRecords.NoReply.self) { try await mailbox.send(first) }
        try await mailbox.send(first)

        let second = try await answer(.deny)
        await records.put(
            QuestionRecord(
                kind: .answer, name: QuestionRecordName.answer(second.id, to: "q1"),
                envelope: SealedEnvelope(tokens: ["x"])))
        await #expect(throws: CloudFailure.nameTaken) { try await mailbox.send(second) }
    }

    @Test func aBuildWithoutICloudSaysSo() async throws {
        #expect(await CloudMailbox(records: nil, keys: keys).state() == .notInThisBuild)
        #expect(
            await CloudMailbox(records: FakeRecords(userName: .failure(.noAccount)), keys: keys).state() == .noAccount)
        guard case .ready(let account) = await mailbox.state() else { return #expect(Bool(false)) }
        #expect(account == QuestionDigest.of("_user"))
    }

    // MARK: - Notifications

    func notification(
        _ name: String = "q1", macs: [PairedMac]? = nil, at now: Date = .now
    ) async -> QuestionNotification {
        await QuestionNotification.read(
            named: name, records: records, macs: macs ?? [mac], key: keys.sealing, at: now)
    }

    @Test func aNotificationSaysTheTitleAndTheMachineAndNoMore() async throws {
        try await publish()
        let content = UNMutableNotificationContent()
        let notification = await notification()
        notification.fill(content) { _ in "words" }
        #expect(content.title == "words" && content.body == "Debian")
        #expect(content.categoryIdentifier == QuestionCategory.quick.rawValue)
        #expect(content.interruptionLevel == .timeSensitive && content.threadIdentifier == mac.id)
        #expect(
            QuestionNotification.reference(in: content) == QuestionReference(macID: mac.id, questionID: "q1"))
        let token = try #require(QuestionNotification.token(in: content))
        #expect(signer.question(token: token, of: [mac]) == (try await asked()))
        #expect(signer.question(token: token, of: []) == nil)
    }

    @Test func aRiskyQuestionHasNoAllowInItsNotification() async throws {
        questions.ask(try serverQuestion("q2"))
        try await publish("q2")
        let content = UNMutableNotificationContent()
        await notification("q2").fill(content) { _ in "" }
        #expect(content.categoryIdentifier == QuestionCategory.careful.rawValue)
        questions.ask(
            try serverQuestion("q3") {
                $0.kind = .init(.deleteMachine)
                $0.deleteMachine = .init(snapshotCount: 0)
            })
        try await publish("q3")
        await notification("q3").fill(content) { _ in "" }
        #expect(content.categoryIdentifier == QuestionCategory.deletion.rawValue)
    }

    @Test func aClosingIsQuiet() async throws {
        questions.close("q1", as: .withdrawn)
        try await publish(isClosing: true)
        let notification = await notification(QuestionRecordName.closing(of: "q1"))
        guard case .closed(let reference, let closing) = notification else {
            return #expect(Bool(false), "\(notification)")
        }
        #expect(reference.questionID == "q1" && closing.reason == .withdrawn && closing.by == .mac)
        let content = UNMutableNotificationContent()
        content.sound = .default
        notification.fill(content) { _ in "words" }
        #expect(content.body == "words" && content.sound == nil && content.interruptionLevel == .passive)
        #expect(QuestionNotification.reference(in: content) == reference)
    }

    // MARK: - Taking notifications away

    func shown(_ notification: QuestionNotification) -> ShownNotification {
        let content = UNMutableNotificationContent()
        notification.fill(content) { _ in "" }
        return ShownNotification(id: "n", content: content)
    }

    @Test func aNotificationGoesOnceItsMacSaysMore() {
        let (open, other) = (AgentQuestion.sample(), AgentQuestion.sample("q2"))
        let ended = open.closed(.denied, by: .mac)
        #expect(!shown(.question(open)).isOutdated(by: [open], of: "studio"))
        #expect(shown(.question(open)).isOutdated(by: [ended], of: "studio"))
        #expect(shown(.question(open)).isOutdated(by: [other], of: "studio"))
        #expect(!shown(.question(open)).isOutdated(by: [], of: "another"))
        #expect(shown(.closed(open.reference, ended.closing!)).isOutdated(by: [ended], of: "studio"))
    }

    // Nobody opened it, so the record's name is all there is.
    @Test func anUnreadNotificationGoesWithItsQuestion() {
        var unread = shown(.unread)
        #expect(!unread.isQuestion && !unread.isAbout(question("q1")))
        unread.questionID = "q1"
        #expect(unread.isAbout(question("q1")) && !unread.isAbout(question("q2")))
        #expect(unread.isOutdated(by: [AgentQuestion.sample().closed(.denied, by: .mac)], of: "studio"))
        #expect(!unread.isOutdated(by: [.sample()], of: "studio"))
    }

    func question(_ id: String) -> QuestionReference { QuestionReference(macID: "studio", questionID: id) }

    @Test func onlyAnAnswerThatCanBeGivenAgainHasButtons() {
        let again = LostAnswer.notSent.content(about: .sample(), title: "title", words: "words")
        #expect(again.title == "title")
        #expect(again.categoryIdentifier == QuestionCategory.quick.rawValue && again.body == "words")
        for failure in [LostAnswer.gone, .refused, .failed] {
            let content = failure.content(about: .sample(), title: "", words: "words")
            #expect(content.categoryIdentifier == QuestionCategory.unread.rawValue)
            #expect(QuestionNotification.token(in: content) != nil)
        }
        #expect(QuestionNotification.token(in: LostAnswer.failed.content(about: nil, title: "", words: "")) == nil)
    }

    @Test func whatCannotBeShownSaysWhy() async throws {
        #expect(await notification() == .over)
        try await publish()
        #expect(await notification(at: .now + 601) == .over)
        #expect(await notification(macs: []) == .notMine)
        await records.put(
            QuestionRecord(kind: .question, name: "q3", envelope: try #require(await records.records["q1"]).envelope))
        #expect(await notification("q3") == .unread)
        #expect(QuestionNotification.recordName(in: [:]) == nil)
    }

    // MARK: - CloudKit, without a call to it

    @Test func subscriptionsWakeTheExtensionAndSayNothing() throws {
        let subscriptions = CloudSchema.subscriptions(CloudAlerts(question: "asks", closing: "closed"))
        #expect(subscriptions.map(\.subscriptionID) == CloudSchema.subscriptionIDs)
        for subscription in subscriptions {
            #expect(subscription.notificationInfo?.shouldSendMutableContent == true)
            #expect(subscription.notificationInfo?.category == QuestionCategory.unread.rawValue)
            #expect(subscription.zoneID == CloudSchema.zone)
        }
        #expect(subscriptions[1].notificationInfo?.soundName == nil)
    }

    @Test func aRecordHoldsOneEncryptedField() throws {
        let record = QuestionRecord(kind: .answer, name: "answer-q1-a1", envelope: SealedEnvelope(tokens: ["x"]))
        let made = try CloudSchema.record(record)
        #expect(made.encryptedValues.allKeys() == made.allKeys() && CloudSchema.read(made) == record)
    }
}
