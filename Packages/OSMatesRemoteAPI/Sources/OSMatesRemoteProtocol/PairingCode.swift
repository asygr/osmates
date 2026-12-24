import CryptoKit
import Foundation

// The six digits both screens show before the person allows a device. `deviceSecret` is the nonce the device committed
// to, or the secret of the QR code. The Mac sends its nonce last, so no caller can search for a key that fits.
public enum PairingCode {
    private static let label = Data("osmates-pair-2".utf8)

    public static func commitment(to deviceNonce: Data) -> String { Data(SHA256.hash(data: deviceNonce)).base64URL }

    // The keys are those of the two TLS certificates, as each side saw them in its own handshake.
    public static func digits(macKeyDER: Data, deviceKeyDER: Data, deviceSecret: Data, macNonce: Data) -> String {
        let digest = SHA256.hash(data: label + macKeyDER + deviceKeyDER + deviceSecret + macNonce)
        let value = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        let digits = String(value)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }
}
