import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

// The one-line tokens of docs/remote-protocol.md section 9.
@Suite struct CompactJOSETests {
    let signing = P256.Signing.PrivateKey()
    let sealing = P256.KeyAgreement.PrivateKey()

    // draft-ietf-jose-hpke-encrypt-22's own example for HPKE-7, made by another implementation.
    @Test func opensTheDraftsExample() throws {
        let key = try P256.KeyAgreement.PrivateKey(
            rawRepresentation: #require(Base64URL.decode("nklFxo0VoD3POieIKD2I_6O4pyuoX1755y_r8My3kL4")))
        let token = """
            eyJhbGciOiJIUEtFLTciLCJraWQiOiJZR2RMUGlabm8wdlYza0pLdTRrRU1RRWpLM191cEZGMkRfbEZEZjFGRndrIn0.BL2AEDUZhRslwuzyKdVKVaGwBpFly_SgLlxy2wTg42Vyfob2tCdv0SgN6OMR16kilUZ17jafK0Gzw0plYKGm08Y..0-DVK3WNJxSSX4hn0KgFlV4vRS4iJLiNCmjl9J4QKCYiOzmdHmWXvB4MS56wOmpVhDbboVIC0wOBxsUlWIXIg6N9DSlu-iwlgiqrVj2v61LrX-qjB7MAg0X5DQJSOWg-saAkhf2lEJ4z0meZIdAlY93_vgAUHKoHsSp_EciL28JtLrBU18WHv34eHONzWsVYdj-ycaBqLUAkcfYrlNZrVpCR6OdNXkuOmkhqrIZjFEl67VZVY5NfbvyFRAkkqgd42wvATdGk2gw_jDZe1fvzGNuV-e5UCrHQ-5Es2rmsLe-nfeB_9iUe-2nZswWS2qndvz6ZANF9Kj2QMJXCLN7RRSLLjP58sxoyDZC8nRBdJxsJKXc8G5eYFLJ1Bc4w.
            """
        #expect(try CompactJWE.keyID(of: token) == JWK(key.publicKey).thumbprint)
        #expect(try CompactJWE.open(token, with: key).hasPrefix("You can trust us to stick with you"))
    }

    @Test func aTokenComesBackAsItWent() throws {
        let token = try CompactJWS.sign(Data("claims".utf8), type: QuestionToken.answer, with: signing)
        let sealed = try CompactJWE.seal(token, to: sealing.publicKey)
        #expect(try CompactJWE.open(sealed, with: sealing) == token)
        #expect(try CompactJWS.keyID(of: token) == JWK(signing.publicKey).thumbprint)
        #expect(
            try CompactJWS.verify(token, type: QuestionToken.answer, by: signing.publicKey) == Data("claims".utf8))
    }

    @Test func aSignatureCountsForItsTypeAndItsWordsAlone() throws {
        let token = try CompactJWS.sign(Data("claims".utf8), type: QuestionToken.answer, with: signing)
        #expect(throws: JOSE.Problem.mismatched("typ")) {
            try CompactJWS.verify(token, type: QuestionToken.closing, by: signing.publicKey)
        }
        #expect(throws: JOSE.Problem.badSignature) {
            try CompactJWS.verify(token, type: QuestionToken.answer, by: P256.Signing.PrivateKey().publicKey)
        }
        var parts = token.components(separatedBy: ".")
        parts[1] = Base64URL.encode(Data("others".utf8))
        #expect(throws: JOSE.Problem.badSignature) {
            try CompactJWS.verify(parts.joined(separator: "."), type: QuestionToken.answer, by: signing.publicKey)
        }
    }

    @Test func aSealedTokenIsForOneReaderAndWhole() throws {
        let sealed = try CompactJWE.seal("token", to: sealing.publicKey)
        #expect(throws: JOSE.Problem.notARecipient) {
            try CompactJWE.open(sealed, with: P256.KeyAgreement.PrivateKey())
        }
        var parts = sealed.components(separatedBy: ".")
        // The header is authenticated though it is readable.
        parts[0] = Base64URL.encode(
            Data(#"{"alg":"HPKE-7","kid":"\#(JWK(sealing.publicKey).thumbprint)"}"#.utf8))
        #expect(throws: JOSE.Problem.undecryptable) {
            try CompactJWE.open(parts.joined(separator: "."), with: sealing)
        }
        parts = sealed.components(separatedBy: ".")
        parts[4] = "AA"
        #expect(throws: JOSE.Problem.self) { try CompactJWE.open(parts.joined(separator: "."), with: sealing) }
    }

    @Test(arguments: [
        #"{"alg":"none","kid":"KID","typ":"osmates-answer+jwt"}"#,
        #"{"alg":"HS256","kid":"KID","typ":"osmates-answer+jwt"}"#,
        #"{"alg":"ES256","kid":"KID","typ":"osmates-answer+jwt","crit":["exp"]}"#,
        #"{"alg":"ES256","alg":"none","kid":"KID","typ":"osmates-answer+jwt"}"#,
        #"{"alg":"ES256","typ":"osmates-answer+jwt"}"#, "[]", "",
    ]) func aHeaderNobodyUnderstandsIsRefused(_ header: String) throws {
        let header = header.replacing("KID", with: JWK(signing.publicKey).thumbprint)
        let input = Base64URL.encode(Data(header.utf8)) + "." + Base64URL.encode(Data("claims".utf8))
        let signature = try signing.signature(for: Data(input.utf8)).rawRepresentation
        #expect(throws: JOSE.Problem.self) {
            try CompactJWS.verify(
                input + "." + Base64URL.encode(signature), type: QuestionToken.answer, by: signing.publicKey)
        }
    }

    @Test(arguments: ["", ".", "..", "a.b", "a.b.c.d", "a.b.c.d.e.f"]) func theRightNumberOfParts(_ text: String) {
        #expect(throws: JOSE.Problem.self) { try CompactJWS.keyID(of: text) }
        #expect(throws: JOSE.Problem.self) { try CompactJWE.keyID(of: text) }
    }
}
