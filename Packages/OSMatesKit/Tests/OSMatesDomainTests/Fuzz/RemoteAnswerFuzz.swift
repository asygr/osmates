import CryptoKit
import Foundation
import OSMatesTesting

@testable import OSMatesDomain

// What a device answers, over the network or through iCloud, where anyone with the Apple Account can write (ADR-0103,
// ADR-0273). The first byte says what the rest is: the sealed token, the token a sealed one holds, the claims a paired
// device signed, or a record. Nothing the answer key signed is taken beyond Don't Allow and the quick Allow.
enum RemoteAnswerFuzz {
    struct World: Sendable {
        let mac: MacRemoteKeys
        let device: PairedDevice
        let answer: P256.Signing.PrivateKey
        let question: RemoteQuestion
        let digest: String
        let ledger: QuestionLedger
    }

    static let placeholders = (device: "DEVICE", mac: "MAC", digest: "DIGEST")

    // Signatures differ from run to run, so an input names the digest and the keys by a word.
    static let world: World = {
        let mac = MacRemoteKeys(
            signing: P256.Signing.PrivateKey(), sealing: P256.KeyAgreement.PrivateKey(),
            requests: SymmetricKey(size: .bits256))
        let device = AnsweringDevice()
        guard let id = ApprovalID("apr-0123456789ab") else { fatalError("remote-answer: no ID") }
        let request = ApprovalRequest(
            id: id, sequence: 1, client: RemoteQuestionTests.agent, session: .remote(RemoteSessionID()),
            transport: .device,
            subject: RemoteQuestionTests.grant([.observe], offered: [.observe, .input, .usb]),
            createdAt: RemoteQuestionTests.asked)
        var ledger = QuestionLedger()
        ledger.follow([AskedQuestion(request)], at: 1, now: request.createdAt)
        guard let entry = try? ledger.entry(request.id.rawValue, for: device.tls.id, signedBy: mac.signing) else {
            fatalError("remote-answer: no question")
        }
        return World(
            mac: mac, device: device.paired(), answer: device.answer, question: entry.question, digest: entry.digest,
            ledger: ledger)
    }()

    static let target = FuzzTarget(
        name: "remote-answer", maximumSize: 4096,
        tokens: [
            #""iss":"#, #""aud":"#, #""jti":"#, #""iat":"#, #""question":"#, #""digest":"#, #""decision":"#,
            #""isAllowed":true"#, #""isAllowed":false"#, #""scopes":["observe"]"#, #""usb""#, #""duration":"session""#,
            #""duration":"always""#, placeholders.device, placeholders.mac, placeholders.digest, "apr-0123456789ab",
            "apr-0123456789ab-2", ".", "..", "eyJhbGciOiJIUEtFLTciLCJraWQiOiI", "null", "[\"", "\",\"",
        ].map { Array($0.utf8) },
        seeds: [
            seed("claims-deny", 2, claims(#"{"isAllowed":false}"#)),
            seed("claims-quick", 2, claims(#"{"isAllowed":true,"scopes":["observe"],"duration":"session"}"#)),
            seed("claims-more", 2, claims(#"{"isAllowed":true,"scopes":["observe","usb"],"duration":"always"}"#)),
            seed("claims-unknown", 2, claims(#"{"isAllowed":true,"only":"this"}"#)),
            seed("token", 1, "eyJhbGciOiJFUzI1NiIsImtpZCI6ImEiLCJ0eXAiOiJvc21hdGVzLWFuc3dlcitqd3QifQ.e30.AAAA"),
            seed("sealed", 0, "eyJhbGciOiJIUEtFLTciLCJraWQiOiJhIn0.BAAA..AAAA."),
            seed("record", 3, #"["a.b..c.","d"]"#),
        ]
    ) { bytes in _ = run(bytes) }

    static func seed(_ label: String, _ kind: UInt8, _ text: String) -> FuzzSeed {
        FuzzSeed(label, [kind] + Array(text.utf8))
    }

    static func claims(_ decision: String) -> String {
        """
        {"iss":"\(placeholders.device)","aud":"\(placeholders.mac)","jti":"1","iat":1,"question":"apr-0123456789ab",\
        "digest":"\(placeholders.digest)","decision":\(decision)}
        """
    }

    static func run(_ bytes: some Collection<UInt8>) -> QuestionLedger.Verdict? {
        guard let kind = bytes.first else { return nil }
        let rest = Data(bytes.dropFirst())
        let text = String(decoding: rest, as: UTF8.self)
        switch kind % 4 {
        case 0: return judge(text)
        case 1: return (try? CompactJWE.seal(text, to: world.mac.sealing.publicKey)).flatMap(judge)
        case 2:
            let claims = text.replacing(placeholders.device, with: world.device.id.rawValue)
                .replacing(placeholders.mac, with: world.mac.macID).replacing(placeholders.digest, with: world.digest)
            guard
                let token = try? CompactJWS.sign(
                    Data(claims.utf8), type: QuestionToken.answer, with: world.answer),
                let sealed = try? CompactJWE.seal(token, to: world.mac.sealing.publicKey)
            else { fatalError("remote-answer: no token") }
            return judge(sealed)
        default:
            if let envelope = try? CloudEnvelope(data: rest) {
                guard let data = try? envelope.data(), (try? CloudEnvelope(data: data)) == envelope else {
                    fatalError("remote-answer: a record that doesn't write back as itself")
                }
            }
            return nil
        }
    }

    private static func judge(_ sealed: String) -> QuestionLedger.Verdict? {
        guard
            let verdict = try? world.ledger.judge(
                sealed, by: .cloud, from: nil, devices: [world.device], keys: world.mac,
                now: RemoteQuestionTests.asked)
        else { return nil }
        guard case .take(let answer) = verdict, !answer.isConfirmed,
            answer.decision == .deny || world.question.quickAllow?.means(answer.decision) == true
        else { fatalError("remote-answer: taken without the person's confirmation") }
        return verdict
    }
}
