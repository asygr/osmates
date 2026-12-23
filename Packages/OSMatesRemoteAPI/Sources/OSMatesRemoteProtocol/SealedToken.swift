import CryptoKit
import Foundation

// A key that opens what was sealed to it, in the Secure Enclave or in memory.
public protocol SealingKey: HPKEDiffieHellmanPrivateKey, Sendable where PublicKey == P256.KeyAgreement.PublicKey {}

extension P256.KeyAgreement.PrivateKey: SealingKey {}
extension SecureEnclave.P256.KeyAgreement.PrivateKey: SealingKey {}

extension P256.KeyAgreement.PublicKey {
    // RFC 7638 has no word for what a key does, so this is made like a signing key's.
    public var thumbprint: String {
        // Both types hold a point of the same curve.
        (try? P256.Signing.PublicKey(x963Representation: x963Representation).thumbprint) ?? ""
    }
}

// JWE in compact form with HPKE Integrated Encryption, draft-ietf-jose-hpke-encrypt. HPKE-7 is CryptoKit's
// P256_SHA256_AES_GCM_256 in base mode with an empty info.
public enum SealedToken {
    static let algorithm = "HPKE-7"
    private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

    public static func seal(_ token: String, to key: P256.KeyAgreement.PublicKey) throws -> String {
        let header = TokenHeader(alg: algorithm, kid: key.thumbprint, cty: "JWT")
        let protected = try TokenJSON.encode(header).base64URL
        var sender = try HPKE.Sender(recipientKey: key, ciphersuite: suite, info: Data())
        let ciphertext = try sender.seal(Data(token.utf8), authenticating: Data(protected.utf8))
        return "\(protected).\(sender.encapsulatedKey.base64URL)..\(ciphertext.base64URL)."
    }

    public static func open(_ sealed: String, with key: some SealingKey) throws(TokenFailure) -> String {
        let parts = sealed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[2].isEmpty, parts[4].isEmpty,
            let encapsulated = Data(base64URL: String(parts[1])), let ciphertext = Data(base64URL: String(parts[3]))
        else { throw .malformed }
        let header = try TokenHeader(of: sealed)
        guard header.alg == algorithm, header.crit == nil else { throw .wrongAlgorithm }
        guard header.kid == key.publicKey.thumbprint else { throw .wrongKey }
        do {
            var recipient = try HPKE.Recipient(
                privateKey: key, ciphersuite: suite, info: Data(), encapsulatedKey: encapsulated)
            return String(decoding: try recipient.open(ciphertext, authenticating: Data(parts[0].utf8)), as: UTF8.self)
        } catch {
            throw .unopened
        }
    }
}

// What a record in iCloud holds: a JSON array with one sealed token for each reader.
public struct SealedEnvelope: Hashable, Sendable {
    public var tokens: [String]

    public init(tokens: [String]) { self.tokens = tokens }

    public init(data: Data) throws(TokenFailure) { tokens = try TokenJSON.decode([String].self, from: data) }

    public func data() throws -> Data { try TokenJSON.encode(tokens) }

    // Nil when none is for this key.
    public func open(with key: some SealingKey) throws(TokenFailure) -> String? {
        let own = key.publicKey.thumbprint
        guard let sealed = tokens.first(where: { (try? TokenHeader(of: $0))?.kid == own }) else { return nil }
        return try SealedToken.open(sealed, with: key)
    }
}
