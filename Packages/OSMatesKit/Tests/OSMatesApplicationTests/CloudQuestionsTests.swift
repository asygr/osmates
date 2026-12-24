import Foundation
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesDomain

// The sealed copies in a person's iCloud, over a database in memory.
@Suite(.timeLimit(.minutes(1))) struct CloudQuestionsTests {
    let world = QuestionWorld()
    let cloud: FakeQuestionCloud
    let store = FakeCloudQuestionStore()
    let questions: CloudQuestions
    var mac: MacRemoteKeys { world.keys.keys }

    init() {
        let clock = world.agents.clock
        cloud = FakeQuestionCloud(now: { clock.now })
        questions = CloudQuestions(cloud: cloud, devices: world.access, store: store, now: { clock.now })
    }

    // As a device opens the copy that is for it.
    func token(_ name: String, for device: QuestionWorld.Device) throws -> String {
        let record = try #require(cloud.records[name])
        let sealed = try #require(
            record.envelope.tokens.first { (try? CompactJWE.keyID(of: $0)) == JWK(device.sealing.publicKey).thumbprint }
        )
        return try CompactJWE.open(sealed, with: device.sealing)
    }

    func leave(_ sealed: String, _ id: ApprovalID, _ jti: String = UUID().uuidString) -> String {
        let name = CloudRecordName.answer(jti, to: id.rawValue)
        cloud.put(CloudRecord(kind: .answer, name: name, envelope: CloudEnvelope(tokens: [sealed])))
        return name
    }

    @Test func aQuestionIsWrittenOnceForEachDevice() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        let id = question.id.rawValue
        #expect(try await questions.pass() == .seconds(3))
        #expect(try await token(id, for: world.phone) == world.entry(for: world.phone, id).token)
        #expect(try await token(id, for: world.tablet) == world.entry(for: world.tablet, id).token)
        let written = cloud.records
        _ = try await questions.pass()
        #expect(cloud.records == written && cloud.created == [id])
    }

    @Test func anAnswerFromICloudCountsAndEveryoneLearnsOfIt() async throws {
        try await world.serve()
        let (session, dev, question) = try await world.ask()
        _ = try await questions.pass()
        let entry = try await world.entry(for: world.phone, question.id.rawValue)
        let answer = leave(
            try world.phone.seal(RemoteDecision(isAllowed: true, duration: .session), to: entry, for: mac), question.id)
        _ = try await questions.pass()
        try await world.agents.call(.observe(dev), by: session)
        #expect(cloud.records[answer] == nil)
        #expect(world.answers.first?.detail["way"] == AuditValue("icloud"))
        _ = try await questions.pass()
        let claims = try QuestionToken.claims(
            ClosingClaims.self,
            from: CompactJWS.verify(
                token("closing-\(question.id)", for: world.tablet), type: QuestionToken.closing,
                by: mac.signing.publicKey))
        #expect(claims.closing.by == "Phone" && claims.closing.isByCaller == false)
        // Once nobody needs them, the zone is empty again.
        world.agents.clock.advance(minutes: 20)
        #expect(try await questions.pass() == nil)
        #expect(cloud.records.isEmpty && store.book.written.isEmpty)
    }

    @Test func whatAStrangerWritesChangesNothing() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        let id = question.id.rawValue
        let planted = CloudRecord(kind: .question, name: id, envelope: CloudEnvelope(tokens: ["planted"]))
        cloud.put(planted)
        _ = try await questions.pass()
        #expect(cloud.records[id] != planted && cloud.created == [id], "its name is taken back")
        let entry = try await world.entry(for: world.phone, id)
        let stranger = QuestionWorld.Device()
        let forged = leave(try stranger.seal(.deny, to: entry, for: mac), question.id)
        let otherMac = FakeMacRemoteKeyStore().keys
        let another = leave(try world.phone.seal(.deny, to: entry, for: otherMac), question.id)
        let garbage = leave("garbage", question.id)
        _ = try await questions.pass()
        #expect(try await world.entry(for: world.phone, id).closing == nil)
        #expect(cloud.records[forged] == nil && cloud.records[another] != nil && cloud.records[garbage] != nil)
    }

    @Test func anAnswerThatComesTwiceOrTooLateIsWorthNothing() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        _ = try await questions.pass()
        let entry = try await world.entry(for: world.phone, question.id.rawValue)
        let late = try world.phone.seal(RemoteDecision(isAllowed: true, duration: .session), to: entry, for: mac)
        try await world.agents.access.answer(question.id, with: .deny)
        for _ in 0..<2 { _ = leave(late, question.id) }
        _ = try await questions.pass()
        #expect(try await world.entry(for: world.phone, question.id.rawValue).closing?.reason == .denied)
        #expect(!cloud.records.values.contains { $0.kind == .answer } && world.answers.isEmpty)
    }

    // A lost reply leaves one record and one notification, and a failure is made good by the next pass.
    @Test func aPassAfterAFailureGoesOn() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        cloud.loseNextReply()
        #expect(try await questions.pass() == .seconds(2))
        world.agents.clock.advance(minutes: 0.1)
        _ = try await questions.pass()
        #expect(cloud.created == [question.id.rawValue] && store.book.written[question.id.rawValue]?.readers != nil)
    }

    // Its audit line couldn't be written, so it is read again.
    @Test func anAnswerNobodyCouldDecideOnStays() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        _ = try await questions.pass()
        let entry = try await world.entry(for: world.phone, question.id.rawValue)
        let answer = leave(try world.phone.seal(.deny, to: entry, for: mac), question.id)
        world.audit.refuseAgents("the disk is full")
        #expect(try await questions.pass() == .seconds(3))
        #expect(cloud.records[answer] != nil)
        #expect(try await notifications(world.phone) == .on, "iCloud isn't what failed")
        world.audit.refuseAgents(nil)
        _ = try await questions.pass()
        #expect(try await world.entry(for: world.phone, question.id.rawValue).closing?.reason == .denied)
    }

    @Test func aRemovedDeviceGetsNoCopyMore() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        _ = try await questions.pass()
        _ = try await world.access.removePairedDevice(world.tablet.id)
        _ = try await questions.pass()
        #expect(cloud.records[question.id.rawValue]?.envelope.tokens.count == 1)
        #expect(cloud.created == [question.id.rawValue], "the others hear nothing of it")
    }

    // Its agents are gone with it, so what is still open there is over.
    @Test func anOSMatesdThatStartsAgainEndsWhatItWrote() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        _ = try await questions.pass()
        let after = QuestionWorld()
        try after.store.save(world.store.book)
        try await after.serve()
        let clock = world.agents.clock
        let next = CloudQuestions(cloud: cloud, devices: after.access, store: store, now: { clock.now })
        _ = try await next.pass()
        #expect(cloud.records["closing-\(question.id)"]?.envelope.tokens.count == 2)
        #expect(store.book.written[question.id.rawValue]?.isClosed == true)
    }

    func notifications(_ device: QuestionWorld.Device) async throws -> DeviceNotifications {
        guard case .notifications(let state) = try await world.access.answer(.notifications(device.id)) else {
            throw TestFailure(description: "no notifications")
        }
        return state
    }

    // One instance through every state its account can take.
    @Test func itFollowsTheAccount() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        let id = question.id.rawValue
        cloud.becomes(.signedOut)
        #expect(try await questions.pass() == nil && cloud.records.isEmpty)
        #expect(try await notifications(world.phone) == .macSignedOut)
        cloud.becomes(.unavailable)
        await #expect(throws: CloudFailure.unreachable()) { try await questions.pass() }
        #expect(try await notifications(world.phone) == .macUnavailable)
        cloud.becomes(.signedIn("another"))
        _ = try await questions.pass()
        #expect(try await notifications(world.phone) == .otherAccount && cloud.records.isEmpty)
        world.agents.clock.advance(minutes: 11)
        cloud.becomes(.signedIn("account"))
        let (_, _, next) = try await world.ask(ofAnother: true)
        _ = try await questions.pass()
        #expect(cloud.records[next.id.rawValue] != nil && cloud.records[id] == nil)
        #expect(try await notifications(world.phone) == .on)
    }

    func running(_ timing: CloudQuestions.Timing) -> Task<Void, Never> {
        let clock = world.agents.clock
        let questions = CloudQuestions(
            cloud: cloud, devices: world.access, store: store, timing: timing, now: { clock.now })
        world.agents.access.whenQuestionsChange { [access = world.access] in access.questionsChanged() }
        return Task { await questions.run() }
    }

    static let eager = CloudQuestions.Timing(waiting: .milliseconds(5), retry: .milliseconds(5))

    // By the retry alone, before a question was written and after.
    @Test func anAccountThatWasNotReadyIsAskedAgain() async throws {
        try await world.serve()
        cloud.becomes(.unavailable)
        let running = running(Self.eager)
        defer { running.cancel() }
        let (_, _, question) = try await world.ask()
        try await eventually { try await notifications(world.phone) == .macUnavailable }
        #expect(cloud.records.isEmpty)
        cloud.becomes(.signedIn("account"))
        try await eventually { cloud.records[question.id.rawValue] != nil }

        cloud.becomes(.unavailable)
        cloud.fail(with: CloudFailure.unreachable())
        try await eventually { try await notifications(world.phone) == .macUnavailable }
        try await world.agents.access.answer(question.id, with: .deny)
        cloud.becomes(.signedIn("account"))
        try await eventually { cloud.records["closing-\(question.id)"] != nil }
    }

    // By iCloud's word alone, with a retry nobody lives to see.
    @Test func aChangedAccountWakesIt() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        cloud.becomes(.unavailable)
        let running = running(.init(retry: .seconds(600), longestRetry: .seconds(600)))
        defer { running.cancel() }
        try await eventually { try await notifications(world.phone) == .macUnavailable && cloud.isFollowed }
        cloud.signIn(as: .signedIn("account"))
        try await eventually { cloud.records[question.id.rawValue] != nil }
    }

    // MARK: - What fails

    @Test func oneRecordThatFailsHoldsUpNothingElse() async throws {
        try await world.serve()
        let (_, _, bad) = try await world.ask()
        let (_, _, answered) = try await world.ask(ofAnother: true)
        cloud.refuse([bad.id.rawValue])
        #expect(try await questions.pass() == .seconds(2))
        #expect(cloud.records[bad.id.rawValue] == nil && cloud.records[answered.id.rawValue] != nil)
        #expect(try await notifications(world.phone) == .macUnavailable)
        let entry = try await world.entry(for: world.phone, answered.id.rawValue)
        let answer = leave(try world.phone.seal(.deny, to: entry, for: mac), answered.id)
        _ = try await questions.pass()
        #expect(cloud.records[answer] == nil && cloud.records["closing-\(answered.id)"] != nil)
        #expect(try await world.entry(for: world.phone, answered.id.rawValue).closing?.reason == .denied)
        cloud.refuse([])
        world.agents.clock.advance(minutes: 1)
        _ = try await questions.pass()
        #expect(try await notifications(world.phone) == .on)
    }

    // A removed device that still has the Apple Account takes the name again and again.
    @Test func aNameSomebodyKeepsTakingIsWrittenOver() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        cloud.contest([question.id.rawValue])
        #expect(try await questions.pass() == .seconds(3))
        #expect(
            try await token(question.id.rawValue, for: world.phone)
                == world.entry(for: world.phone, question.id.rawValue).token)
    }

    @Test func deletedDataComesBackOnlyWhenTheDeviceAsks() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        _ = try await questions.pass()
        cloud.deleteData()
        await #expect(throws: CloudFailure.dataDeleted) { try await questions.pass() }
        #expect(try await notifications(world.phone) == .dataDeleted)
        cloud.makeZone()
        _ = try await questions.pass()
        #expect(cloud.records[question.id.rawValue] != nil)
        #expect(try await notifications(world.phone) == .on)
    }

    // MARK: - This Network

    @Test func nothingIsWrittenWhileThisNetworkIsOff() async throws {
        _ = try await world.ask()
        #expect(try await questions.pass() == nil && cloud.records.isEmpty)
    }

    @Test func aHelperThatStartsAgainChangesNothing() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        _ = try await questions.pass()
        let entry = try await world.entry(for: world.phone, question.id.rawValue)
        await world.access.stopped()
        let written = cloud.records
        _ = try await questions.pass()
        #expect(cloud.records == written)
        _ = leave(try world.phone.seal(.deny, to: entry, for: mac), question.id)
        _ = try await questions.pass()
        #expect(cloud.records["closing-\(question.id)"] != nil && world.answers.count == 1)
    }

    @Test func turningThisNetworkOffTakesQuestionsBackAndStillEndsThem() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        _ = try await questions.pass()
        let entry = try await world.entry(for: world.phone, question.id.rawValue)
        await world.access.turned(on: false)
        await world.access.stopped()
        let answer = leave(try world.phone.seal(.deny, to: entry, for: mac), question.id)
        _ = try await questions.pass()
        #expect(cloud.records[question.id.rawValue] == nil && cloud.records[answer] == nil)
        #expect(world.answers.isEmpty, "no device answers")
        try await world.agents.access.answer(question.id, with: .deny)
        _ = try await questions.pass()
        #expect(cloud.records["closing-\(question.id)"]?.envelope.tokens.count == 2)
        _ = try await world.access.removePairedDevice(world.tablet.id)
        _ = try await questions.pass()
        #expect(cloud.records["closing-\(question.id)"]?.envelope.tokens.count == 1)
        world.agents.clock.advance(minutes: 20)
        #expect(try await questions.pass() == nil && cloud.records.isEmpty)
    }

    @Test func theLastDeviceTakesItsCopyWithIt() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        _ = try await questions.pass()
        for device in [world.phone, world.tablet] { _ = try await world.access.removePairedDevice(device.id) }
        try await world.agents.access.answer(question.id, with: .deny)
        _ = try await questions.pass()
        #expect(cloud.records.isEmpty)
    }

    @Test func whatOldMacsLeftGoesWithANewQuestion() async throws {
        cloud.put(CloudRecord(kind: .question, name: "old", envelope: CloudEnvelope(tokens: [])))
        world.agents.clock.advance(minutes: 61)
        try await world.serve()
        _ = try await world.ask()
        _ = try await questions.pass()
        #expect(cloud.records["old"] == nil)
    }

    @Test func eachQuestionThatComesOrClosesIsToldOnce() async throws {
        let log = DeviceEventLog(run: "a1")
        world.access.whenQuestionChanges { log.add(ServedEvent(.questionChanged, question: $0)) }
        world.agents.access.whenQuestionsChange { [access = world.access] in access.questionsChanged() }
        try await world.serve()
        let (_, _, question) = try await world.ask()
        let asked = await log.events(after: "a1-0", waiting: .seconds(30))
        #expect(asked.items.map(\.event) == [ServedEvent(.questionChanged, question: question.id.rawValue)])
        _ = try await world.access.answer(.questions(for: world.phone.id))
        try await world.agents.access.answer(question.id, with: .deny)
        let closed = await log.events(after: asked.next, waiting: .seconds(30))
        #expect(closed.items.map(\.event) == [ServedEvent(.questionChanged, question: question.id.rawValue)])
    }

    @Test func itRunsByItself() async throws {
        try await world.serve()
        world.agents.access.whenQuestionsChange { [access = world.access] in access.questionsChanged() }
        let running = Task { await questions.run() }
        defer { running.cancel() }
        let (_, _, question) = try await world.ask()
        try await eventually { cloud.records[question.id.rawValue] != nil }
        try await world.agents.access.answer(question.id, with: .deny)
        try await eventually { cloud.records["closing-\(question.id)"] != nil }
    }
}
