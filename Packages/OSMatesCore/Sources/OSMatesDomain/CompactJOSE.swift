import CryptoKit
import Foundation

// The one-line tokens of docs/remote-protocol.md section 9: RFC 7515 with ES256, and RFC 7516 with HPKE Integrated
// Encryption (draft-ietf-jose-hpke-encrypt-22).
struct CompactHeader: Codable, Hashable, Sendable {
    var alg: String
    var kid: String
    var typ: String?
    var cty: String?
    // RFC 7515 section 4.1.11 and RFC 7516 section 4.1.3: named here, they have to be understood, and none is.
    var crit: [String]?
    var zip: String?

    init(alg: String, kid: String, typ: String? = nil, cty: String? = nil) {
        self.alg = alg
        self.kid = kid
        self.typ = typ
        self.cty = cty
    }

    init(encoded part: Substring) throws(JOSE.Problem) {
        self = try JOSE.decode(Self.self, from: JOSE.bytes(String(part), "the header"), "the header")
        guard crit == nil else { throw .unsupported("crit") }
        guard zip == nil else { throw .unsupported("zip") }
    }

    func encoded() throws -> String { Base64URL.encode(try JOSE.encode(self)) }
}

public enum CompactJWS {
    public static func sign(_ payload: Data, type: String, with key: some JOSESigningKey) throws -> String {
        let header = CompactHeader(alg: JOSE.es256, kid: JWK(key.publicKey).thumbprint, typ: type)
        let input = try header.encoded() + "." + Base64URL.encode(payload)
        return try input + "." + Base64URL.encode(key.signature(for: Data(input.utf8)).rawRepresentation)
    }

    // The thumbprint of the key it says signed it.
    public static func keyID(of token: String) throws(JOSE.Problem) -> String {
        try CompactHeader(encoded: parts(of: token)[0]).kid
    }

    public static func verify(_ token: String, type: String, by key: P256.Signing.PublicKey) throws(JOSE.Problem)
        -> Data
    {
        let parts = try parts(of: token)
        let header = try CompactHeader(encoded: parts[0])
        guard header.alg == JOSE.es256 else { throw .unsupported(header.alg) }
        guard header.typ == type else { throw .mismatched("typ") }
        let payload = try JOSE.bytes(String(parts[1]), "the payload")
        guard
            let signature = try? P256.Signing.ECDSASignature(
                rawRepresentation: JOSE.bytes(String(parts[2]), "the signature")),
            key.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8))
        else { throw .badSignature }
        return payload
    }

    private static func parts(of token: String) throws(JOSE.Problem) -> [Substring] {
        let parts = token.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw .malformed("a JWS has three parts") }
        return parts
    }
}

public enum CompactJWE {
    static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

    public static func seal(_ token: String, to key: P256.KeyAgreement.PublicKey) throws -> String {
        let header = try CompactHeader(alg: JOSE.hpke7, kid: JWK(key).thumbprint, cty: "JWT").encoded()
        var sender = try HPKE.Sender(recipientKey: key, ciphersuite: suite, info: Data())
        let ciphertext = try sender.seal(Data(token.utf8), authenticating: Data(header.utf8))
        return "\(header).\(Base64URL.encode(sender.encapsulatedKey))..\(Base64URL.encode(ciphertext))."
    }

    // The thumbprint of the key it says it is for.
    public static func keyID(of token: String) throws(JOSE.Problem) -> String {
        try CompactHeader(encoded: parts(of: token)[0]).kid
    }

    public static func open(_ token: String, with key: some JOSEAgreementKey) throws(JOSE.Problem) -> String {
        let parts = try parts(of: token)
        let header = try CompactHeader(encoded: parts[0])
        guard header.alg == JOSE.hpke7 else { throw .unsupported(header.alg) }
        guard header.kid == JWK(key.publicKey).thumbprint else { throw .notARecipient }
        // Integrated Encryption has neither an initialization vector nor a tag of its own.
        guard parts[2].isEmpty, parts[4].isEmpty else { throw .malformed("a part that has to be empty") }
        let encapsulated = try JOSE.bytes(String(parts[1]), "the encapsulated key")
        let ciphertext = try JOSE.bytes(String(parts[3]), "the ciphertext")
        do {
            var recipient = try HPKE.Recipient(
                privateKey: key, ciphersuite: suite, info: Data(), encapsulatedKey: encapsulated)
            let opened = try recipient.open(ciphertext, authenticating: Data(parts[0].utf8))
            guard let text = String(data: opened, encoding: .utf8) else { throw JOSE.Problem.undecryptable }
            return text
        } catch {
            throw .undecryptable
        }
    }

    private static func parts(of token: String) throws(JOSE.Problem) -> [Substring] {
        let parts = token.split(separator: ".", maxSplits: 5, omittingEmptySubsequences: false)
        guard parts.count == 5 else { throw .malformed("a JWE has five parts") }
        return parts
    }
}
