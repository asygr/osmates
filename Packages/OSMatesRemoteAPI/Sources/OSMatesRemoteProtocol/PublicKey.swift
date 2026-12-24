import CryptoKit
import Foundation
import OSMatesRemoteAPI

extension Components.Schemas.PublicKey {
    public init(_ key: P256.Signing.PublicKey) { self.init(rawRepresentation: key.rawRepresentation) }
    public init(_ key: P256.KeyAgreement.PublicKey) { self.init(rawRepresentation: key.rawRepresentation) }

    private init(rawRepresentation raw: Data) {
        self.init(kty: .ec, crv: .p256, x: raw.prefix(32).base64URL, y: raw.suffix(32).base64URL)
    }

    // Both nil for a point that isn't on the curve.
    public var signingKey: P256.Signing.PublicKey? { point.flatMap { try? .init(x963Representation: $0) } }
    public var agreementKey: P256.KeyAgreement.PublicKey? { point.flatMap { try? .init(x963Representation: $0) } }

    // Each coordinate in full, as RFC 7518 section 6.2.1.2 has it, or one key would have several forms. CryptoKit checks
    // the curve in this form and not in the raw one.
    private var point: Data? {
        guard let x = Data(base64URL: x), let y = Data(base64URL: y), x.count == 32, y.count == 32 else { return nil }
        return [4] + x + y
    }
}
