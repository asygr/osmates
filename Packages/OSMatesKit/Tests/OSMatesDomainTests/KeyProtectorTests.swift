import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

// key-protector.json, the recovery key as the person writes it, and the recovery recipient (ADR-0260 points 14 to 16).
@Suite struct KeyProtectorTests {
    static let machine = VirtualMachineID(UUID(uuidString: "6F1C0A52-8D7B-4E35-9F0E-2C4B7A1D3E58")!)

    static func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func decoded(_ text: Any?) throws -> [String: Any] {
        let text = try #require(text as? String)
        return try object(#require(Base64URL.decode(text)))
    }

    @Test func eachRecipientOpensTheMachinesKeys() throws {
        let mac = P256.KeyAgreement.PrivateKey()
        let recovery = try #require(RecoveryKey(RecoveryKey.makeSecret()))
        let signer = P256.Signing.PrivateKey()
        let keys = MachineKeys.make()
        let recipients = [KeyProtector.Recipient(mac.publicKey), try RecoveryRecipient(recovery).recipient()]
        let sealed = try KeyProtector.seal(keys, machine: Self.machine, to: recipients, signedBy: signer)
        let parsed = try KeyProtector(json: sealed.encoded())
        #expect(parsed.machine == Self.machine)
        #expect(parsed.signer == JWK(signer.publicKey).thumbprint)
        #expect(parsed.recipients == recipients.map(\.kid))
        #expect(try parsed.keys(kid: recipients[0].kid, key: mac) == keys)
        #expect(try parsed.keys(kid: recipients[1].kid, key: recovery.agreementKey) == keys)
        #expect(throws: JOSE.Problem.notARecipient) {
            try parsed.keys(kid: JWK(P256.KeyAgreement.PrivateKey().publicKey).thumbprint, key: mac)
        }
        #expect(throws: JOSE.Problem.undecryptable) {
            try parsed.keys(kid: recipients[0].kid, key: recovery.agreementKey)
        }
    }

    // The format the roaming pull request adds rosters' Macs to as more recipients.
    @Test func theFormatIsAJWSOverTheMachineItsRecipientsAndAJWE() throws {
        let mac = P256.KeyAgreement.PrivateKey()
        let signer = P256.Signing.PrivateKey()
        let keys = try #require(MachineKeys([1: Data(repeating: 7, count: 32)]))
        let recipient = KeyProtector.Recipient(mac.publicKey)
        let json = try KeyProtector.seal(keys, machine: Self.machine, to: [recipient], signedBy: signer).encoded()
        let jws = try Self.object(json)
        #expect(Set(jws.keys) == ["protected", "payload", "signature"])
        let protected = try Self.decoded(jws["protected"])
        #expect(Set(protected.keys) == ["alg", "kid", "jwk"])
        #expect(protected["alg"] as? String == "ES256")
        #expect(protected["kid"] as? String == JWK(signer.publicKey).thumbprint)
        let payload = try Self.decoded(jws["payload"])
        #expect(Set(payload.keys) == ["format", "machine", "recipients", "jwe"])
        #expect(payload["format"] as? Int == 1)
        #expect(payload["machine"] as? String == "6F1C0A52-8D7B-4E35-9F0E-2C4B7A1D3E58")
        #expect(payload["recipients"] as? [String] == [recipient.kid])
        let jwe = try #require(payload["jwe"] as? [String: Any])
        #expect(Set(jwe.keys) == ["protected", "recipients", "iv", "ciphertext", "tag"])
        #expect(try Self.decoded(jwe["protected"]) as? [String: String] == ["enc": "A256GCM"])
        let sealed = try JWE(json: JSONSerialization.data(withJSONObject: jwe))
        #expect(sealed.kids == [recipient.kid])
        let plaintext = try sealed.plaintext(kid: recipient.kid, key: mac)
        #expect(
            String(decoding: plaintext, as: UTF8.self)
                == #"{"keys":[{"epoch":1,"key":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc"}]}"#)
    }

    @Test func aChangedOrForeignKeyProtectorIsRefused() throws {
        let mac = P256.KeyAgreement.PrivateKey()
        let signer = P256.Signing.PrivateKey()
        let sealed = try KeyProtector.seal(
            .make(), machine: Self.machine, to: [KeyProtector.Recipient(mac.publicKey)], signedBy: signer)
        func resigned(_ change: (inout [String: Any], inout JOSEHeader) throws -> Void) throws -> Data {
            var payload = try Self.decoded(Self.object(sealed.encoded())["payload"])
            let jwk = JWK(signer.publicKey)
            var header = JOSEHeader(kid: jwk.thumbprint, jwk: jwk)
            try change(&payload, &header)
            return try JWS.sign(
                JSONSerialization.data(withJSONObject: payload, options: .sortedKeys), header: header, with: signer
            ).encoded()
        }
        #expect(throws: Never.self) { try KeyProtector(json: resigned { _, _ in }) }
        #expect(throws: JOSE.Problem.unsupported("key protector format 2")) {
            try KeyProtector(json: resigned { payload, _ in payload["format"] = 2 })
        }
        #expect(throws: JOSE.Problem.mismatched("the payload's recipients are not the JWE's")) {
            try KeyProtector(json: resigned { payload, _ in payload["recipients"] = ["someone else"] })
        }
        #expect(throws: JOSE.Problem.malformed("the key protector's protected header names its signer by kid and jwk"))
        {
            try KeyProtector(json: resigned { _, header in header.kid = "another" })
        }
        #expect(throws: JOSE.Problem.malformed("the key protector's protected header names its signer by kid and jwk"))
        {
            try KeyProtector(json: resigned { _, header in header.jwk = JWK(P256.Signing.PrivateKey().publicKey) })
        }
        var jws = try Self.object(sealed.encoded())
        var payload = try Self.decoded(jws["payload"])
        payload["machine"] = VirtualMachineID().description
        jws["payload"] = Base64URL.encode(try JSONSerialization.data(withJSONObject: payload))
        #expect(throws: JOSE.Problem.badSignature) {
            try KeyProtector(json: JSONSerialization.data(withJSONObject: jws))
        }
    }

    @Test func machineKeysAreEachEpochsKeyAndTheNewestSeals() throws {
        let old = Data(repeating: 1, count: 32)
        let new = Data(repeating: 2, count: 32)
        let keys = try #require(MachineKeys([3: new, 1: old]))
        #expect(keys.newest.tpmKey == MachineKey(new)?.tpmKey)
        #expect(MachineKeys([:]) == nil)
        #expect(MachineKeys([1: Data(count: 31)]) == nil)
        #expect(MachineKeys.make().epochs.keys.sorted() == [1])
    }

    // RFC 4648's base32 of the bytes and their SHA-256's first three, by Python's base64 and hashlib.
    @Test func aRecoveryKeyIsWrittenIn56CharactersThatCatchATypo() throws {
        let secret = Data((0..<32).map { UInt8($0) })
        let text = RecoveryKey.text(of: secret)
        #expect(text == "AAAQ-EAYE-AUDA-OCAJ-BIFQ-YDIO-B4IB-CEQT-CQKR-MFYY-DENB-WHA5-DYPW-GDON")
        #expect(RecoveryKey.secret(fromText: text) == secret)
        #expect(RecoveryKey.secret(fromText: text.lowercased().replacingOccurrences(of: "-", with: " ")) == secret)
        #expect(RecoveryKey.secret(fromText: " \(text.replacingOccurrences(of: "-", with: ""))\n") == secret)
        #expect(RecoveryKey.secret(fromText: text.replacingOccurrences(of: "AAAQ", with: "AABQ")) == nil)
        #expect(RecoveryKey.secret(fromText: String(text.dropLast())) == nil)
        #expect(RecoveryKey.secret(fromText: text.replacingOccurrences(of: "AAAQ", with: "AA1Q")) == nil)
        let made = RecoveryKey.makeSecret()
        #expect(made.count == 32 && made != RecoveryKey.makeSecret())
        #expect(RecoveryKey.secret(fromText: RecoveryKey.text(of: made)) == made)
    }

    @Test func aRecoveryRecipientNamesItsTwoKeys() throws {
        let key = try #require(RecoveryKey(Data(repeating: 9, count: 32)))
        let recipient = RecoveryRecipient(key)
        #expect(recipient.kid == JWK(key.agreementKey.publicKey).thumbprint)
        #expect(recipient.signerKID == JWK(key.signingKey.publicKey).thumbprint)
        #expect(try recipient.recipient().key.rawRepresentation == key.agreementKey.publicKey.rawRepresentation)
        let coded = try JSONDecoder().decode(RecoveryRecipient.self, from: JSONEncoder().encode(recipient))
        #expect(coded == recipient)
    }
}
