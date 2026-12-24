import CryptoKit
import Foundation
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteProtocol
import Security

// Keys that never reach a keychain, for tests.
public struct MemoryKeys: DeviceKeys {
    private var set: DeviceKeySet
    // What the person does when asked.
    public var confirms: @Sendable () throws -> Void = {}
    public let answer = P256.Signing.PrivateKey()
    public let sealing = P256.KeyAgreement.PrivateKey()
    public let terminal = P256.Signing.PrivateKey()
    public private(set) var confirmation: P256.Signing.PrivateKey?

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

    public func confirmationKey() async throws(KeyFailure) -> SigningKey? {
        confirmation.map { key in
            SigningKey(publicKey: key.publicKey) { [confirms] in
                try confirms()
                return try key.signature(for: $0).rawRepresentation
            }
        }
    }

    public func answerKey() async throws(KeyFailure) -> SigningKey {
        SigningKey(publicKey: answer.publicKey) { [answer] in try answer.signature(for: $0).rawRepresentation }
    }

    public func terminalKey() async throws(KeyFailure) -> TerminalKey { .memory(terminal) }

    public func sealingKey() async throws(KeyFailure) -> any SealingKey { sealing }

    // The same device once a passcode is turned on: the key to confirm with is new.
    public func withNewPasscode() -> MemoryKeys {
        var keys = self
        let key = P256.Signing.PrivateKey()
        keys.confirmation = key
        keys.set.confirmation = key.publicKey
        return keys
    }

    public func forPairing(isFirst: Bool) async throws(KeyFailure) -> DeviceKeySet { set }
}
