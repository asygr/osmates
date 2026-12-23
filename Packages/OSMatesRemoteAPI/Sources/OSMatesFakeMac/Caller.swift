import CryptoKit
import OSMatesRemoteAPI

// Who the TLS handshake or the cookie named. A key the Mac doesn't know is `.anyone`, and nil a browser without a
// session.
public struct Caller: Sendable {
    public var id: String
    public var kind: OperationRule.Caller
    // Of the certificate, for pairing.
    public var tlsKey: P256.Signing.PublicKey?
    public var confirmationKey: P256.Signing.PublicKey?
    public var answerKey: P256.Signing.PublicKey?

    @TaskLocal static var current: Caller?

    public init(
        id: String, kind: OperationRule.Caller, tlsKey: P256.Signing.PublicKey? = nil,
        confirmationKey: P256.Signing.PublicKey? = nil, answerKey: P256.Signing.PublicKey? = nil
    ) {
        self.id = id
        self.kind = kind
        self.tlsKey = tlsKey
        self.confirmationKey = confirmationKey
        self.answerKey = answerKey
    }
}
