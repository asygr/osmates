import CryptoKit
import Foundation
import OSMatesMobileDomain
import OSMatesRemoteProtocol
import Security

#if !os(macOS)
    // The one key the notification extension can use. HPKE takes CryptoKit's keys alone, so the keychain holds the
    // enclave's own wrapped form of it, which opens on this device only.
    public struct SealingKeyItem: Sendable {
        private let group: String?

        // `group` is an app group, whose name works as a keychain access group too.
        public init(group: String?) {
            self.group = group
        }

        private var query: [CFString: Any] {
            var query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword, kSecAttrService: "com.osmates.device", kSecAttrAccount: "sealing",
            ]
            if let group { query[kSecAttrAccessGroup] = group }
            return query
        }

        public func key() throws(KeyFailure) -> any SealingKey {
            var found: CFTypeRef?
            let query = query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
            switch SecItemCopyMatching(query as CFDictionary, &found) {
            case errSecSuccess:
                guard let data = found as? Data,
                    let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data)
                else { throw .unavailable }
                return key
            case errSecItemNotFound: throw .lost
            case errSecInteractionNotAllowed: throw .locked
            default: throw .unavailable
            }
        }

        public func make() throws(KeyFailure) -> any SealingKey {
            guard SecureEnclave.isAvailable,
                let access = SecAccessControlCreateWithFlags(
                    nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil),
                let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            else { throw .unavailable }
            let item = query.merging([
                kSecValueData: key.dataRepresentation,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]) { $1 }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw .unavailable }
            return key
        }
    }
#endif
