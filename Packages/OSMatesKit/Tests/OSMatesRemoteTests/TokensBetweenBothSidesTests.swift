import CryptoKit
import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesTesting
import Testing

@testable import OSMatesDomain

// What the Mac seals the phone's own code opens, and the other way round.
@Suite struct TokensBetweenBothSidesTests {
    let mac = MacRemoteKeys(
        signing: P256.Signing.PrivateKey(), sealing: P256.KeyAgreement.PrivateKey(),
        requests: SymmetricKey(size: .bits256))
    let answer = P256.Signing.PrivateKey()
    let confirmation = P256.Signing.PrivateKey()
    let sealing = P256.KeyAgreement.PrivateKey()
    let tls = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
    let start = Date(timeIntervalSince1970: 2_000_000_000)

    var phone: PairedDevice {
        PairedDevice(
            id: tls.id, name: "Phone", kind: .iPhone, fingerprint: tls.fingerprint,
            keys: PairedDeviceKeys(
                answer: JWK(answer.publicKey), sealing: JWK(sealing.publicKey),
                confirmation: JWK(confirmation.publicKey)), pairedAt: start)
    }

    @Test(arguments: [false, true]) func aQuestionItsAnswerAndItsClosing(_ isConfirmed: Bool) throws {
        var request = ApprovalRequest(
            sequence: 1, client: AgentClient(key: "com.example.agent", kind: .team, name: "Example Agent"),
            session: .remote(RemoteSessionID()), transport: .device,
            subject: .copy(
                CopyQuestion(
                    direction: .toMac, machine: VirtualMachineID(), machineName: "dev", guestPath: "/tmp/a.txt",
                    hostPath: "/Users/me/a.txt", folder: "/Users/me")),
            createdAt: start)
        var ledger = QuestionLedger()
        ledger.follow([AskedQuestion(request)], at: 1, now: start)
        let reader = QuestionReader(macs: [.init(signingKey: mac.signing.publicKey, deviceID: tls.id.rawValue)])
        let copy = try #require(try ledger.copies(for: [phone], signedBy: mac.signing).first)
        let opened = try reader.question(
            in: SealedEnvelope(data: copy.sealed().data()), named: copy.name, with: sealing)
        #expect(opened.question.id == request.id.rawValue && opened.macID == mac.macID)
        #expect(opened.question.copyFile?.folder == "/Users/me" && opened.question.quickAllow == nil)

        let key = isConfirmed ? confirmation : answer
        let unsigned = try UnsignedAnswer(
            .init(isAllowed: isConfirmed), to: opened.question.id, digest: opened.digest, macID: opened.macID,
            macKey: mac.sealing.publicKey, from: tls.id.rawValue, keyID: JWK(key.publicKey).thumbprint, at: start)
        let sealed = try unsigned.sealed(key.signature(for: unsigned.signingInput).rawRepresentation)
        let verdict = try ledger.judge(sealed, by: .cloud, from: nil, devices: [phone], keys: mac, now: start)
        guard case .take(let taken) = verdict else {
            Issue.record("\(verdict)")
            return
        }
        #expect(taken.decision.isAllowed == isConfirmed && taken.isConfirmed == isConfirmed)

        request.state = isConfirmed ? ApprovalState.allowed : .denied
        request.closing = ApprovalClosing(
            reason: isConfirmed ? .allowed : .denied, at: start, by: phone.reference, decision: taken.decision,
            digest: taken.digest)
        ledger.follow([AskedQuestion(request)], at: 2, now: start)
        let end = try #require(try ledger.copies(for: [phone], signedBy: mac.signing).first)
        let closed = try reader.closing(in: SealedEnvelope(data: end.sealed().data()), named: end.name, with: sealing)
        #expect(closed.questionID == request.id.rawValue && closed.closing.isByCaller == true)
    }
}
