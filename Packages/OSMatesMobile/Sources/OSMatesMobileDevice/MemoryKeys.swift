import CryptoKit
import Foundation
import OSMatesMobileDomain
import Security

// Keys that never reach a keychain, for tests.
public struct MemoryKeys: DeviceKeys {
    private let set: DeviceKeySet
    public let answer = P256.Signing.PrivateKey()
    public let sealing = P256.KeyAgreement.PrivateKey()
    public let confirmation: P256.Signing.PrivateKey?

    public init(hasPasscode: Bool = true) throws {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [kSecAttrIsPermanent: false] as [CFString: Any],
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw KeyFailure.unavailable }
        confirmation = hasPasscode ? P256.Signing.PrivateKey() : nil
        set = DeviceKeySet(
            tls: try TLSIdentity(key: key), answer: answer.publicKey, sealing: sealing.publicKey,
            confirmation: confirmation?.publicKey)
    }

    public func tls() async throws(KeyFailure) -> TLSIdentity { set.tls }

    public func confirmationKey() async throws(KeyFailure) -> ConfirmationKey? {
        confirmation.map { key in
            ConfirmationKey(publicKey: key.publicKey) { try key.signature(for: $0).rawRepresentation }
        }
    }

    public func forPairing(isFirst: Bool) async throws(KeyFailure) -> DeviceKeySet { set }
}
