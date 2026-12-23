import CryptoKit
import Foundation

public enum TokenFailure: Error, Hashable, Sendable {
    case malformed
    case wrongAlgorithm
    case wrongType
    case wrongKey
    case badSignature
    case unopened
}

struct TokenHeader: Codable, Hashable {
    var alg: String
    var kid: String
    var typ: String?
    var cty: String?
    // RFC 7515 section 4.1.11: a reader that doesn't know what this names refuses the token. This one knows none.
    var crit: [String]?

    init(alg: String, kid: String, typ: String? = nil, cty: String? = nil) {
        self.alg = alg
        self.kid = kid
        self.typ = typ
        self.cty = cty
    }

    init(of token: String) throws(TokenFailure) {
        guard let first = token.split(separator: ".", omittingEmptySubsequences: false).first,
            let data = Data(base64URL: String(first)), let header = try? JSONDecoder().decode(Self.self, from: data)
        else { throw .malformed }
        self = header
    }
}

// RFC 7515 in compact form with ES256.
public struct SignedToken: Sendable {
    static let algorithm = "ES256"

    // What the signature is of.
    public let input: Data
    private let text: String

    public init(_ claims: Data, type: String, keyID: String) throws {
        let header = TokenHeader(alg: Self.algorithm, kid: keyID, typ: type)
        text = try TokenJSON.encode(header).base64URL + "." + claims.base64URL
        input = Data(text.utf8)
    }

    // `signature` is the raw 64 bytes.
    public func signed(_ signature: Data) -> String { text + "." + signature.base64URL }

    public static func sign(_ claims: Data, type: String, with key: P256.Signing.PrivateKey) throws -> String {
        let token = try SignedToken(claims, type: type, keyID: key.publicKey.thumbprint)
        return token.signed(try key.signature(for: token.input).rawRepresentation)
    }

    public static func keyID(of token: String) throws(TokenFailure) -> String { try TokenHeader(of: token).kid }

    // The claims, once the signature and the type are right.
    public static func verify(
        _ token: String, type: String, by key: P256.Signing.PublicKey
    ) throws(TokenFailure) -> Data {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let claims = Data(base64URL: String(parts[1])),
            let raw = Data(base64URL: String(parts[2])),
            let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw)
        else { throw .malformed }
        guard key.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)) else { throw .badSignature }
        let header = try TokenHeader(of: token)
        guard header.alg == algorithm, header.crit == nil else { throw .wrongAlgorithm }
        guard header.typ == type else { throw .wrongType }
        return claims
    }
}
