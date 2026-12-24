import Foundation
import OSMatesDomain
import OSMatesMobileDomain

// The two records of a Mac: osmatesd's, and the one of the client that the iPhone's app shares.
extension OSMatesMobileDomain.PairedMac {
    public init(_ mac: KnownMac) {
        self.init(
            id: mac.id.rawValue, deviceID: mac.deviceID.rawValue, name: mac.name,
            pin: KeyPin(sha256: Data(hex: mac.fingerprint.hex)), signingKey: mac.signingKey,
            sealingKey: mac.sealingKey, addresses: mac.addresses.map(MacAddress.init),
            lastAddress: mac.lastAddress.map(MacAddress.init), appVersion: mac.appVersion)
    }
}

extension KnownMac {
    // Nil for one that osmatesd wouldn't keep.
    public init?(_ mac: OSMatesMobileDomain.PairedMac, pairedAt: Date = .now) {
        guard let id = RemoteDeviceID(mac.id), let deviceID = RemoteDeviceID(mac.deviceID),
            let fingerprint = DeviceFingerprint(hex: mac.pin.sha256.map { String(format: "%02x", $0) }.joined())
        else { return nil }
        self.init(
            id: id, deviceID: deviceID, name: mac.name, fingerprint: fingerprint, signingKey: mac.signingKey,
            sealingKey: mac.sealingKey, addresses: mac.addresses.map(KnownMacAddress.init),
            lastAddress: mac.lastAddress.map(KnownMacAddress.init), appVersion: mac.appVersion, pairedAt: pairedAt)
        guard isKeepable else { return nil }
    }
}

extension MacAddress {
    init(_ address: KnownMacAddress) {
        self.init(host: address.host, port: address.port, kind: Kind(rawValue: address.kind.rawValue) ?? .unknown)
    }
}

extension KnownMacAddress {
    init(_ address: MacAddress) {
        self.init(host: address.host, port: address.port, kind: Kind(rawValue: address.kind.rawValue) ?? .unknown)
    }
}

extension Data {
    fileprivate init(hex: String) {
        var rest = hex[...]
        self.init()
        while let byte = UInt8(rest.prefix(2), radix: 16), !rest.isEmpty {
            append(byte)
            rest = rest.dropFirst(2)
        }
    }
}
