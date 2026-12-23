import CryptoKit
import Foundation
import OSMatesRemoteAPI
import Testing

@testable import OSMatesRemoteProtocol

@Suite(.timeLimit(.minutes(1))) struct TokenTests {
    // The HPKE-7 example of draft-ietf-jose-hpke-encrypt.
    enum Draft {
        static let d = "nklFxo0VoD3POieIKD2I_6O4pyuoX1755y_r8My3kL4"
        static let keyID = "YGdLPiZno0vV3kJKu4kEMQEjK3_upFF2D_lFDf1FFwk"
        static let sealed =
            "eyJhbGciOiJIUEtFLTciLCJraWQiOiJZR2RMUGlabm8wdlYza0pLdTRrRU1RRWpLM191cEZGMkRfbEZEZjFGRndrIn0.BL2AEDUZ"
            + "hRslwuzyKdVKVaGwBpFly_SgLlxy2wTg42Vyfob2tCdv0SgN6OMR16kilUZ17jafK0Gzw0plYKGm08Y..0-DVK3WNJxSSX4hn0Kg"
            + "FlV4vRS4iJLiNCmjl9J4QKCYiOzmdHmWXvB4MS56wOmpVhDbboVIC0wOBxsUlWIXIg6N9DSlu-iwlgiqrVj2v61LrX-qjB7MAg0X"
            + "5DQJSOWg-saAkhf2lEJ4z0meZIdAlY93_vgAUHKoHsSp_EciL28JtLrBU18WHv34eHONzWsVYdj-ycaBqLUAkcfYrlNZrVpCR6Od"
            + "NXkuOmkhqrIZjFEl67VZVY5NfbvyFRAkkqgd42wvATdGk2gw_jDZe1fvzGNuV-e5UCrHQ-5Es2rmsLe-nfeB_9iUe-2nZswWS2qn"
            + "dvz6ZANF9Kj2QMJXCLN7RRSLLjP58sxoyDZC8nRBdJxsJKXc8G5eYFLJ1Bc4w."
    }

    @Test func opensTheDraftsOwnToken() throws {
        let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: #require(Data(base64URL: Draft.d)))
        #expect(key.publicKey.thumbprint == Draft.keyID)
        #expect(
            try SealedToken.open(Draft.sealed, with: key)
                .hasPrefix("You can trust us to stick with you through thick and thin"))
    }

    // Its header has neither `kid` nor `typ`, so only the signature is this reader's to check.
    @Test func checksTheSignatureOfRFC7515sExample() throws {
        let example =
            "eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290"
            + "Ijp0cnVlfQ.DtEhU3ljbEg8L38VWAfUAqOyKAM6-Xx-F4GawxaepmXFCgfTjDxw5djxLa8ISlSApmWQxfKTUJqPP3-Kg6NU1Q"
        let key = try P256.Signing.PublicKey(
            rawRepresentation: #require(Data(base64URL: "f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU"))
                + #require(Data(base64URL: "x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0")))
        #expect(throws: TokenFailure.malformed) { try SignedToken.verify(example, type: "JWT", by: key) }
        #expect(throws: TokenFailure.badSignature) {
            try SignedToken.verify("f" + example.dropFirst(), type: "JWT", by: key)
        }
    }

    @Test func refusesAnotherHeader() throws {
        let key = P256.Signing.PrivateKey()
        func token(_ header: String) throws -> String {
            let input = Data(header.utf8).base64URL + ".e30"
            return try input + "." + key.signature(for: Data(input.utf8)).rawRepresentation.base64URL
        }
        func failure(_ token: String) -> TokenFailure? {
            do { _ = try SignedToken.verify(token, type: "a", by: key.publicKey) } catch { return error }
            return nil
        }
        #expect(failure(try token(#"{"alg":"ES256","kid":"x","typ":"a"}"#)) == nil)
        #expect(failure(try token(#"{"alg":"ES256","kid":"x","typ":"b"}"#)) == .wrongType)
        #expect(failure(try token(#"{"alg":"none","kid":"x","typ":"a"}"#)) == .wrongAlgorithm)
        #expect(failure(try token(#"{"alg":"ES256","crit":["exp"],"exp":1,"kid":"x","typ":"a"}"#)) == .wrongAlgorithm)
        #expect(failure("e30.e30.") == .malformed)
        #expect(failure("") == .malformed)
    }

    @Test func aChangedCharacterIsRefused() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let sealed = try SealedToken.seal("hello", to: key.publicKey)
        #expect(try SealedToken.open(sealed, with: key) == "hello")
        for index in sealed.indices {
            var changed = sealed
            changed.replaceSubrange(index...index, with: sealed[index] == "A" ? "B" : "A")
            #expect(throws: TokenFailure.self) { try SealedToken.open(changed, with: key) }
        }
    }

    // MARK: - Questions

    typealias Schemas = Components.Schemas

    static let start = Date(timeIntervalSince1970: 1_797_000_000)

    struct Device {
        let id = P256.Signing.PrivateKey().publicKey.thumbprint
        let sealing = P256.KeyAgreement.PrivateKey()
        let answer = P256.Signing.PrivateKey()
    }

    let mac = P256.Signing.PrivateKey()
    let macSealing = P256.KeyAgreement.PrivateKey()
    let phone = Device()

    var reader: QuestionReader { QuestionReader(macs: [.init(signingKey: mac.publicKey, deviceID: phone.id)]) }

    static func question(_ id: String = "q1") -> Schemas.Question {
        .init(
            id: id, kind: .init(.useMachine), title: "Title", summary: [.init(text: "Use “Debian”")],
            agent: .init(name: "Codex", identity: .init(.signed)),
            durations: [.init(duration: .init(.session), title: "For This Session")], risk: .init(.ordinary),
            quickAllow: .init(isAllowed: true, scopes: [.init(.observe)], duration: .init(.session)),
            askedAt: start, expiresAt: start + 600,
            useMachine: .init(
                needed: [.init(scope: .init(.observe), title: "See the screen")],
                offered: [.init(scope: .init(.input), title: "Click and type")]))
    }

    func envelope(_ id: String = "q1", by key: P256.Signing.PrivateKey? = nil, for device: Device? = nil) throws
        -> SealedEnvelope
    {
        let token = try Schemas.QuestionClaims.token(
            Self.question(id), for: (device ?? phone).id, signedBy: key ?? mac)
        return SealedEnvelope(tokens: [try SealedToken.seal(token, to: phone.sealing.publicKey)])
    }

    func failure(_ envelope: SealedEnvelope, named name: String = "q1") -> QuestionReadingFailure? {
        do { _ = try reader.question(in: envelope, named: name, with: phone.sealing) } catch { return error }
        return nil
    }

    @Test func aQuestionArrivesAsItWasAsked() throws {
        let sent = try SealedEnvelope(data: envelope().data())
        let opened = try reader.question(in: sent, named: "q1", with: phone.sealing)
        #expect(opened.question == Self.question() && opened.macID == mac.publicKey.thumbprint)
        #expect(opened.digest == QuestionDigest.of(opened.token))
    }

    // Whoever holds the Apple Account can write, move and copy records.
    @Test func movedForgedAndForeignQuestionsAreRefused() throws {
        #expect(failure(try envelope(), named: "q2") == .wrongRecord)
        #expect(failure(try envelope(by: P256.Signing.PrivateKey())) == .unknownMac)
        // Another device opens its own and seals it again for this one.
        #expect(failure(try envelope(for: Device())) == .notForThisDevice)
        #expect(failure(SealedEnvelope(tokens: [])) == .notForThisDevice)

        let token = try Schemas.QuestionClaims.token(Self.question(), for: phone.id, signedBy: mac)
        var parts = token.split(separator: ".").map(String.init)
        let input = Data("\(parts[0]).\(parts[1])".utf8)
        parts[2] = try P256.Signing.PrivateKey().signature(for: input).rawRepresentation.base64URL
        let forged = try SealedToken.seal(parts.joined(separator: "."), to: phone.sealing.publicKey)
        #expect(failure(SealedEnvelope(tokens: [forged])) == .unreadable)
    }

    @Test func aClosingBelongsToItsQuestionAndIsNoQuestion() throws {
        let closing = Schemas.Closing(reason: .init(.allowed), at: Self.start)
        let token = try Schemas.ClosingClaims.token(closing, of: "q1", for: phone.id, signedBy: mac)
        let envelope = SealedEnvelope(tokens: [try SealedToken.seal(token, to: phone.sealing.publicKey)])
        let name = QuestionRecordName.closing(of: "q1")
        #expect(
            QuestionRecordName.questionClosed(by: name) == "q1" && QuestionRecordName.questionClosed(by: "q1") == nil)
        #expect(try reader.closing(in: envelope, named: name, with: phone.sealing).closing == closing)
        #expect(throws: QuestionReadingFailure.wrongRecord) {
            try reader.closing(in: envelope, named: QuestionRecordName.closing(of: "q2"), with: phone.sealing)
        }
        #expect(failure(envelope) == .unreadable)
    }

    func answer(_ decision: Schemas.GivenDecision) throws -> String {
        let answer = try UnsignedAnswer(
            decision, to: "q1", digest: "d", macID: mac.publicKey.thumbprint, macKey: macSealing.publicKey,
            from: phone.id, keyID: phone.answer.publicKey.thumbprint, at: Self.start, id: "a1")
        return try answer.sealed(phone.answer.signature(for: answer.signingInput).rawRepresentation)
    }

    @Test func anAnswerArrivesAsItWasGiven() throws {
        let token = try SealedToken.open(
            answer(.init(isAllowed: true, scopes: [.init(.observe)], duration: .init(.session))), with: macSealing)
        let claims = try TokenJSON.decode(
            Schemas.AnswerClaims.self,
            from: SignedToken.verify(token, type: TokenType.answer, by: phone.answer.publicKey))
        #expect(claims.iss == phone.id && claims.jti == "a1" && claims.question == "q1" && claims.digest == "d")
        #expect(claims.decision.isAllowed && claims.decision.scopes == [.init(.observe)])
    }

    @Test func theLengthOfAnAnswerDoesNotTellAllowFromDontAllow() throws {
        let one = try answer(.init(isAllowed: false))
        let other = try answer(
            .init(isAllowed: true, scopes: [.init(.observe), .init(.input)], duration: .init(.always)))
        #expect(one.count == other.count)
    }

    @Test(arguments: [
        (Schemas.GivenDecision(isAllowed: false), true),
        (.init(isAllowed: true), false),
        (.init(isAllowed: true, scopes: [.init(.observe)], duration: .init(.session)), true),
        (.init(isAllowed: true, scopes: [.init(.observe), .init(.input)], duration: .init(.session)), true),
        (.init(isAllowed: true, scopes: [.init(.execAdmin)], duration: .init(.session)), false),
        (.init(isAllowed: true, scopes: [.init(.observe)], duration: .init(.always)), false),
        (.init(isAllowed: true, scopes: [.init(.observe)]), false),
    ])
    func aQuestionTakesOnlyWhatItOffers(_ decision: Schemas.GivenDecision, _ isOffered: Bool) {
        #expect(Self.question().offers(decision) == isOffered)
    }

    @Test func oneCopyIsOfferedBesideTheFolder() {
        var question = Self.question()
        question.kind = .init(.copyFile)
        question.useMachine = nil
        #expect(question.offers(.init(isAllowed: true)))
        let forSession = Components.Schemas.GivenDecision(isAllowed: true, duration: .init(.session))
        #expect(question.offers(forSession))
        #expect(question.offers(.init(isAllowed: true, scopes: [.init(.observe)])) == false)
    }
}
