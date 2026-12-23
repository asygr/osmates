import CryptoKit
import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import Testing

@testable import OSMatesRemoteProtocol

// Every reader of what another computer or a camera sent, over changes a seed fixes. None may trap, and what one takes
// it writes back as something it takes again.
@Suite(.timeLimit(.minutes(1))) struct MutationTests {
    // SplitMix64.
    struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ value >> 30) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ value >> 27) &* 0x94D0_49BB_1331_11EB
            return value ^ value >> 31
        }
    }

    static let pieces = [
        "%", "%\"", "%00", "%e2%80%ae", "\"", ";", ",", "=", "(", ")", "?1", ":AA==:", "@1", "&a=", "&v=2", "#",
        "[::1]",
        ":7331", "-1", "99999999999999999", "\u{0}", "\u{202E}", "é", " ", "\t", "osmates=", ";created=1", "\"@path\"",
    ]

    func changes(_ seeds: [String], count: Int = 4000, _ check: (String) throws -> Void) rethrows {
        for (number, seed) in seeds.enumerated() {
            var generator = Generator(state: UInt64(number + 1))
            for _ in 0..<count {
                var bytes = Array(seed.utf8)
                for _ in 0...Int.random(in: 0..<4, using: &generator) {
                    let place = Int.random(in: 0...bytes.count, using: &generator)
                    let end = min(bytes.count, place + Int.random(in: 0..<12, using: &generator))
                    switch Int.random(in: 0..<4, using: &generator) {
                    case 0: bytes.removeSubrange(place..<end)
                    case 1: bytes.insert(contentsOf: Self.pieces.randomElement(using: &generator)!.utf8, at: place)
                    case 2: bytes.insert(contentsOf: Array(bytes[place..<end]), at: place)
                    default:
                        if place < bytes.count { bytes[place] = .random(in: .min ... .max, using: &generator) }
                    }
                }
                try check(String(decoding: bytes, as: UTF8.self))
            }
        }
    }

    @Test func pairingLinks() throws {
        let link = PairingLink(
            name: "Mac Studio", tlsKeyHash: Data(repeating: 3, count: 32), secret: Data(repeating: 4, count: 32),
            addresses: ["mac-studio.local:7331", "[fd7a:115c:a1e0::1]:7331"])
        var taken = 0
        try changes([try #require(link.url).absoluteString]) { text in
            guard let read = URL(string: text).flatMap({ try? PairingLink($0) }) else { return }
            taken += 1
            #expect(read.tlsKeyHash.count == 32 && read.secret.count == 32, "\(text)")
            let again = try PairingLink(#require(read.url))
            #expect(again == read, "\(text)")
        }
        #expect(taken > 0)
    }

    @Test func agentFields() throws {
        let agent = AgentField(
            identity: .signed, key: "com.example.agent", name: "Trợ lý", signer: "Example", reportedName: "a \"b\"")
        var taken = 0
        try changes([try agent.field()]) { text in
            guard let read = AgentField(field: text) else { return }
            taken += 1
            let field = try read.field()
            #expect(AgentField(field: field) == read, "\(text)")
        }
        #expect(taken > 0)
    }

    @Test func confirmations() async throws {
        let key = P256.Signing.PrivateKey()
        var request = HTTPRequest(
            method: .post, scheme: nil, authority: nil, path: "/v1/machines/m1/agent/undo?a=b",
            headerFields: [.idempotencyKey: "\"0123456789abcdef\""])
        let body = Data("{}".utf8)
        let challenge = try ConfirmationSignature.challenge(
            for: request, hasBody: true, keyID: key.publicKey.thumbprint, nonce: "n1", macID: "mac")
        try await ConfirmationSignature.sign(
            &request, body: body, answering: challenge, macID: "mac", keyID: key.publicKey.thumbprint, at: .now
        ) { try key.signature(for: $0).rawRepresentation }

        func isTaken(_ request: HTTPRequest) -> Bool {
            _ = try? ConfirmationSignature.nonce(of: request)
            return
                (try? ConfirmationSignature.verify(
                    request, body: body, nonce: "n1", macID: "mac", key: key.publicKey)) != nil
        }
        #expect(isTaken(request))
        // A field may be written in more than one way, so of these only that nothing traps.
        for name in [HTTPField.Name.signatureInput, .signature] {
            changes([request.headerFields[name] ?? ""], count: 1000) { text in
                var changed = request
                changed.headerFields[name] = text
                _ = isTaken(changed)
            }
        }
        for name in [HTTPField.Name.contentDigest, .idempotencyKey] {
            changes([request.headerFields[name] ?? ""], count: 1000) { text in
                var changed = request
                changed.headerFields[name] = text
                #expect(changed == request || !isTaken(changed), "\(name): \(text)")
            }
        }
        changes([request.path ?? ""], count: 1000) { text in
            var changed = request
            changed.path = text
            #expect(changed == request || !isTaken(changed), "\(text)")
        }
    }

    @Test func publicKeys() {
        let key = Components.Schemas.PublicKey(P256.Signing.PrivateKey().publicKey)
        changes([key.x]) { text in
            var changed = key
            changed.x = text
            guard let read = changed.signingKey else { return }
            // One key has one form.
            #expect(Components.Schemas.PublicKey(read) == changed, "\(text)")
        }
    }

    // What anybody with the person's iCloud account can write.
    @Test func questionTokens() throws {
        let (mac, sealing) = (P256.Signing.PrivateKey(), P256.KeyAgreement.PrivateKey())
        let token = try SignedToken.sign(Data(#"{"jti":"q1"}"#.utf8), type: TokenType.question, with: mac)
        let envelope = SealedEnvelope(tokens: [try SealedToken.seal(token, to: sealing.publicKey)])
        let reader = QuestionReader(macs: [.init(signingKey: mac.publicKey, deviceID: "phone")])
        changes([token], count: 1000) { text in
            let claims = try? SignedToken.verify(text, type: TokenType.question, by: mac.publicKey)
            #expect(claims == nil || text.split(separator: ".").prefix(2) == token.split(separator: ".").prefix(2))
            _ = try? reader.question(token: text)
        }
        try changes([String(decoding: envelope.data(), as: UTF8.self)], count: 1000) { text in
            guard let read = try? SealedEnvelope(data: Data(text.utf8)) else { return }
            _ = try? reader.question(in: read, named: "q1", with: sealing)
            _ = try? reader.closing(in: read, named: QuestionRecordName.closing(of: "q1"), with: sealing)
        }
    }
}
