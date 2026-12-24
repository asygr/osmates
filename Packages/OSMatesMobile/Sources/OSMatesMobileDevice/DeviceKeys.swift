import CryptoKit
import Foundation
import OSMatesMobileDomain
import OSMatesRemoteProtocol

// The keys this device shows a Mac. The private halves stay where they were made.
public struct DeviceKeySet: Sendable {
    public var tls: TLSIdentity
    public var answer: P256.Signing.PublicKey
    // A Mac has none: it is asked over the connection alone.
    public var sealing: P256.KeyAgreement.PublicKey?
    // Nil without a passcode.
    public var confirmation: P256.Signing.PublicKey?

    public init(
        tls: TLSIdentity, answer: P256.Signing.PublicKey, sealing: P256.KeyAgreement.PublicKey?,
        confirmation: P256.Signing.PublicKey?
    ) {
        self.tls = tls
        self.answer = answer
        self.sealing = sealing
        self.confirmation = confirmation
    }
}

extension WatchIntroduction {
    public init(name: String, model: String?, keys: DeviceKeySet) throws(KeyFailure) {
        guard let sealing = keys.sealing else { throw .unavailable }
        self.init(
            id: keys.tls.publicKey.thumbprint, name: name, model: model,
            tlsKey: keys.tls.publicKey.x963Representation, answerKey: keys.answer.x963Representation,
            sealingKey: sealing.x963Representation)
    }
}

public struct SigningKey: Sendable {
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
    // Signs only after Face ID, Touch ID or the passcode, with the words of `Confirming`. Nil when there is none, as
    // after the passcode was turned off.
    func confirmationKey() async throws(KeyFailure) -> SigningKey?
    // Signs Don't Allow and an Allow that needs no proof, in the background too.
    func answerKey() async throws(KeyFailure) -> SigningKey
    // Opens what a Mac left in iCloud.
    func sealingKey() async throws(KeyFailure) -> any SealingKey
    // For SSH to a machine, in this device's Secure Enclave. It is made when it is first needed.
    func terminalKey() async throws(KeyFailure) -> TerminalKey
    // Makes what is missing for the first Mac. Later only the confirmation key, which iOS deletes with the passcode.
    func forPairing(isFirst: Bool) async throws(KeyFailure) -> DeviceKeySet
}
