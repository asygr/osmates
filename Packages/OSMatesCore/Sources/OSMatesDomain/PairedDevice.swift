import CryptoKit
import Foundation

// An iPhone, an iPad, an Apple Watch or another Mac that the remote API knows by its TLS key
// (docs/remote-protocol.md sections 2 to 4).
public struct PairedDevice: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case iPhone, iPad, appleWatch, mac
    }

    // The thumbprint of its TLS key, so it stays when `again` replaces the other keys.
    public let id: RemoteDeviceID
    // The device's own word, and no proof.
    public var name: String
    public var kind: Kind
    // As in iPhone18,1.
    public var model: String?
    public let fingerprint: DeviceFingerprint
    public var keys: PairedDeviceKeys
    public var pairedAt: Date
    public var lastUsedAt: Date?
    // From the last User-Agent, for words and lists alone.
    public var appVersion: String?
    public var systemVersion: String?
    // The iPhone that added this Watch, and goes with it.
    public var owner: RemoteDeviceID?
    // Asked for questions through iCloud: the SHA-256 of the CloudKit user it reads them as, empty without one.
    public var cloudAccount: String?
    // Another Mac that may send machines here: the device ID it has in the stores both use, which a person at this Mac
    // named. Nil, as at first, refuses each.
    public var sendsAs: String?

    public init(
        id: RemoteDeviceID, name: String, kind: Kind, model: String? = nil, fingerprint: DeviceFingerprint,
        keys: PairedDeviceKeys, pairedAt: Date, owner: RemoteDeviceID? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.model = model
        self.fingerprint = fingerprint
        self.keys = keys
        self.pairedAt = pairedAt.wholeSeconds
        self.owner = owner
    }

    // What the trail records of it.
    public var reference: DeviceReference { DeviceReference(id: id, name: name, fingerprint: fingerprint) }
}

extension Date {
    public var wholeSeconds: Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down)) }
}

// The keys a device signs and opens with, which `again` replaces.
public struct PairedDeviceKeys: Codable, Hashable, Sendable {
    // Signs answers.
    public var answer: JWK
    // Opens questions from iCloud. A Mac has none.
    public var sealing: JWK?
    // Signs only after the person confirmed. A Watch and a device without a passcode have none.
    public var confirmation: JWK?

    public init(answer: JWK, sealing: JWK? = nil, confirmation: JWK? = nil) {
        self.answer = answer
        self.sealing = sealing
        self.confirmation = confirmation
    }

    // Each a point on the curve.
    public var areKeys: Bool {
        [answer, confirmation].compactMap(\.self).allSatisfy { (try? $0.signingKey()) != nil }
            && sealing.map { (try? $0.agreementKey()) != nil } != false
    }

    // For the trail.
    public var thumbprints: [String] { [answer, sealing, confirmation].compactMap { $0?.thumbprint } }

    // Of the keys that sign.
    var signing: Set<String> { Set([answer, confirmation].compactMap { $0?.thumbprint }) }
}

// The device behind a handshake with the remote API, by its certificate's key.
public struct DeviceTLSKey: Codable, Hashable, Sendable {
    public let spki: Data

    // Nil unless it is a P-256 key in the one form a pin is made of.
    public init?(spki: Data) {
        guard (try? P256.Signing.PublicKey(derRepresentation: spki))?.derRepresentation == spki else { return nil }
        self.spki = spki
    }

    public init(_ key: P256.Signing.PublicKey) {
        spki = key.derRepresentation
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let key = DeviceTLSKey(spki: try container.decode(Data.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a P-256 key")
        }
        self = key
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(spki)
    }

    public var fingerprint: DeviceFingerprint { DeviceFingerprint(spki: spki) }

    public var id: RemoteDeviceID {
        // The point is the last 64 bytes of a P-256 SubjectPublicKeyInfo.
        RemoteDeviceID(thumbprintOf: spki.suffix(64))
    }
}

// The devices of the remote API, which osmatesd alone writes, apart from the Macs of today's pairing.
public struct PairedDeviceBook: Codable, Hashable, Sendable {
    public static let removedKept = 256

    public private(set) var devices: [PairedDevice]
    // The keys of the last devices removed, oldest first, which are still told that they were.
    public private(set) var removed: [DeviceFingerprint]

    // The lines in machines' accounts. A removed device's stay here until they are out of the machine.
    public var terminalKeys: Set<DeviceTerminalKey>

    public init(
        devices: [PairedDevice] = [], removed: [DeviceFingerprint] = [], terminalKeys: Set<DeviceTerminalKey> = []
    ) {
        self.devices = devices
        self.removed = removed
        self.terminalKeys = terminalKeys
    }

    public func device(_ id: RemoteDeviceID) -> PairedDevice? { devices.first { $0.id == id } }

    public func watches(of id: RemoteDeviceID) -> [PairedDevice] { devices.filter { $0.owner == id } }

    // A device that pairs anew takes its old place, and keeps its Watches.
    public mutating func add(_ device: PairedDevice) {
        removed.removeAll { $0 == device.fingerprint }
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = device
        } else {
            devices.append(device)
        }
    }

    public mutating func change(_ id: RemoteDeviceID, _ body: (inout PairedDevice) -> Void) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        body(&devices[index])
    }

    // Its Watches go with it.
    public mutating func remove(_ id: RemoteDeviceID) -> [PairedDevice] {
        let gone = devices.filter { $0.id == id || $0.owner == id }
        devices.removeAll { $0.id == id || $0.owner == id }
        let keys = gone.map(\.fingerprint)
        removed.removeAll(where: keys.contains)
        removed = (removed + keys).suffix(Self.removedKept)
        return gone
    }

    // Whether another device signs with one of these, or has one of them as its TLS key.
    public func isTaken(_ keys: PairedDeviceKeys, by id: RemoteDeviceID) -> Bool {
        let own = keys.signing.union([id.rawValue])
        return devices.contains { other in
            other.id != id && !other.keys.signing.union([other.id.rawValue]).isDisjoint(with: own)
        }
    }
}
