import Foundation
import OSMatesDomain

// The Macs this one is a device of, for the app and the command line.
public protocol KnownMacService: Sendable {
    // Once their sequence is past `after`, waiting up to `wait`.
    func knownMacs(after sequence: UInt64?, waiting wait: Duration) async throws -> KnownMacList
    func addKnownMac(_ mac: KnownMac) async throws
    func updateKnownMac(_ mac: KnownMac) async throws
    func forgetKnownMac(_ name: String) async throws -> DeviceReference
    func macDeviceKeys() async throws -> MacDeviceKeys
}

public protocol KnownMacConnector: Sendable {
    func connect(_ dial: KnownMacRequest.Dial) async throws -> FileHandle
}

public protocol KnownMacStore: Sendable {
    // Empty when nothing was stored yet.
    func knownMacs() throws -> KnownMacBook
    func save(_ book: KnownMacBook) throws
    func deviceKeys() throws -> MacDeviceKeys?
    func save(_ keys: MacDeviceKeys) throws
}

// Makes the keys this Mac signs with as a device.
public protocol MacDeviceKeyMaker: Sendable {
    func makeAnswerKey() throws -> MacDeviceKeys.Key
    // Nil without a password to confirm with.
    func makeConfirmationKey() throws -> MacDeviceKeys.Key?
}
