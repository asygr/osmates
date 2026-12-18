import CryptoKit
import Foundation

// 256 random bits that no Mac keeps. HKDF-SHA256 gives two seeds of them, and DeriveKeyPair an HPKE recipient key of one
// and a signing key of the other, whose public halves are the recovery recipient (ADR-0260 point 15).
public struct RecoveryKey: Sendable {
    public static let size = 32
    static let agreementInfo = Data("OSMates recovery key agreement".utf8)
    static let signingInfo = Data("OSMates recovery key signing".utf8)

    public let agreementKey: P256.KeyAgreement.PrivateKey
    public let signingKey: P256.Signing.PrivateKey

    // nil unless `secret` is 256 bits.
    public init?(_ secret: Data) {
        guard secret.count == Self.size else { return nil }
        let key = SymmetricKey(data: secret)
        func seed(_ info: Data) -> Data {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: info, outputByteCount: DHKEMP256.secretSize)
                .withUnsafeBytes { Data($0) }
        }
        guard let agreementKey = try? P256.KeyAgreement.PrivateKey(derivedFrom: seed(Self.agreementInfo)),
            let signingKey = try? P256.Signing.PrivateKey(derivedFrom: seed(Self.signingInfo))
        else { return nil }
        self.agreementKey = agreementKey
        self.signingKey = signingKey
    }
}

extension RecoveryKey {
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    static let checksumSize = 3

    public static func makeSecret() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    // As the person writes it down: the 256 bits and the first 24 of their SHA-256 in RFC 4648's base32, 56 characters
    // in groups of four.
    public static func text(of secret: Data) -> String {
        let bytes = [UInt8](secret) + SHA256.hash(data: secret).prefix(checksumSize)
        var characters: [Character] = []
        var buffer = 0
        var bits = 0
        for byte in bytes {
            buffer = buffer << 8 | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                characters.append(alphabet[(buffer >> bits) & 31])
            }
        }
        return stride(from: 0, to: characters.count, by: 4).map {
            String(characters[$0..<min($0 + 4, characters.count)])
        }
        .joined(separator: "-")
    }

    // Any case, with or without its hyphens and spaces; nil for a text that isn't one, a mistyped character included.
    public static func secret(fromText text: String) -> Data? {
        let characters = text.uppercased().filter { $0 != "-" && !$0.isWhitespace }
        guard characters.count == (size + checksumSize) * 8 / 5 else { return nil }
        var bytes: [UInt8] = []
        var buffer = 0
        var bits = 0
        for character in characters {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5 | value) & 0xFFFF
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> bits) & 0xFF))
            }
        }
        let secret = Data(bytes.prefix(size))
        guard bytes.count == size + checksumSize,
            Data(SHA256.hash(data: secret).prefix(checksumSize)) == Data(bytes.suffix(checksumSize))
        else { return nil }
        return secret
    }
}
