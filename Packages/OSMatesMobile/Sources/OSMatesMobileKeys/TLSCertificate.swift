import Foundation
import OSMatesMobileDevice
import OSMatesMobileDomain
import Security
import SwiftASN1
import X509

extension TLSIdentity {
    // The certificate is made anew each time.
    public init(key: SecKey) throws(KeyFailure) {
        guard let der = try? Self.certificate(for: key),
            let certificate = SecCertificateCreateWithData(nil, der as CFData),
            let identity = SecIdentityCreate(nil, certificate, key)
        else { throw .unavailable }
        try self.init(identity)
    }

    private static func certificate(for key: SecKey) throws -> Data {
        let signer = try Certificate.PrivateKey(key)
        // Everyone on the network can read a certificate's name.
        let name = try DistinguishedName { CommonName("OSMates") }
        let certificate = try Certificate(
            version: .v3, serialNumber: Certificate.SerialNumber(), publicKey: signer.publicKey,
            notValidBefore: Date(timeIntervalSinceNow: -86_400),
            notValidAfter: Date(timeIntervalSinceNow: 20 * 365 * 86_400), issuer: name, subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.clientAuth])
            },
            issuerPrivateKey: signer)
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return Data(serializer.serializedBytes)
    }
}
