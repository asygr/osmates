import CryptoKit
import Foundation
import OSMatesMobileDomain
import Security

// This device's SSH key. An SSH library signs with CryptoKit's types alone.
public enum TerminalKey: Sendable {
    case enclave(SecureEnclave.P256.Signing.PrivateKey)
    // For tests and the demo.
    case memory(P256.Signing.PrivateKey)

    private var publicKey: P256.Signing.PublicKey {
        switch self {
        case .enclave(let key): key.publicKey
        case .memory(let key): key.publicKey
        }
    }

    // A line of authorized_keys without a comment (RFC 5656 section 3.1).
    public var publicLine: String {
        let kind = "ecdsa-sha2-nistp256"
        var data = Data()
        for part in [Data(kind.utf8), Data("nistp256".utf8), publicKey.x963Representation] {
            withUnsafeBytes(of: UInt32(part.count).bigEndian) { data.append(contentsOf: $0) }
            data += part
        }
        return "\(kind) \(data.base64EncodedString())"
    }
}

#if !os(macOS)
    // The keychain holds the enclave's own wrapped form of the key, which opens on this device only, while it is
    // unlocked.
    public enum TerminalKeyItem {
        private static var query: [CFString: Any] {
            [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.osmates.device", kSecAttrAccount: "terminal"]
        }

        public static func key() throws(KeyFailure) -> TerminalKey {
            var found: CFTypeRef?
            let query = query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
            switch SecItemCopyMatching(query as CFDictionary, &found) {
            case errSecSuccess:
                guard let data = found as? Data,
                    let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: data)
                else { throw .unavailable }
                return .enclave(key)
            case errSecItemNotFound: return try make()
            case errSecInteractionNotAllowed: throw .locked
            default: throw .unavailable
            }
        }

        private static func make() throws(KeyFailure) -> TerminalKey {
            guard SecureEnclave.isAvailable,
                let access = SecAccessControlCreateWithFlags(
                    nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil),
                let key = try? SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
            else { throw .unavailable }
            let item = query.merging([
                kSecValueData: key.dataRepresentation,
                kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]) { $1 }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw .unavailable }
            return .enclave(key)
        }
    }
#endif
