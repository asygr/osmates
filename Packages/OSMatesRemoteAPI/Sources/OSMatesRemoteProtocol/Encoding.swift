import CryptoKit
import Foundation

extension Data {
    public var base64URL: String {
        base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    // Only the one text `base64URL` gives, so without padding and with the last character's spare bits at zero.
    public init?(base64URL text: String) {
        let standard = text.replacing("-", with: "+").replacing("_", with: "/")
        self.init(base64Encoded: standard + String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4))
        guard base64URL == text else { return nil }
    }
}

extension P256.Signing.PublicKey {
    // RFC 7638.
    public var thumbprint: String {
        let (x, y) = (rawRepresentation.prefix(32).base64URL, rawRepresentation.suffix(32).base64URL)
        return Data(SHA256.hash(data: Data(#"{"crv":"P-256","kty":"EC","x":"\#(x)","y":"\#(y)"}"#.utf8))).base64URL
    }
}
