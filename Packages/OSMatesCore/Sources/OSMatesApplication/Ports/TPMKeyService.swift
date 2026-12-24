import Foundation
import OSMatesDomain

// The person's: an agent's session, a paired device and a worker never reach it (ADR-0260 points 15, 16 and 24).
public protocol TPMKeyService: Sendable {
    // A stopped machine's TPM let start on this Mac, with the recovery key's 32 bytes or with a new TPM.
    func authorizeTPM(of machine: String, with authorization: TPMAuthorization, recoveryKey: Data?) async throws
    // This Mac's own recovery key, of which osmatesd keeps only the public halves.
    func createRecoveryKey(_ recipient: RecoveryRecipient) async throws -> RecoveryKeyResealing
    func dismissRecoveryKeyOffer() async throws
}
