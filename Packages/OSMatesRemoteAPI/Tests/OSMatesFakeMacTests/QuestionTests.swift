import CryptoKit
import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Testing

@Suite(.timeLimit(.minutes(1))) struct QuestionTests {
    typealias Schemas = Components.Schemas
    typealias Decision = Schemas.GivenDecision

    static let session = Decision(isAllowed: true, scopes: [.init(.observe)], duration: .init(.session))

    let clock = FakeClock()
    let answering = P256.Signing.PrivateKey()
    let confirmation = P256.Signing.PrivateKey()
    let mac: FakeMac
    let client: Client

    init() throws {
        var contents = FakeContents()
        contents.questions[0].quickAllow = .init(
            isAllowed: true, scopes: [.init(.observe)], duration: .init(.session))
        contents.questions[0].durations?.append(.init(duration: .init(.always), title: "Always"))
        mac = try FakeMac(
            caller: Caller(
                id: "phone", kind: .device, confirmationKey: confirmation.publicKey, answerKey: answering.publicKey),
            contents: contents, now: clock.read)
        client = mac.client([ProblemMiddleware()])
    }

    func entry() async throws -> Schemas.QuestionEntry {
        try await client.getQuestion(path: .init(questionId: "q1")).ok.body.json
    }

    func sealed(_ decision: Decision, with key: P256.Signing.PrivateKey? = nil) async throws -> String {
        let key = key ?? answering
        let answer = try UnsignedAnswer(
            decision, to: "q1", digest: try await entry().digest, macID: mac.id,
            macKey: try #require(mac.api.desk.identity.sealingKey.agreementKey), from: "phone",
            keyID: key.publicKey.thumbprint, at: clock.read())
        return try answer.sealed(key.signature(for: answer.signingInput).rawRepresentation)
    }

    func problem(_ sealed: String) async -> Schemas.Problem? {
        do {
            _ = try await RemoteFailure.catching {
                try await client.answerQuestion(
                    path: .init(questionId: "q1"), body: .applicationJose(HTTPBody(sealed))
                ).ok
            }
        } catch { return error.problem }
        return nil
    }

    @Test func theTokenHoldsTheQuestion() async throws {
        let entry = try await #require(try client.listQuestions().ok.body.json.items.first)
        let reader = QuestionReader(macs: [
            .init(signingKey: try #require(mac.api.desk.identity.signingKey.signingKey), deviceID: "phone")
        ])
        let opened = try reader.question(token: #require(entry.token))
        #expect(opened.question == entry.question && opened.digest == entry.digest)
        #expect(entry.question.expiresAt == entry.question.askedAt + 600)
        // The same words at every reading, or an answer would name another question.
        #expect(try await self.entry().token == entry.token)
    }

    @Test func theFirstAnswerCountsAndTheSameOneAgain() async throws {
        let (allow, deny) = (try await sealed(Self.session), try await sealed(.init(isAllowed: false)))
        #expect(await problem(allow) == nil)
        #expect(await problem(allow) == nil)
        let refusal = await problem(deny)
        #expect(refusal?.code.known == .questionClosed && refusal?.closing?.reason.known == .allowed)
        #expect(refusal?.closing?.isByCaller == true)
        #expect(mac.api.questions.answerCount == 1)
    }

    @Test func onlyTheQuickAllowGoesWithoutAConfirmation() async throws {
        let always = Decision(isAllowed: true, scopes: [.init(.observe)], duration: .init(.always))
        #expect(await problem(try await sealed(always))?.code.known == .notOffered)
        #expect(await problem(try await sealed(always, with: confirmation)) == nil)
    }

    @Test func theMacsClockEndsAQuestion() async throws {
        let late = try await sealed(Self.session)
        clock.advance(600)
        #expect(await problem(late)?.code.known == .questionExpired)
        #expect(try await entry().closing?.reason.known == .expired)
    }

    @Test func anAnswerForAnotherQuestionIsRefused() async throws {
        let old = try await sealed(Self.session)
        var asked = try await entry().question
        asked.title = "Other words"
        clock.advance(1)
        mac.api.questions.ask(asked)
        _ = try await entry()
        #expect(await problem(old)?.code.known == .questionChanged)
    }

    @Test func aQuestionClosedElsewhereSaysHow() async throws {
        mac.api.questions.close("q1", as: .denied, by: "pad")
        let closing = try await #require(try entry().closing)
        #expect(closing.reason.known == .denied && closing.by == "pad" && closing.isByCaller == false)
    }

    @Test func aDeviceTurnsItsNotificationsOnAndOff() async throws {
        #expect(try await client.getNotifications().ok.body.json.questions == false)
        let on = try await client.setNotifications(body: .json(.init(questions: true, cloudAccount: "a"))).ok.body.json
        #expect(on.questions)
        #expect(mac.api.notificationsRequest(of: "phone")?.cloudAccount == "a")
        #expect(try await client.setNotifications(body: .json(.init(questions: false))).ok.body.json.questions == false)
    }

    @Test func iCloudHoldsWhatADeviceCanOpen() throws {
        let sealing = P256.KeyAgreement.PrivateKey()
        mac.api.desk.pair(
            "pad", name: "iPad", kind: .init(.iPad),
            keys: .init(answer: .init(answering.publicKey), sealing: .init(sealing.publicKey)))
        let reader = QuestionReader(macs: [
            .init(signingKey: try #require(mac.api.desk.identity.signingKey.signingKey), deviceID: "pad")
        ])
        let envelope = try #require(try mac.api.questions.envelope(of: "q1", for: "pad"))
        #expect(try reader.question(in: envelope, named: "q1", with: sealing).question.id == "q1")
        mac.api.questions.close("q1", as: .withdrawn)
        #expect(try mac.api.questions.envelope(of: "q1", for: "pad") == nil)
        let closing = try #require(try mac.api.questions.closingEnvelope(of: "q1", for: "pad"))
        #expect(
            try reader.closing(in: closing, named: QuestionRecordName.closing(of: "q1"), with: sealing)
                .closing.reason.known == .withdrawn)
    }
}
