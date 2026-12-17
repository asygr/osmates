import CryptoKit
import Foundation

// A machine's keys in its bundle's key-protector.json (ADR-0260 points 14 to 16). A JWS, ES256, in the Flattened JSON
// Serialization, whose protected header names its signer by `kid` and `jwk`. Its payload holds the format, the machine,
// the recipients' `kid`s and `jwe`, a JWE in the General JSON Serialization sealed to each recipient with HPKE-7-KE,
// whose plaintext is the machine's key of each epoch. A `kid` is the RFC 7638 thumbprint of the key it names: a
// recipient's key agreement key, a signer's signing key.
public struct KeyProtector: Sendable {
    public static let format = 1

    public struct Recipient: Sendable {
        public let key: P256.KeyAgreement.PublicKey

        public init(_ key: P256.KeyAgreement.PublicKey) {
            self.key = key
        }

        public var kid: String { JWK(key).thumbprint }
    }

    struct Payload: Codable {
        var format: Int
        var machine: VirtualMachineID
        var recipients: [String]
        var jwe: JWE.Serialized
    }

    struct Plaintext: Codable {
        struct Epoch: Codable {
            var epoch: UInt64
            var key: String
        }

        var keys: [Epoch]
    }

    public let machine: VirtualMachineID
    // The signer's `kid`, which the caller trusts or not.
    public let signer: String
    public let recipients: [String]
    let jws: JWS
    let jwe: JWE

    public static func seal(
        _ keys: MachineKeys, machine: VirtualMachineID, to recipients: [Recipient], signedBy signer: some JOSESigningKey
    ) throws -> KeyProtector {
        let plaintext = Plaintext(
            keys: keys.epochs.sorted { $0.key < $1.key }.map { .init(epoch: $0.key, key: Base64URL.encode($0.value)) })
        let jwe = try JWE.encrypt(
            try JOSE.encode(plaintext), to: recipients.map { ($0.kid, $0.key) }, header: JOSEHeader())
        let payload = Payload(format: format, machine: machine, recipients: recipients.map(\.kid), jwe: jwe.serialized)
        let jwk = JWK(signer.publicKey)
        let jws = try JWS.sign(
            try JOSE.encode(payload), header: JOSEHeader(kid: jwk.thumbprint, jwk: jwk), with: signer)
        return try KeyProtector(json: jws.encoded())
    }

    // Its signature verified with the key its protected header names, whose `kid` it must be.
    public init(json: Data) throws(JOSE.Problem) {
        jws = try JWS(json: json)
        guard let kid = jws.header.kid, let jwk = jws.header.jwk, jwk.thumbprint == kid,
            jws.protectedHeader.jwk == jwk
        else { throw .malformed("the key protector's protected header names its signer by kid and jwk") }
        let payload = try JOSE.decode(Payload.self, from: jws.payload(verifiedWith: jwk.signingKey()), "the payload")
        guard payload.format == Self.format else { throw .unsupported("key protector format \(payload.format)") }
        guard let json = try? JOSE.encode(payload.jwe) else { throw .malformed("the payload's jwe") }
        jwe = try JWE(json: json)
        guard !payload.recipients.isEmpty, Set(payload.recipients).count == payload.recipients.count,
            Set(payload.recipients) == Set(jwe.kids)
        else { throw .mismatched("the payload's recipients are not the JWE's") }
        machine = payload.machine
        signer = kid
        recipients = payload.recipients
    }

    public func encoded() throws -> Data {
        try jws.encoded()
    }

    public func keys(kid: String, key: some JOSEAgreementKey) throws(JOSE.Problem) -> MachineKeys {
        guard recipients.contains(kid) else { throw .notARecipient }
        let plaintext = try JOSE.decode(Plaintext.self, from: jwe.plaintext(kid: kid, key: key), "the machine's keys")
        var epochs: [UInt64: Data] = [:]
        for epoch in plaintext.keys {
            guard epochs.updateValue(try JOSE.bytes(epoch.key, "key"), forKey: epoch.epoch) == nil else {
                throw .malformed("the machine's keys name an epoch twice")
            }
        }
        guard let keys = MachineKeys(epochs) else { throw .malformed("the machine's keys are 256 bits each") }
        return keys
    }
}

// A machine's key of each epoch a snapshot on this Mac uses, as its key protector holds them; the newest seals what is
// written now (ADR-0260 point 15). A machine that doesn't roam has one.
public struct MachineKeys: Hashable, Sendable {
    public static let firstEpoch: UInt64 = 1

    public let epochs: [UInt64: Data]

    // nil unless there is one at least and each is 256 bits.
    public init?(_ epochs: [UInt64: Data]) {
        guard !epochs.isEmpty, epochs.values.allSatisfy({ $0.count == MachineKey.size }) else { return nil }
        self.epochs = epochs
    }

    public static func make() -> MachineKeys {
        MachineKeys(unchecked: [firstEpoch: MachineKey.make()])
    }

    private init(unchecked epochs: [UInt64: Data]) {
        self.epochs = epochs
    }

    public var newest: MachineKey {
        guard let epoch = epochs.keys.max(), let data = epochs[epoch], let key = MachineKey(data) else {
            preconditionFailure("MachineKeys holds one 256-bit key at least")
        }
        return key
    }
}

// What a Mac keeps of a recovery key to seal to it: the public halves of its two keys (ADR-0260 point 15).
public struct RecoveryRecipient: Codable, Hashable, Sendable {
    public var agreementKey: JWK
    public var signingKey: JWK

    public init(_ key: RecoveryKey) {
        agreementKey = JWK(key.agreementKey.publicKey)
        signingKey = JWK(key.signingKey.publicKey)
    }

    // As a key protector's recipient.
    public var kid: String { agreementKey.thumbprint }
    // As a key protector's signer.
    public var signerKID: String { signingKey.thumbprint }

    public func recipient() throws(JOSE.Problem) -> KeyProtector.Recipient {
        KeyProtector.Recipient(try agreementKey.agreementKey())
    }
}
