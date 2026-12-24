import CryptoKit
import Foundation
import LocalAuthentication
import OSMatesApplication
import OSMatesDomain
import Security

// Keys of this Mac's Secure Enclave without a keychain item (ADR-0279). The app signs with them, and osmatesd makes them.
public struct EnclaveMacDeviceKeys: MacDeviceKeyMaker {
    public init() {}

    public func makeAnswerKey() throws -> MacDeviceKeys.Key {
        guard SecureEnclave.isAvailable else { throw EnclaveKeyError.unavailable }
        return MacDeviceKeys.Key(try SecureEnclave.P256.Signing.PrivateKey())
    }

    public func makeConfirmationKey() throws -> MacDeviceKeys.Key? {
        guard SecureEnclave.isAvailable, LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil),
            let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil)
        else { return nil }
        return MacDeviceKeys.Key(try SecureEnclave.P256.Signing.PrivateKey(accessControl: access))
    }
}

extension MacDeviceKeys.Key {
    fileprivate init(_ key: SecureEnclave.P256.Signing.PrivateKey) {
        self.init(wrapped: key.dataRepresentation, publicKey: key.publicKey.x963Representation)
    }
}
