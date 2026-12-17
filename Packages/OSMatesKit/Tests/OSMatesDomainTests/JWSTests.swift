import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

// JWS in the Flattened JSON Serialization with ES256, as roaming's signed objects are (ADR-0260 points 6, 7 and 14).
@Suite struct JWSTests {
    // RFC 7515 appendix A.3: ES256 over the JWT of A.1, with the key's x and y.
    static let protected = "eyJhbGciOiJFUzI1NiJ9"
    static let payload =
        "eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVlfQ"
    static let signature = "DtEhU3ljbEg8L38VWAfUAqOyKAM6-Xx-F4GawxaepmXFCgfTjDxw5djxLa8ISlSApmWQxfKTUJqPP3-Kg6NU1Q"

    static func rfcKey() throws -> P256.Signing.PublicKey {
        let x = try #require(Base64URL.decode("f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU"))
        let y = try #require(Base64URL.decode("x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0"))
        return try P256.Signing.PublicKey(rawRepresentation: x + y)
    }

    static func json(_ members: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: members, options: .sortedKeys)
    }

    @Test func rfc7515sES256ExampleVerifies() throws {
        let d = try #require(Base64URL.decode("jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI"))
        #expect(
            try P256.Signing.PrivateKey(rawRepresentation: d).publicKey.rawRepresentation
                == Self.rfcKey().rawRepresentation)
        let jws = try JWS(
            json: Self.json(["protected": Self.protected, "payload": Self.payload, "signature": Self.signature]))
        #expect(jws.header == JOSEHeader(alg: "ES256"))
        let payload = try jws.payload(verifiedWith: Self.rfcKey())
        #expect(
            payload == Data("{\"iss\":\"joe\",\r\n \"exp\":1300819380,\r\n \"http://example.com/is_root\":true}".utf8))
    }

    // RFC 7515 appendix A.7: the same signature, flattened, with an unprotected `kid`.
    @Test func rfc7515sFlattenedExampleVerifiesWithItsUnprotectedKid() throws {
        let jws = try JWS(
            json: Data(
                """
                {"payload":"\(Self.payload)","protected":"\(Self.protected)",
                 "header":{"kid":"e9bc097a-ce51-4036-9562-d2ade882db0d"},"signature":"\(Self.signature)"}
                """.utf8))
        #expect(jws.header.kid == "e9bc097a-ce51-4036-9562-d2ade882db0d")
        #expect(throws: Never.self) { try jws.payload(verifiedWith: Self.rfcKey()) }
    }

    @Test func aSignedPayloadVerifiesWithItsKeyAlone() throws {
        let key = P256.Signing.PrivateKey()
        let signed = try JWS.sign(Data(#"{"sequence":7}"#.utf8), header: JOSEHeader(kid: "mac-a"), with: key)
        let parsed = try JWS(json: signed.encoded())
        #expect(parsed.header == JOSEHeader(alg: "ES256", kid: "mac-a"))
        #expect(try parsed.payload(verifiedWith: key.publicKey) == Data(#"{"sequence":7}"#.utf8))
        #expect(throws: JOSE.Problem.badSignature) {
            try parsed.payload(verifiedWith: P256.Signing.PrivateKey().publicKey)
        }
        let members = try #require(JSONSerialization.jsonObject(with: signed.encoded()) as? [String: String])
        #expect(Set(members.keys) == ["protected", "payload", "signature"])
        let signature = try #require(members["signature"])
        #expect(Base64URL.decode(signature)?.count == 64)
    }

    @Test func aChangeToAnySignedPartFailsTheSignature() throws {
        let key = P256.Signing.PrivateKey()
        let signed = try JWS.sign(Data("roster".utf8), header: JOSEHeader(kid: "mac-a"), with: key)
        let signature = try #require(Base64URL.decode(signed.serialized.signature))
        var flipped = signature
        flipped[40] ^= 1
        let changes: [JWS.Serialized] = [
            .init(
                protected: signed.serialized.protected, payload: Base64URL.encode(Data("Roster".utf8)),
                signature: signed.serialized.signature),
            .init(
                protected: Base64URL.encode(Data(#"{"alg":"ES256","kid":"mac-b"}"#.utf8)),
                payload: signed.serialized.payload, signature: signed.serialized.signature),
            .init(
                protected: signed.serialized.protected, payload: signed.serialized.payload,
                signature: Base64URL.encode(flipped)),
            .init(
                protected: signed.serialized.protected, payload: signed.serialized.payload,
                signature: Base64URL.encode(signature.prefix(63))),
        ]
        for change in changes {
            let jws = try JWS(json: JSONEncoder().encode(change))
            #expect(throws: JOSE.Problem.badSignature) { try jws.payload(verifiedWith: key.publicKey) }
        }
    }

    @Test func onlyAnES256HeaderThatNamesEachParameterOnceIsTaken() throws {
        func parsed(_ header: String, unprotected: String? = nil) throws -> JWS {
            var members = ["protected": Base64URL.encode(Data(header.utf8)), "payload": "", "signature": ""]
            if let unprotected {
                members["header"] = unprotected
            }
            let json = members.sorted { $0.key < $1.key }.map { member in
                member.key == "header" ? "\"header\":\(member.value)" : "\"\(member.key)\":\"\(member.value)\""
            }
            return try JWS(json: Data(("{" + json.joined(separator: ",") + "}").utf8))
        }
        #expect(throws: JOSE.Problem.unsupported("HS256")) { try parsed(#"{"alg":"HS256"}"#) }
        #expect(throws: JOSE.Problem.unsupported("no alg")) { try parsed("{}", unprotected: #"{"alg":"ES256"}"#) }
        #expect(throws: JOSE.Problem.unsupported("crit")) { try parsed(#"{"alg":"ES256","crit":["exp"],"exp":1}"#) }
        #expect(throws: JOSE.Problem.malformed("the header names kid twice")) {
            try parsed(#"{"alg":"ES256","kid":"a"}"#, unprotected: #"{"kid":"b"}"#)
        }
        #expect(throws: JOSE.Problem.malformed("the JWS's protected header names a member twice")) {
            try parsed(#"{"alg":"ES256","kid":"a","k\u0069d":"b"}"#)
        }
        #expect(throws: JOSE.Problem.malformed("the JWS names a member twice")) {
            try parsed(#"{"alg":"ES256"}"#, unprotected: #"{"kid":"a","kid":"b"}"#)
        }
        #expect(throws: Never.self) { try parsed(#"{"alg":"ES256","x-other":{"kid":[1,{"kid":2}]}}"#) }
        #expect(throws: JOSE.Problem.malformed("protected is not base64url")) {
            try JWS(json: Self.json(["protected": Self.protected + "=", "payload": "", "signature": ""]))
        }
    }

    // RFC 7638 section 3's members in order, hashed by Python's hashlib.
    @Test func aJWKIsNamedByItsThumbprint() throws {
        let jwk = JWK(try Self.rfcKey())
        #expect([jwk.kty, jwk.crv] == ["EC", "P-256"])
        #expect(jwk.x == "f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU")
        #expect(jwk.y == "x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0")
        #expect(jwk.thumbprint == "oKIywvGUpTVTyxMQ3bwIIeQUudfr_CkLMjCE19ECD-U")
        #expect(try jwk.signingKey().rawRepresentation == Self.rfcKey().rawRepresentation)
        let agreement = P256.KeyAgreement.PrivateKey()
        #expect(
            JWK(agreement.publicKey).thumbprint
                == JWK(try P256.Signing.PublicKey(rawRepresentation: agreement.publicKey.rawRepresentation)).thumbprint)
        var other = jwk
        other.crv = "P-384"
        #expect(throws: JOSE.Problem.unsupported("EC P-384")) { try other.signingKey() }
        other = jwk
        other.y = jwk.x
        #expect(throws: JOSE.Problem.malformed("the jwk is not a P-256 point")) { try other.signingKey() }
    }

    @Test func memberNamesAreComparedAfterTheirEscapes() {
        #expect(JOSE.namesEachMemberOnce(Data(#"{"a":{"a":1},"b":["a","a"],"c":"{\"a\":1}"}"#.utf8)))
        #expect(!JOSE.namesEachMemberOnce(Data(#"{"a":1,"\u0061":2}"#.utf8)))
        #expect(!JOSE.namesEachMemberOnce(Data(#"[{"x":1},{"y":{"z":1,"z":2}}]"#.utf8)))
        #expect(JOSE.namesEachMemberOnce(Data(#"[{"x":1},{"x":1}]"#.utf8)))
    }
}
