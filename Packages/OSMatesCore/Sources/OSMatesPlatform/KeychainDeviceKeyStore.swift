import Foundation
import OSMatesApplication
import OSMatesDomain
import Security

// This Mac's device keys, its recovery recipient and the store's it uses in place of one as generic password items, each named by the HostIdentity ID, so a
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
    private let items: GenericPasswordItems

    public init(host: any HostIdentity, accessGroup: String?) {
        self.host = host
        self.accessGroup = accessGroup
        items = GenericPasswordItems(service: Self.service, accessGroup: accessGroup)
    }

    // osmatesd's group as its signature claims it, which only a provisioning profile allows; nil without one.
    public static func ownAccessGroup() -> String? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil)
        return (groups as? [String])?.first
    }

    public func deviceKeys() throws -> DeviceKeys {
        let account = try host.machineID + " keys"
        if let data = try items.read(account) {
            return try keys(from: JSONDecoder().decode(StoredKeys.self, from: data))
        }
        let made = try make()
        switch try items.add(JSONEncoder().encode(made), account: account) {
        case .added:
            return try keys(from: made)
        case .duplicate:
            guard let data = try items.read(account) else {
                throw KeychainError(status: errSecItemNotFound, message: "")
            }
            return try keys(from: JSONDecoder().decode(StoredKeys.self, from: data))
        }
    }

    public func recoveryRecipient() throws -> RecoveryRecipient? {
        try items.read(host.machineID + " recovery").map { try JSONDecoder().decode(RecoveryRecipient.self, from: $0) }
    }

    public func setRecoveryRecipient(_ recipient: RecoveryRecipient) throws {
        let account = try host.machineID + " recovery"
        try items.set(JSONEncoder().encode(recipient), account: account)
    }

    public func storeRecoveryRecipient() throws -> StoreRecoveryRecipient? {
        try items.read(host.machineID + " store recovery").map {
            try JSONDecoder().decode(StoreRecoveryRecipient.self, from: $0)
        }
    }

    public func setStoreRecoveryRecipient(_ recipient: StoreRecoveryRecipient) throws {
        let account = try host.machineID + " store recovery"
        try items.set(JSONEncoder().encode(recipient), account: account)
    }

    private func make() throws -> StoredKeys {
        let pair = try KeychainKeyPair.make(inSecureEnclave: accessGroup != nil)
        return StoredKeys(
            deviceID: DeviceKeys.makeDeviceID(), agreementKey: pair.agreementKey, signingKey: pair.signingKey)
    }

    private func keys(from stored: StoredKeys) throws -> DeviceKeys {
        guard stored.deviceID.count == DeviceKeys.deviceIDSize else {
            throw KeychainError(status: errSecDecode, message: "the device ID is not 16 bytes")
        }
        let pair = KeychainKeyPair(agreementKey: stored.agreementKey, signingKey: stored.signingKey)
        let hasEnclave = accessGroup != nil
        return DeviceKeys(
            deviceID: stored.deviceID, kind: hasEnclave ? .secureEnclave : .software,
            agreementKey: try pair.agreement(inSecureEnclave: hasEnclave),
            signingKey: try pair.signing(inSecureEnclave: hasEnclave))
    }
}
