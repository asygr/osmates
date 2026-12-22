import CryptoKit
import Foundation
import OSMatesMobileDomain
import Security
import SwiftASN1
import X509

// The device's TLS key with a self-signed certificate. Only the key counts, so the certificate is made anew each time.
public struct TLSIdentity: Sendable {
    // Immutable, and Security's calls on it may come from any thread.
    public nonisolated(unsafe) let identity: SecIdentity
    public let publicKey: P256.Signing.PublicKey

    public init(key: SecKey) throws(KeyFailure) {
        do {
            let der = try Self.certificate(for: key)
            guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
                let identity = SecIdentityCreate(nil, certificate, key),
                let publicKey = Self.publicKey(of: certificate)
            else { throw KeyFailure.unavailable }
            self.identity = identity
            self.publicKey = publicKey
        } catch {
            throw .unavailable
        }
    }

    public static func publicKey(of certificate: SecCertificate) -> P256.Signing.PublicKey? {
        SecCertificateCopyKey(certificate).flatMap { try? P256.Signing.PublicKey(x963Representation: $0.point()) }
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

extension SecKey {
    // Of a public key, in X9.63 form.
    func point() throws(KeyFailure) -> Data {
        guard let point = SecKeyCopyExternalRepresentation(self, nil) as Data? else { throw .unavailable }
        return point
    }
}
