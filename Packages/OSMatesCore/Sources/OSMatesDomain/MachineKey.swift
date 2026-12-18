import CryptoKit
import Foundation

// A machine's key, 256 random bits, and the key HKDF-SHA256 derives from it with its own `info` to seal the TPM's state
// at rest (ADR-0260 points 14 and 16).
public struct MachineKey: Sendable {
    public static let size = 32

    public let tpmKey: SymmetricKey

    // nil unless `key` is 256 bits.
    public init?(_ key: Data) {
        guard key.count == Self.size else { return nil }
        tpmKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key), info: Data("OSMates tpmKey".utf8), outputByteCount: 32)
    }

    public static func make() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}
