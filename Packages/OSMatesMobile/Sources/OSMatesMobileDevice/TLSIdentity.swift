import CryptoKit
import Foundation
import OSMatesMobileDomain
import Security

// The device's TLS key with a self-signed certificate. Only the key counts.
public struct TLSIdentity: Sendable {
    // Immutable, and Security's calls on it may come from any thread.
    public nonisolated(unsafe) let identity: SecIdentity
    public let publicKey: P256.Signing.PublicKey

    public init(_ identity: SecIdentity) throws(KeyFailure) {
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
            let publicKey = Self.publicKey(of: certificate)
        else { throw .unavailable }
        self.identity = identity
        self.publicKey = publicKey
    }

    public static func publicKey(of certificate: SecCertificate) -> P256.Signing.PublicKey? {
        SecCertificateCopyKey(certificate).flatMap { try? P256.Signing.PublicKey(x963Representation: $0.point()) }
    }
}

extension SecKey {
    // Of a public key, in X9.63 form.
    public func point() throws(KeyFailure) -> Data {
        guard let point = SecKeyCopyExternalRepresentation(self, nil) as Data? else { throw .unavailable }
        return point
    }
}
