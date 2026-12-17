import CryptoKit
import Foundation

// A JWS in the Flattened JSON Serialization, ES256 alone, its signature r || s (RFC 7515 sections 5 and 7.2.2, RFC 7518
// section 3.4). A key protector is one (ADR-0260 point 14).
public struct JWS: Hashable, Sendable {
    struct Serialized: Codable, Hashable, Sendable {
        var protected: String
        var header: JOSEHeader?
        var payload: String
        var signature: String
    }

    let serialized: Serialized
    public let protectedHeader: JOSEHeader
    // The protected header and the unprotected one; `alg` is the protected header's.
    public let header: JOSEHeader

    public static func sign(_ payload: Data, header: JOSEHeader, with key: some JOSESigningKey) throws -> JWS {
        var header = header
        header.alg = JOSE.es256
        let protected = Base64URL.encode(try JOSE.encode(header))
        let encodedPayload = Base64URL.encode(payload)
        let signature = try key.signature(for: Data((protected + "." + encodedPayload).utf8))
        return JWS(
            serialized: Serialized(
                protected: protected, payload: encodedPayload,
                signature: Base64URL.encode(signature.rawRepresentation)),
            header: header)
    }

    private init(serialized: Serialized, header: JOSEHeader) {
        self.serialized = serialized
        protectedHeader = header
        self.header = header
    }

    public init(json: Data) throws(JOSE.Problem) {
        serialized = try JOSE.decode(Serialized.self, from: json, "the JWS")
        let protected = try JOSE.decode(
            JOSEHeader.self, from: JOSE.bytes(serialized.protected, "protected"), "the JWS's protected header")
        guard protected.alg == JOSE.es256 else { throw .unsupported(protected.alg ?? "no alg") }
        protectedHeader = protected
        header = try JOSEHeader.union([protected, serialized.header])
    }

    public func encoded() throws -> Data {
        try JOSE.encode(serialized)
    }

    // The payload, once the signature verifies with `key`.
    public func payload(verifiedWith key: P256.Signing.PublicKey) throws(JOSE.Problem) -> Data {
        let signature = try JOSE.bytes(serialized.signature, "signature")
        guard let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: signature), signature.count == 64,
            key.isValidSignature(parsed, for: Data((serialized.protected + "." + serialized.payload).utf8))
        else { throw .badSignature }
        return try JOSE.bytes(serialized.payload, "payload")
    }
}
