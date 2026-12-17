import CryptoKit
import Foundation

// RFC 9180's DeriveKeyPair for DHKEM(P-256, HKDF-SHA256), section 7.1.3, which CryptoKit doesn't offer: the first
// candidate that HKDF draws from `ikm` and that is a scalar from 1 to the group's order. The recovery key's two P-256
// keys come from it (ADR-0260 points 14 and 15).
public enum DHKEMP256 {
    public static let secretSize = 32

    public enum Problem: Error, Hashable, Sendable {
        // Section 7.1.3 asks for at least Nsk bytes of input keying material.
        case shortInput
        // DeriveKeyPairError: 256 candidates out of range, each with a chance of about 2^-32.
        case noScalar
    }

    // "KEM" and the KEM's identifier, 0x0010 (section 4.1).
    static let suiteID = Data("KEM".utf8) + [0x00, 0x10]
    static let order: [UInt8] = [
        0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        0xBC, 0xE6, 0xFA, 0xAD, 0xA7, 0x17, 0x9E, 0x84, 0xF3, 0xB9, 0xCA, 0xC2, 0xFC, 0x63, 0x25, 0x51,
    ]

    // The private key's scalar, big-endian. P-256's bitmask is 0xFF, which leaves each candidate as it is.
    public static func privateKey(from ikm: Data) throws(Problem) -> Data {
        guard ikm.count >= secretSize else { throw .shortInput }
        let prk = HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: labeled("dkp_prk") + ikm), salt: Data())
        for counter in 0...255 {
            let info = Data([0, UInt8(secretSize)]) + labeled("candidate") + [UInt8(counter)]
            let candidate = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: info, outputByteCount: secretSize)
                .withUnsafeBytes { Array($0) }
            if candidate.contains(where: { $0 != 0 }), candidate.lexicographicallyPrecedes(order) {
                return Data(candidate)
            }
        }
        throw .noScalar
    }

    private static func labeled(_ label: String) -> Data {
        Data("HPKE-v1".utf8) + suiteID + Data(label.utf8)
    }
}

extension P256.KeyAgreement.PrivateKey {
    public init(derivedFrom ikm: Data) throws {
        try self.init(rawRepresentation: DHKEMP256.privateKey(from: ikm))
    }
}

extension P256.Signing.PrivateKey {
    public init(derivedFrom ikm: Data) throws {
        try self.init(rawRepresentation: DHKEMP256.privateKey(from: ikm))
    }
}
