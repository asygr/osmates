import CryptoKit
import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import RawStructuredFieldValues
import Testing

@testable import OSMatesRemoteProtocol

@Suite(.timeLimit(.minutes(1))) struct ProtocolTests {
    let longName = String(repeating: "n", count: 256)

    // RFC 9421 appendix B.2.4 with the key of B.1.3.
    @Test func theRFCsOwnSignature() throws {
        let field =
            #"("@status" "content-type" "content-digest" "content-length");created=1618884473;keyid="test-key-ecc-p256""#
        var parser = StructuredFieldValueParser(Array(field.utf8))
        guard case .innerList(let list) = try #require(try parser.parseListFieldValue().first) else {
            Issue.record("no list")
            return
        }
        let digest =
            "sha-512=:mEWXIS7MaLRuGgxOBdODa3xqM1XdEvxoYhvlCFJ41QJgJc4GTsPp29l5oGX69wWdXymyU0rjJuahq4l5aGgfLQ==:"
        let base = try ConfirmationSignature.base(
            [
                ("@status", "200"), ("content-type", "application/json"), ("content-digest", digest),
                ("content-length", "23"),
            ], list)
        let key = try P256.Signing.PublicKey(
            rawRepresentation: #require(Data(base64URL: "qIVYZVLCrPZHGHjP17CTW0_-D9Lfw0EkjqF7xB4FivA"))
                + #require(Data(base64URL: "Mc4nN9LTDOBhfoUeg8Ye9WedFRhnZXZJA12Qp0zZ6F0")))
        let raw = try #require(
            Data(
                base64Encoded:
                    "wNmSUAhwb5LxtOtOpNa6W5xj067m5hFrj0XQ4fvpaCLx0NKocgPquLgyahnzDnDAUy5eCdlYUEkLIj+32oiasw=="))
        #expect(key.isValidSignature(try .init(rawRepresentation: raw), for: base))
        #expect(!key.isValidSignature(try .init(rawRepresentation: raw), for: base + Data("x".utf8)))
    }

    // The same figures stand in docs/remote-protocol.md. They were worked out with Python's hashlib.
    @Test func theComparedCode() {
        let nonces = (Data(repeating: 1, count: 32), Data(repeating: 2, count: 32))
        #expect(PairingCode.commitment(to: nonces.0) == "cs1uhCLEB_ttCYaQ8RMLfe1-wvf14dML2dUh8BU2N5M")
        #expect(
            PairingCode.digits(
                macKeyDER: Data("mac".utf8), deviceKeyDER: Data("device".utf8), deviceSecret: nonces.0,
                macNonce: nonces.1) == "642338")
    }

    @Test func theCodeOnTheMacsScreen() throws {
        let link = PairingLink(
            name: "Mac Studio & Co", tlsKeyHash: Data(repeating: 3, count: 32), secret: Data(repeating: 4, count: 32),
            addresses: ["mac-studio.local:7331", "[fd7a:115c:a1e0::1]:7331", "192.168.1.20:7331"])
        let url = try #require(link.url)
        #expect(try PairingLink(url) == link)
        #expect(url.absoluteString.count < 400)
        func read(_ name: String, _ addresses: [String]) -> PairingLink? {
            let key = Data(repeating: 3, count: 32)
            return PairingLink(name: name, tlsKeyHash: key, secret: key, addresses: addresses).url
                .flatMap { try? PairingLink($0) }
        }
        #expect(read("Mac\u{202E}\n Studio", ["a.local:7331"])?.name == "Mac Studio")
        #expect(read("", ["a.local:7331"]) == nil && read(String(repeating: "a", count: 65), ["a.local:7331"]) == nil)
        #expect(read("Mac", Array(repeating: "a.local:7331", count: 9)) == nil)
        for address in [
            "a.local", "a.local:0", "a.local:99999", "me@a.local:7331", "a.local:7331/x", "a.local:7331?b", "",
        ] {
            #expect(read("Mac", [address]) == nil, "\(address)")
        }
        let good = url.absoluteString
        for wrong in [
            "https://example.com/pair?v=1", "osmates://pair?v=1&n=a&k=AA&s=AA&a=b", "osmates://pair?n=a",
            "osmates://pair?v=x", good + "#more", good + "&v=1", good + "&s=AA",
            good.replacing("://pair", with: "://pair/more"), good.replacing("://pair", with: "://me@pair"),
        ] {
            #expect(throws: PairingLink.Unreadable.notAPairingCode, "\(wrong)") {
                try PairingLink(#require(URL(string: wrong)))
            }
        }
        #expect(throws: PairingLink.Unreadable.laterVersion) {
            try PairingLink(#require(URL(string: "osmates://pair?v=2&n=a")))
        }
    }

    @Test func digitsKeepTheirLeadingZeros() {
        let codes = (0..<200).map {
            PairingCode.digits(
                macKeyDER: Data(), deviceKeyDER: Data(), deviceSecret: Data([$0]), macNonce: Data())
        }
        #expect(codes.allSatisfy { $0.count == 6 && $0.allSatisfy(\.isNumber) })
        #expect(codes.contains { $0.hasPrefix("0") })
    }

    // A stream that somebody holds back and lets go later, from the first input on.
    @Test func inputHeldBackLooksOldFromTheStart() {
        // The viewer's clock is 1,000,000 ms ahead, and the way takes 30 ms each way.
        var clock = InputClock()
        #expect(clock.isTooLate(1_000_000, now: 0))
        var mark = clock.mark(at: 0)
        var isKnown = clock.answered(mark, viewerTime: 1_000_030)
        #expect(mark == 1 && isKnown)
        #expect(clock.age(ofInputAt: 1_000_100, now: 130) == 60)
        #expect(!clock.isTooLate(1_000_100, now: 130))
        #expect(clock.isTooLate(1_000_100, now: 3_200))
        #expect(!clock.isTooLate(1_000_100, now: 3_200, limit: InputClock.oldestWhenTaken))

        // Everything is held for 8 s, the answer to the first mark too.
        var held = InputClock()
        mark = held.mark(at: 0)
        isKnown = held.answered(mark, viewerTime: 1_000_030)
        #expect(isKnown && held.isTooLate(1_000_500, now: 8_500))
        // An answer made late, or a clock that lies ahead, only makes input look older.
        mark = held.mark(at: 500)
        isKnown = held.answered(mark, viewerTime: 1_009_000)
        #expect(isKnown && held.age(ofInputAt: 1_000_100, now: 130) == 60)
    }

    // Ten hours of marks between clocks that run 200 millionths apart, with 30 ms each way.
    @Test(arguments: [-0.0002, 0.0002]) func clocksThatDriftForAWorkday(_ drift: Double) {
        var clock = InputClock()
        func time(_ here: Int64) -> UInt32 { UInt32(here + 1_000_000 + Int64(Double(here) * drift)) }
        var now: Int64 = 0
        for _ in 0..<(10 * 360) {
            let isKnown = clock.answered(clock.mark(at: now), viewerTime: time(now + 30))
            #expect(isKnown)
            now += 10_000
        }
        #expect(!clock.isTooLate(time(now - 2_900), now: now))
        #expect(clock.isTooLate(time(now - 3_020), now: now))
    }

    @Test func onlyTheMarksSentAreAnsweredAndEachOnce() {
        var clock = InputClock()
        func answer(_ number: UInt32) -> Bool { clock.answered(number, viewerTime: .max) }
        #expect(!answer(0) && !answer(1))
        let first = clock.mark(at: 0)
        let second = clock.mark(at: 10_000)
        #expect(!answer(second))
        #expect(answer(first))
        #expect(!answer(first))
        #expect(answer(second))
        #expect(!answer(second + 1))
    }

    @Test func theAgentBehindAnotherMac() throws {
        let agent = AgentField(
            identity: .signed, key: "com.example.agent", name: "Trợ lý \"A\"", signer: "Example", reportedName: nil)
        #expect(AgentField(field: try agent.field()) == agent)
        #expect(AgentField(field: #"identity=guest, key=%"a", name=%"b""#) == nil)
        #expect(AgentField(field: #"identity=signed, key=%"a""#) == nil)
        #expect(AgentField(field: #"identity=signed, key=%"a", name=%"%e2%80%ae""#) == nil)
        #expect(AgentField(field: #"identity=signed, key="a", name="b""#) == nil)
        #expect(AgentField(field: "") == nil && AgentField(field: nil) == nil)
    }

    @Test func whatTheSenderWritesTheReceiverTakes() throws {
        let agent = AgentField(
            identity: .unsigned, key: String(repeating: "é", count: 2048), name: "A\u{202E}\n" + longName,
            signer: "\u{7}", reportedName: longName)
        #expect(agent.name == "A" + longName.dropLast() && agent.signer == nil)
        #expect(throws: AgentField.Unusable.self) { try agent.field() }
        let shorter = AgentField(identity: .unsigned, key: String(repeating: "a", count: 4096), name: agent.name)
        #expect(AgentField(field: try shorter.field()) == shorter)
        for (key, name) in [("", "a"), (String(repeating: "a", count: 4097), "a"), ("a", "\n")] {
            #expect(throws: AgentField.Unusable.self) {
                try AgentField(identity: .signed, key: key, name: name).field()
            }
        }
        let long = "identity=signed, key=%\"a\", name=%\"\(longName)a\""
        #expect(AgentField(field: long) == nil)
        #expect(AgentField(field: "identity=signed, key=%\"a\", name=%\"b\", signer=1") == nil)
    }

    // MARK: - Confirmations

    let key = P256.Signing.PrivateKey()

    func signed(_ edit: (inout HTTPRequest) -> Void = { _ in }) async throws -> HTTPRequest {
        var request = HTTPRequest(
            method: .delete, scheme: nil, authority: nil, path: "/v1/machines/m1?snapshotCount=3",
            headerFields: [.idempotencyKey: "\"0123456789abcdef\""])
        let challenge = try ConfirmationSignature.challenge(
            for: request, hasBody: false, keyID: key.publicKey.thumbprint, nonce: "n1", macID: "mac")
        try await ConfirmationSignature.sign(
            &request, body: nil, answering: challenge, macID: "mac", keyID: key.publicKey.thumbprint, at: .now
        ) { try key.signature(for: $0).rawRepresentation }
        edit(&request)
        return request
    }

    func verify(_ request: HTTPRequest, body: Data? = nil, nonce: String = "n1", macID: String = "mac") throws {
        try ConfirmationSignature.verify(request, body: body, nonce: nonce, macID: macID, key: key.publicKey)
    }

    @Test func aConfirmationHoldsForItsRequestAlone() async throws {
        let request = try await signed()
        try verify(request)
        #expect(try ConfirmationSignature.nonce(of: request) == "n1")
        #expect(throws: ConfirmationError.otherMac) { try verify(request, macID: "other") }
        #expect(throws: ConfirmationError.otherNonce) { try verify(request, nonce: "n2") }
        #expect(throws: ConfirmationError.otherBody) { try verify(request, body: Data("a".utf8)) }
        let other = try await signed { $0.path = "/v1/machines/m2?snapshotCount=3" }
        #expect(throws: ConfirmationError.badSignature) { try verify(other) }
        let bare = try await signed { $0.headerFields[.idempotencyKey] = nil }
        #expect(throws: ConfirmationError.otherParts) { try verify(bare) }
    }

    // Anything this protocol doesn't have in a signature is refused, not passed over.
    @Test(arguments: [
        ("\"@method\"", "\"@method\";req"), (";created=", ";expires=1;created="),
        (";tag=", ";alg=\"hmac-sha256\";tag="),
    ])
    func aSignatureWithMoreInItIsMalformed(_ old: String, _ new: String) async throws {
        let request = try await signed { request in
            request.headerFields[.signatureInput] = request.headerFields[.signatureInput]?.replacing(old, with: new)
        }
        #expect(throws: ConfirmationError.malformed) { try verify(request) }
    }

    @Test func aSignatureWithoutItsTimeIsMalformed() async throws {
        let request = try await signed { request in
            request.headerFields[.signatureInput] = request.headerFields[.signatureInput]?
                .replacing(/;created=\d+/, with: "")
        }
        #expect(throws: ConfirmationError.malformed) { try verify(request) }
    }

    // MARK: - Public keys

    @Test func aKeyComesBackFromItsWords() throws {
        #expect(Components.Schemas.PublicKey(key.publicKey).signingKey?.thumbprint == key.publicKey.thumbprint)
        let sealing = P256.KeyAgreement.PrivateKey().publicKey
        #expect(
            Components.Schemas.PublicKey(sealing).agreementKey?.rawRepresentation == sealing.rawRepresentation)
        var other = Components.Schemas.PublicKey(key.publicKey)
        other.y = other.x
        #expect(other.signingKey == nil && other.agreementKey == nil)
    }

    // RFC 7518 section 6.2.1.2.
    @Test func aKeyHasBothCoordinatesInFull() {
        let raw = key.publicKey.rawRepresentation
        for length in [31, 33] {
            var other = Components.Schemas.PublicKey(key.publicKey)
            other.x = raw.prefix(length).base64URL
            other.y = raw.suffix(64 - length).base64URL
            #expect(other.signingKey == nil && other.agreementKey == nil, "\(length)")
        }
    }

    @Test func bytesHaveOneText() {
        #expect(Data(base64URL: "YQ") == Data("a".utf8) && Data(base64URL: "") == Data())
        #expect(Data(base64URL: "_-8")?.base64URL == "_-8")
        for wrong in ["a+b/", "YQ==", "YR", "Y", "Y Q", "YQ\n", "é"] {
            #expect(Data(base64URL: wrong) == nil, "\(wrong)")
        }
    }
}
