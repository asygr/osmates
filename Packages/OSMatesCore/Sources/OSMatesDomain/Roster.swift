import CryptoKit
import Foundation

// A Mac of a store's roster: its device ID, its keys' kind, its public keys, and the Mac that approved it, nil for the
// store's recovery key (ADR-0260 point 7).
public struct RoamingMac: Codable, Hashable, Sendable {
    public var device: String
    public var keyKind: DeviceKeys.Kind
    public var agreementKey: JWK
    public var signingKey: JWK
    public var approvedBy: String?

    public init(device: String, keyKind: DeviceKeys.Kind, agreementKey: JWK, signingKey: JWK, approvedBy: String?) {
        self.device = device
        self.keyKind = keyKind
        self.agreementKey = agreementKey
        self.signingKey = signingKey
        self.approvedBy = approvedBy
    }

    public init(_ keys: DeviceKeys, approvedBy: String?) {
        self.init(
            device: keys.deviceID.hexText, keyKind: keys.kind, agreementKey: JWK(keys.agreementKey.publicKey),
            signingKey: JWK(keys.signingKey.publicKey), approvedBy: approvedBy)
    }

    // As a recipient.
    public var kid: String { agreementKey.thumbprint }
    // As a signer.
    public var signerKID: String { signingKey.thumbprint }

    public func fingerprint() throws(JOSE.Problem) -> DeviceFingerprint {
        try RoamingFingerprint.device(device, agreementKey: agreementKey, signingKey: signingKey)
    }
}

// What a roster that removes a Mac records of each machine of the store as the removing Mac verified it: the objects
// that Mac signed that stay accepted (ADR-0260 point 7).
public struct RoamingRemoval: Codable, Hashable, Sendable {
    public struct Pointer: Codable, Hashable, Sendable {
        public var sequence: UInt64
        public var sha256: String

        public init(sequence: UInt64, sha256: String) {
            self.sequence = sequence
            self.sha256 = sha256
        }
    }

    public struct Machine: Codable, Hashable, Sendable {
        public var roamingID: String
        public var pointer: Pointer?
        public var manifest: String?
        // The digest of each key protector the removed Mac signed.
        public var keyProtectors: [String]

        public init(roamingID: String, pointer: Pointer? = nil, manifest: String? = nil, keyProtectors: [String] = []) {
            self.roamingID = roamingID
            self.pointer = pointer
            self.manifest = manifest
            self.keyProtectors = keyProtectors
        }
    }

    public var device: String
    public var machines: [Machine]

    public init(device: String, machines: [Machine]) {
        self.device = device
        self.machines = machines
    }

    // What a roster of `macs` Macs has room for, the machines of `first` before the others. A Mac that is about to be
    // removed can sign thousands of objects, and no Mac reads a roster past `smallObjectLimit`: what is left out is that
    // Mac's own, and no longer accepted.
    public static func fitting(_ machines: [Machine], beside macs: Int, first: Set<String>) -> [Machine] {
        // The payload is base64url of the JSON, where a Mac with its name takes under 2,000 bytes, a digest 67 and the
        // rest of a machine under 300.
        var room = RoamingObjectKey.smallObjectLimit / 4 * 3 - 4096 - macs * 2000
        var kept: [Machine] = []
        for var machine in machines.filter({ first.contains($0.roamingID) })
            + machines.filter({ !first.contains($0.roamingID) })
        {
            room -= 300
            guard room >= 0 else { break }
            machine.keyProtectors = Array(machine.keyProtectors.prefix(room / 67))
            room -= machine.keyProtectors.count * 67
            kept.append(machine)
        }
        return kept
    }
}

// A store's roster, `rosters/<n>.json`: a JWS, ES256, in the General JSON Serialization (ADR-0260 point 7). Its
// payload holds the format, the store's ID, its number, the digest of roster n - 1, the recovery recipient,
// the Macs, `names`, `removed` in a roster that removes a Mac, and `endsEpochs` in one that ends every key epoch begun
// before it for another reason (point 15). `names` is a JWE in the General JSON Serialization
// sealed with HPKE-7-KE to the roster's Macs and its recovery recipient, whose plaintext holds the store's ID, the
// roster's number and each Mac's name by device ID. Each signature's protected header names its signer by `kid`.
public struct Roster: Sendable {
    public static let format = 1
    public static let longestName = 128

    struct Format: Codable {
        var format: Int
    }

    // Where a roster of any format says it stands.
    struct Place: Decodable {
        var format: Int
        var store: String
        var number: UInt64
        var previous: String?
    }

    struct Payload: Codable {
        var format: Int
        var store: String
        var number: UInt64
        var previous: String?
        var recovery: RecoveryRecipient
        var macs: [RoamingMac]
        var names: JWE.Serialized
        var removed: RoamingRemoval?
        var endsEpochs: Bool?
    }

    struct Names: Codable {
        var store: String
        var number: UInt64
        var names: [String: String]
    }

    // What the next roster says, before it is signed.
    public struct Content: Sendable {
        public var store: String
        public var number: UInt64
        public var previous: String?
        public var recovery: RecoveryRecipient
        public var macs: [RoamingMac]
        public var names: [String: String]
        public var removed: RoamingRemoval?
        public var endsEpochs: Bool

        public init(
            store: String, number: UInt64, previous: String?, recovery: RecoveryRecipient, macs: [RoamingMac],
            names: [String: String], removed: RoamingRemoval? = nil, endsEpochs: Bool = false
        ) {
            self.store = store
            self.number = number
            self.previous = previous
            self.recovery = recovery
            self.macs = macs
            self.names = names
            self.removed = removed
            self.endsEpochs = endsEpochs
        }
    }

    public let bytes: Data
    public let store: String
    public let number: UInt64
    public let previous: String?
    public let recovery: RecoveryRecipient
    public let macs: [RoamingMac]
    public let removed: RoamingRemoval?
    public let endsEpochs: Bool
    let jws: JWS.General
    let sealedNames: JWE

    public static func sign(_ content: Content, by signers: [any JOSESigningKey]) throws -> Roster {
        let recipients =
            try content.macs.map { ($0.kid, try $0.agreementKey.agreementKey()) }
            + [(content.recovery.kid, try content.recovery.agreementKey.agreementKey())]
        let names = try JWE.encrypt(
            JOSE.encode(Names(store: content.store, number: content.number, names: content.names)), to: recipients,
            header: JOSEHeader())
        let payload = Payload(
            format: format, store: content.store, number: content.number, previous: content.previous,
            recovery: content.recovery, macs: content.macs, names: names.serialized, removed: content.removed,
            endsEpochs: content.endsEpochs ? true : nil)
        return try Roster(json: JWS.General.sign(JOSE.encode(payload), by: signers).encoded())
    }

    // Its form alone: whether a signer may have signed it is `verify`'s.
    public init(json: Data) throws(JOSE.Problem) {
        bytes = json
        jws = try JWS.General(json: json)
        let unverified = try jws.unverifiedPayload()
        let format = try JOSE.decode(Format.self, from: unverified, "the roster").format
        guard format == Self.format else { throw .unsupported("roster format \(format)") }
        let payload = try JOSE.decode(Payload.self, from: unverified, "the roster")
        guard RoamingIDs.isID(payload.store), payload.number >= 1,
            (payload.number == 1) == (payload.previous == nil),
            payload.previous.map({ $0.isASCIIHex(count: 64, allowingUppercase: false) }) ?? true
        else { throw .malformed("the roster's store, number or previous roster") }
        let devices = payload.macs.map(\.device)
        guard devices.allSatisfy(RoamingIDs.isID), Set(devices).count == devices.count,
            Set(payload.macs.map(\.kid)).count == devices.count,
            !payload.macs.map(\.kid).contains(payload.recovery.kid)
        else { throw .malformed("the roster names a Mac or a key twice") }
        for mac in payload.macs {
            _ = try mac.agreementKey.agreementKey()
            _ = try mac.signingKey.signingKey()
        }
        _ = try payload.recovery.agreementKey.agreementKey()
        _ = try payload.recovery.signingKey.signingKey()
        if let removed = payload.removed {
            guard RoamingIDs.isID(removed.device), !devices.contains(removed.device),
                removed.machines.allSatisfy({ RoamingIDs.isID($0.roamingID) })
            else { throw .malformed("the roster's removed Mac") }
        }
        guard let namesJSON = try? JOSE.encode(payload.names) else { throw .malformed("the roster's names") }
        sealedNames = try JWE(json: namesJSON)
        guard Set(sealedNames.kids) == Set(payload.macs.map(\.kid) + [payload.recovery.kid]) else {
            throw .mismatched("the names are not sealed to the roster's Macs and recovery recipient")
        }
        store = payload.store
        number = payload.number
        previous = payload.previous
        recovery = payload.recovery
        macs = payload.macs
        removed = payload.removed
        endsEpochs = payload.endsEpochs ?? false
    }

    // The SHA-256 of its payload, which every signature covers: the same for every serialization of one roster.
    public var sha256: String {
        jws.digest
    }

    // The `kid`s of the signatures it carries.
    public var signers: [String] {
        jws.kids
    }

    public func mac(_ device: String) -> RoamingMac? {
        macs.first { $0.device == device }
    }

    // The `kid`s a key protector of this roster is sealed to.
    public var recipients: Set<String> {
        Set(macs.map(\.kid) + [recovery.kid])
    }

    // Roster 1 is signed by the recovery key it names, and holds no removal.
    public func verifyFirst() throws(JOSE.Problem) {
        guard number == 1, removed == nil, macs.allSatisfy({ $0.approvedBy == nil }) else {
            throw .mismatched("roster 1 starts the store")
        }
        try verifySignatures(allowed: [recovery.signerKID: try recovery.signingKey.signingKey()])
        guard signers.contains(recovery.signerKID) else { throw .badSignature }
    }

    // Roster n follows roster n - 1: its digest, a signature by a Mac or the recovery key of roster n - 1, and the new
    // recovery key's when it names another. A Mac that stays keeps its keys, one that goes is the one `removed` names,
    // and one that comes was approved by a signer.
    public func verify(after previous: Roster) throws(JOSE.Problem) {
        guard store == previous.store, number == previous.number + 1, self.previous == previous.sha256 else {
            throw .mismatched("roster \(number) doesn't follow roster \(previous.number)")
        }
        var allowed: [String: P256.Signing.PublicKey] = [:]
        for mac in previous.macs {
            allowed[mac.signerKID] = try mac.signingKey.signingKey()
        }
        allowed[previous.recovery.signerKID] = try previous.recovery.signingKey.signingKey()
        if recovery != previous.recovery {
            allowed[recovery.signerKID] = try recovery.signingKey.signingKey()
        }
        try verifySignatures(allowed: allowed)
        let authorized = Set(previous.macs.map(\.signerKID) + [previous.recovery.signerKID])
        guard signers.contains(where: authorized.contains) else { throw .badSignature }
        if recovery != previous.recovery {
            guard signers.contains(recovery.signerKID) else { throw .badSignature }
        }
        let gone = Set(previous.macs.map(\.device)).subtracting(macs.map(\.device))
        guard gone == Set(removed.map { [$0.device] } ?? []) else {
            throw .mismatched("roster \(number) removes a Mac without recording it")
        }
        for mac in macs {
            if let kept = previous.mac(mac.device) {
                guard kept == mac else { throw .mismatched("roster \(number) changes the keys of a Mac") }
                continue
            }
            let approver = mac.approvedBy.flatMap { previous.mac($0)?.signerKID } ?? previous.recovery.signerKID
            guard mac.approvedBy.map({ previous.mac($0) != nil }) ?? true, signers.contains(approver) else {
                throw .mismatched("roster \(number) adds a Mac its approver didn't sign")
            }
        }
    }

    // A roster of a later format than this build reads, in `previous`'s store right after it, that a Mac or the
    // recovery key of `previous` signed: a newer build's. It is read leniently, since a newer build may add headers and
    // members. Anything else that doesn't parse is unverified.
    public static func isNewerFormat(_ json: Data, after previous: Roster) -> Bool {
        guard let jws = JWS.Lenient(json: json),
            let place = try? JSONDecoder().decode(Place.self, from: jws.payload), place.format > format,
            place.store == previous.store, place.number == previous.number + 1, place.previous == previous.sha256
        else { return false }
        return jws.isSigned(byOneOf: previous.signingKeys)
    }

    // A roster listed past the next one, at `number`: the store's only when it names this store and that number, and
    // a Mac or the recovery key of the newest roster of `chain` signed it. A Mac it removed and a recovery key it
    // replaced sign nothing after it. Read leniently, as a newer build's.
    public static func isLater(_ json: Data, at number: UInt64, in chain: RosterChain) -> Bool {
        guard let jws = JWS.Lenient(json: json),
            let place = try? JSONDecoder().decode(Place.self, from: jws.payload), place.store == chain.newest.store,
            place.number == number
        else { return false }
        return jws.isSigned(byOneOf: chain.newest.signingKeys)
    }

    // The signing keys of its Macs and its recovery key, by `kid`.
    var signingKeys: [String: P256.Signing.PublicKey] {
        var keys: [String: P256.Signing.PublicKey] = [:]
        for mac in macs {
            keys[mac.signerKID] = try? mac.signingKey.signingKey()
        }
        keys[recovery.signerKID] = try? recovery.signingKey.signingKey()
        return keys
    }

    private func verifySignatures(allowed: [String: P256.Signing.PublicKey]) throws(JOSE.Problem) {
        for kid in signers {
            guard let key = allowed[kid] else { throw .badSignature }
            try jws.verify(kid: kid, with: key)
        }
    }

    // Each Mac's name by device ID, opened by a recipient.
    public func names(kid: String, key: some JOSEAgreementKey) throws(JOSE.Problem) -> [String: String] {
        let opened = try JOSE.decode(Names.self, from: sealedNames.plaintext(kid: kid, key: key), "the roster's names")
        guard opened.store == store, opened.number == number else {
            throw .mismatched("the names are another roster's")
        }
        return opened.names
    }
}

// The rosters a Mac verified from roster 1 on, and what their removals keep accepted (ADR-0260 point 7).
public struct RosterChain: Sendable {
    // A Mac that a roster removed, with the signing key its objects name and what stays accepted of them.
    public struct RemovedMac: Hashable, Sendable {
        public var mac: RoamingMac
        public var roster: UInt64
        public var machines: [RoamingRemoval.Machine]
    }

    public private(set) var rosters: [Roster]
    public private(set) var removed: [RemovedMac]
    // The newest roster that ended every key epoch begun before it: one that removed a Mac, named another recovery
    // recipient or says it does. A checkpoint goes out only in an epoch begun at it or later (ADR-0260 point 15).
    public private(set) var epochsFrom: UInt64 = 1

    public init(first: Roster) throws(JOSE.Problem) {
        try first.verifyFirst()
        rosters = [first]
        removed = []
    }

    // From each roster's bytes, roster 1 first, verified again.
    public init(bytes: [Data]) throws(JOSE.Problem) {
        guard let first = bytes.first else { throw .malformed("a chain starts at roster 1") }
        try self.init(first: Roster(json: first))
        for next in bytes.dropFirst() {
            try append(Roster(json: next))
        }
    }

    public var newest: Roster {
        guard let newest = rosters.last else { preconditionFailure("a chain holds roster 1") }
        return newest
    }

    public var first: Roster {
        rosters[0]
    }

    // The store's fingerprint, roster 1's digest.
    public var fingerprint: DeviceFingerprint {
        guard let fingerprint = DeviceFingerprint(hex: first.sha256) else {
            preconditionFailure("a SHA-256 is 64 hexadecimal digits")
        }
        return fingerprint
    }

    public func roster(_ number: UInt64) -> Roster? {
        guard number >= 1, number <= newest.number else { return nil }
        return rosters[Int(number - 1)]
    }

    public mutating func append(_ roster: Roster) throws(JOSE.Problem) {
        let previous = newest
        try roster.verify(after: previous)
        if let removal = roster.removed, let mac = previous.mac(removal.device) {
            removed.append(RemovedMac(mac: mac, roster: roster.number, machines: removal.machines))
        }
        if roster.removed != nil || roster.recovery != previous.recovery || roster.endsEpochs {
            epochsFrom = roster.number
        }
        rosters.append(roster)
    }
}
