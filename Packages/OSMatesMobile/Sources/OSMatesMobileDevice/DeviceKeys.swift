import CryptoKit
import Foundation
import OSMatesMobileDomain

// The keys this device shows a Mac. The private halves stay where they were made.
public struct DeviceKeySet: Sendable {
    public var tls: TLSIdentity
    public var answer: P256.Signing.PublicKey
    public var sealing: P256.KeyAgreement.PublicKey
    // Nil without a passcode.
    public var confirmation: P256.Signing.PublicKey?

    public init(
        tls: TLSIdentity, answer: P256.Signing.PublicKey, sealing: P256.KeyAgreement.PublicKey,
        confirmation: P256.Signing.PublicKey?
    ) {
        self.tls = tls
        self.answer = answer
        self.sealing = sealing
        self.confirmation = confirmation
    }
}

// Signs only after Face ID, Touch ID or the passcode, with the words of `Confirming`.
public struct ConfirmationKey: Sendable {
    public var publicKey: P256.Signing.PublicKey
    // Gives the raw 64 bytes.
    public var sign: @Sendable (Data) async throws -> Data

    public init(publicKey: P256.Signing.PublicKey, sign: @escaping @Sendable (Data) async throws -> Data) {
        self.publicKey = publicKey
        self.sign = sign
    }
}

public protocol DeviceKeys: Sendable {
    // For a connection to a paired Mac. It never makes a key: a missing one is `.lost`.
    func tls() async throws(KeyFailure) -> TLSIdentity
    // Nil when there is none, as after the passcode was turned off.
    func confirmationKey() async throws(KeyFailure) -> ConfirmationKey?
    // Makes what is missing for the first Mac. Later only the confirmation key, which iOS deletes with the passcode.
    func forPairing(isFirst: Bool) async throws(KeyFailure) -> DeviceKeySet
}
