import CryptoKit
import Foundation
import Network
import Security
import Testing
import X509

@testable import OSMatesRemote

extension DeviceIdentity {
    // No keychain holds it.
    static func inMemory(notValidAfter: Date = .now.addingTimeInterval(86400)) throws -> DeviceIdentity {
        let key = P256.Signing.PrivateKey()
        let certificate = try DeviceKeychainTests.certificate(
            subject: KeychainIdentities.label, key: Certificate.PrivateKey(key), notValidAfter: notValidAfter)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        let secret = try #require(
            SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, nil))
        return DeviceIdentity(
            identity: try #require(SecIdentityCreate(nil, certificate, secret)),
            spki: try #require(DeviceKey.spki(of: certificate)))
    }
}

extension DeviceTLS {
    // Pins nothing: these tests are about what the listener takes.
    static func client(_ identity: DeviceIdentity) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let security = options.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv13)
        if let local = sec_identity_create(identity.identity) {
            sec_protocol_options_set_local_identity(security, local)
        }
        sec_protocol_options_set_verify_block(security, { _, _, complete in complete(true) }, queue)
        return options
    }
}
