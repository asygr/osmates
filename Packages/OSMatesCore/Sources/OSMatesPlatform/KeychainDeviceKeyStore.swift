import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import Security

// This Mac's device keys and its recovery recipient as generic password items, each named by the HostIdentity ID, so a
// keychain brought from another Mac holds none of this Mac's (ADR-0260 point 15). With osmatesd's access group they are
// Secure Enclave keys in the data protection keychain, available after the first unlock and on this Mac alone; without
// it, software keys in the login keychain, whose access list names osmatesd as the program that added them. An item is
// found by its attributes, read and changed by reference, and never deleted.
public struct KeychainDeviceKeyStore: DeviceKeyStore {
    static let service = "com.osmates.OSMates.device-keys"

    struct StoredKeys: Codable {
        var deviceID: Data
        var agreementKey: Data
        var signingKey: Data
    }

    private let host: any HostIdentity
    private let accessGroup: String?

    public init(host: any HostIdentity, accessGroup: String?) {
        self.host = host
        self.accessGroup = accessGroup
    }

    // osmatesd's group as its signature claims it, which only a provisioning profile allows; nil without one.
    public static func ownAccessGroup() -> String? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil)
        return (groups as? [String])?.first
    }

    public func deviceKeys() throws -> DeviceKeys {
        let account = try host.machineID + " keys"
        if let data = try read(account) {
            return try keys(from: JSONDecoder().decode(StoredKeys.self, from: data))
        }
        let made = try make()
        switch try add(JSONEncoder().encode(made), account: account) {
        case .added:
            return try keys(from: made)
        case .duplicate:
            guard let data = try read(account) else { throw KeychainError(status: errSecItemNotFound, message: "") }
            return try keys(from: JSONDecoder().decode(StoredKeys.self, from: data))
        }
    }

    public func recoveryRecipient() throws -> RecoveryRecipient? {
        try read(host.machineID + " recovery").map { try JSONDecoder().decode(RecoveryRecipient.self, from: $0) }
    }

    public func setRecoveryRecipient(_ recipient: RecoveryRecipient) throws {
        let account = try host.machineID + " recovery"
        let data = try JSONEncoder().encode(recipient)
        if try reference(account) == nil, try add(data, account: account) == .added { return }
        guard let item = try reference(account) else { throw KeychainError(status: errSecItemNotFound, message: "") }
        try check(SecItemUpdate(byReference(item) as CFDictionary, [kSecValueData: data] as CFDictionary))
    }

    private func make() throws -> StoredKeys {
        guard accessGroup != nil else {
            return StoredKeys(
                deviceID: DeviceKeys.makeDeviceID(), agreementKey: P256.KeyAgreement.PrivateKey().rawRepresentation,
                signingKey: P256.Signing.PrivateKey().rawRepresentation)
        }
        var error: Unmanaged<CFError>?
        guard
            let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error)
        else { throw error.map { $0.takeRetainedValue() as Error } ?? KeychainError(status: errSecParam, message: "") }
        return StoredKeys(
            deviceID: DeviceKeys.makeDeviceID(),
            agreementKey: try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access).dataRepresentation,
            signingKey: try SecureEnclave.P256.Signing.PrivateKey(accessControl: access).dataRepresentation)
    }

    private func keys(from stored: StoredKeys) throws -> DeviceKeys {
        guard stored.deviceID.count == DeviceKeys.deviceIDSize else {
            throw KeychainError(status: errSecDecode, message: "the device ID is not 16 bytes")
        }
        guard accessGroup != nil else {
            return DeviceKeys(
                deviceID: stored.deviceID, kind: .software,
                agreementKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: stored.agreementKey),
                signingKey: try P256.Signing.PrivateKey(rawRepresentation: stored.signingKey))
        }
        return DeviceKeys(
            deviceID: stored.deviceID, kind: .secureEnclave,
            agreementKey: try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: stored.agreementKey),
            signingKey: try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: stored.signingKey))
    }

    private enum Added { case added, duplicate }

    private func add(_ data: Data, account: String) throws -> Added {
        var item = keychain()
        item[kSecAttrAccount] = account
        item[kSecValueData] = data
        if accessGroup != nil {
            item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecAttrSynchronizable] = false
        }
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem { return .duplicate }
        try check(status)
        return .added
    }

    private func read(_ account: String) throws -> Data? {
        guard let item = try reference(account) else { return nil }
        var query = byReference(item)
        query[kSecReturnData] = true
        query[kSecReturnAttributes] = true
        var answer: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &answer)
        guard status != errSecItemNotFound else { return nil }
        try check(status)
        let found = answer as? [CFString: Any] ?? [:]
        guard found[kSecAttrService] as? String == Self.service, found[kSecAttrAccount] as? String == account else {
            return nil
        }
        return found[kSecValueData] as? Data
    }

    // The persistent reference of the one item with this service and account.
    private func reference(_ account: String) throws -> Data? {
        var query = keychain()
        query[kSecAttrAccount] = account
        query[kSecReturnPersistentRef] = true
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitAll
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return (found as? [[CFString: Any]] ?? []).first { item in
            item[kSecAttrService] as? String == Self.service && item[kSecAttrAccount] as? String == account
        }?[kSecValuePersistentRef] as? Data
    }

    private func keychain() -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service]
        if let accessGroup {
            query[kSecUseDataProtectionKeychain] = true
            query[kSecAttrAccessGroup] = accessGroup
        }
        return query
    }

    private func byReference(_ item: Data) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecValuePersistentRef: item]
        if accessGroup != nil {
            query[kSecUseDataProtectionKeychain] = true
        }
        return query
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw KeychainError(status: status, message: SecCopyErrorMessageString(status, nil) as String? ?? "")
        }
    }
}
