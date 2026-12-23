import CryptoKit
import Foundation
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteProtocol

public struct AnswerSigner: AnswerSigning {
    private let confirmation: @Sendable () async throws -> SigningKey?
    private let answerKey: @Sendable () async throws -> SigningKey
    private let now: @Sendable () -> Date

    public init(keys: any DeviceKeys, now: @escaping @Sendable () -> Date = { .now }) {
        confirmation = { try await keys.confirmationKey() }
        answerKey = { try await keys.answerKey() }
        self.now = now
    }

    // For the demo, whose keys are of no Mac but its own.
    public init(confirmation: SigningKey, answer: SigningKey) {
        self.confirmation = { confirmation }
        answerKey = { answer }
        now = { .now }
    }

    public func question(token: String, of macs: [PairedMac]) -> AgentQuestion? {
        (try? QuestionReader(macs).question(token: token)).map { AgentQuestion($0) }
    }

    public func sign(
        _ answer: QuestionAnswer, to question: AgentQuestion, of mac: PairedMac, isConfirmed: Bool
    ) async throws(MacFailure) -> SentAnswer {
        do {
            let key: SigningKey
            if isConfirmed {
                guard let confirmation = try await self.confirmation() else { throw MacFailure.cannotConfirm }
                key = confirmation
            } else {
                key = try await answerKey()
            }
            let unsigned = try UnsignedAnswer(
                .init(answer), to: question.id, digest: QuestionDigest.of(question.token), macID: mac.id,
                macKey: P256.KeyAgreement.PublicKey(x963Representation: mac.sealingKey), from: mac.deviceID,
                keyID: key.publicKey.thumbprint, at: now())
            return SentAnswer(
                id: unsigned.id, question: question.reference, answer: answer, isConfirmed: isConfirmed,
                sealed: try unsigned.sealed(try await key.sign(unsigned.signingInput)), expiresAt: question.expiresAt)
        } catch let failure as MacFailure {
            throw failure
        } catch {
            throw .keys(error as? KeyFailure ?? .unavailable)
        }
    }
}
