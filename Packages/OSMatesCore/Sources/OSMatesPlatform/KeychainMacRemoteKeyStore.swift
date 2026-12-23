import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import Security

// The keys devices pin and answer to, as one generic password item named by the HostIdentity ID, like the device keys
// beside it. It is read or added, and never changed or deleted: a new key would unpair every device.
public struct KeychainMacRemoteKeyStore: MacRemoteKeyStore {
    static let service = "com.osmates.OSMates.remote-keys"

    struct StoredKeys: Codable {
        var agreementKey: Data
        var signingKey: Data
        var requestKey: Data
    }

    private let host: any HostIdentity
    private let hasEnclave: Bool
    private let items: GenericPasswordItems

    public init(host: any HostIdentity, accessGroup: String?) {
        self.host = host
        hasEnclave = accessGroup != nil
        items = GenericPasswordItems(service: Self.service, accessGroup: accessGroup)
    }

    public func macRemoteKeys() throws -> MacRemoteKeys {
        let account = try host.machineID
        if let data = try items.read(account) { return try keys(from: data) }
        let pair = try KeychainKeyPair.make(inSecureEnclave: hasEnclave)
        let made = try JSONEncoder().encode(
            StoredKeys(
                agreementKey: pair.agreementKey, signingKey: pair.signingKey,
                requestKey: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }))
        switch try items.add(made, account: account) {
        case .added: return try keys(from: made)
        case .duplicate:
            guard let data = try items.read(account) else {
                throw KeychainError(status: errSecItemNotFound, message: "")
            }
            return try keys(from: data)
        }
    }

    private func keys(from data: Data) throws -> MacRemoteKeys {
        let stored = try JSONDecoder().decode(StoredKeys.self, from: data)
        guard stored.requestKey.count == SymmetricKeySize.bits256.bitCount / 8 else {
            throw KeychainError(status: errSecDecode, message: "the request key is not 32 bytes")
        }
        let pair = KeychainKeyPair(agreementKey: stored.agreementKey, signingKey: stored.signingKey)
        return MacRemoteKeys(
            signing: try pair.signing(inSecureEnclave: hasEnclave),
            sealing: try pair.agreement(inSecureEnclave: hasEnclave), requests: SymmetricKey(data: stored.requestKey))
    }
}
