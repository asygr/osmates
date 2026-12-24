import CryptoKit
import Foundation
import OSMatesDomain
import Security

// A signing and an agreement key as a keychain item holds them: Secure Enclave keys wrapped for this Mac where osmatesd
// has its access group, and software keys where it has none (ADR-0260 point 15).
struct KeychainKeyPair {
    var agreementKey: Data
    var signingKey: Data

    static func make(inSecureEnclave: Bool) throws -> KeychainKeyPair {
        guard inSecureEnclave else {
            return KeychainKeyPair(
                agreementKey: P256.KeyAgreement.PrivateKey().rawRepresentation,
                signingKey: P256.Signing.PrivateKey().rawRepresentation)
        }
        var error: Unmanaged<CFError>?
        guard
            let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error)
        else { throw error.map { $0.takeRetainedValue() as Error } ?? KeychainError(status: errSecParam, message: "") }
        return KeychainKeyPair(
            agreementKey: try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access).dataRepresentation,
            signingKey: try SecureEnclave.P256.Signing.PrivateKey(accessControl: access).dataRepresentation)
    }

    func agreement(inSecureEnclave: Bool) throws -> any JOSEAgreementKey {
        inSecureEnclave
            ? try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: agreementKey)
            : try P256.KeyAgreement.PrivateKey(rawRepresentation: agreementKey)
    }

    func signing(inSecureEnclave: Bool) throws -> any JOSESigningKey {
        inSecureEnclave
            ? try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: signingKey)
            : try P256.Signing.PrivateKey(rawRepresentation: signingKey)
    }
}
