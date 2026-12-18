import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

// RFC 9180's DeriveKeyPair for P-256 against appendix A.3, and the recovery key it makes (ADR-0260 points 14 and 15).
@Suite struct DHKEMP256Tests {
    // Each section of appendix A.3, by its heading, with its values in order.
    static func sections() throws -> [(heading: String, values: [(name: String, value: String)])] {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/rfc9180/appendix-a3", withExtension: "txt"))
        var sections: [(heading: String, values: [(name: String, value: String)])] = []
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            if line.hasPrefix("A.3.") {
                sections.append((String(line), []))
            } else if line.hasPrefix("   "), !sections.isEmpty {
                let text = line.dropFirst(3)
                if let colon = text.firstIndex(of: ":") {
                    let value = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    sections[sections.count - 1].values.append((String(text[..<colon]), value))
                } else if text.isASCIIHex(count: 1..., allowingUppercase: false),
                    !sections[sections.count - 1].values.isEmpty
                {
                    sections[sections.count - 1].values[sections[sections.count - 1].values.count - 1].value += text
                }
            }
        }
        return sections
    }

    static func first(_ name: String, in values: [(name: String, value: String)]) throws -> Data {
        let text = try #require(values.first { $0.name == name }?.value, "\(name)")
        return try #require(Data(hex: text, count: text.utf8.count / 2), "\(name)")
    }

    @Test func derivedKeysMatchEveryModesVectors() throws {
        var derived = 0
        for section in try Self.sections() where section.heading.hasSuffix("Setup Information") {
            for role in ["E", "R", "S"] where section.values.contains(where: { $0.name == "ikm\(role)" }) {
                let ikm = try Self.first("ikm\(role)", in: section.values)
                let key = try P256.KeyAgreement.PrivateKey(derivedFrom: ikm)
                #expect(
                    key.rawRepresentation == (try Self.first("sk\(role)m", in: section.values)), "\(section.heading)")
                #expect(
                    key.publicKey.x963Representation == (try Self.first("pk\(role)m", in: section.values)),
                    "\(section.heading)")
                #expect(try P256.Signing.PrivateKey(derivedFrom: ikm).rawRepresentation == key.rawRepresentation)
                derived += 1
            }
        }
        // Base and PSK derive an ephemeral and a recipient key, Auth and AuthPSK a sender's too.
        #expect(derived == 10)
    }

    @Test func cryptoKitsHPKEOpensTheBaseModeWithTheDerivedKey() throws {
        let sections = try Self.sections()
        let setup = try #require(sections.first { $0.heading.hasSuffix("Base Setup Information") }).values
        let encryptions = try #require(sections.first { $0.heading.hasPrefix("A.3.1.1.") }).values
        let exported = try #require(sections.first { $0.heading.hasPrefix("A.3.1.2.") }).values
        let key = try P256.KeyAgreement.PrivateKey(derivedFrom: Self.first("ikmR", in: setup))
        var recipient = try HPKE.Recipient(
            privateKey: key,
            ciphersuite: HPKE.Ciphersuite(kem: .P256_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_128),
            info: Self.first("info", in: setup), encapsulatedKey: Self.first("enc", in: setup))
        let opened = try recipient.open(
            Self.first("ct", in: encryptions), authenticating: Self.first("aad", in: encryptions))
        #expect(opened == (try Self.first("pt", in: encryptions)))
        var checked = 0
        for index in exported.indices where exported[index].name == "exporter_context" {
            let context = try #require(Data(hex: exported[index].value, count: exported[index].value.utf8.count / 2))
            let size = try #require(Int(exported[index + 1].value))
            let value = try recipient.exportSecret(context: context, outputByteCount: size)
            #expect(value.withUnsafeBytes { Data($0) }.hexText == exported[index + 2].value)
            checked += 1
        }
        #expect(checked == 3)
    }

    @Test func inputShorterThanAPrivateKeyIsRefused() {
        #expect(throws: DHKEMP256.Problem.shortInput) {
            try DHKEMP256.privateKey(from: Data(count: 31))
        }
        #expect((try? DHKEMP256.privateKey(from: Data(count: 32)))?.count == 32)
    }

    @Test func aRecoveryKeyGivesTheSameTwoDistinctKeysEachTime() throws {
        let secret = Data((0..<32).map { UInt8($0) })
        let key = try #require(RecoveryKey(secret))
        let again = try #require(RecoveryKey(secret))
        #expect(key.agreementKey.rawRepresentation == again.agreementKey.rawRepresentation)
        #expect(key.signingKey.rawRepresentation == again.signingKey.rawRepresentation)
        #expect(key.agreementKey.rawRepresentation != key.signingKey.rawRepresentation)
        let other = try #require(RecoveryKey(Data(repeating: 1, count: 32)))
        #expect(other.agreementKey.rawRepresentation != key.agreementKey.rawRepresentation)
        #expect(RecoveryKey(Data(count: 31)) == nil)
        #expect(RecoveryKey(Data(count: 33)) == nil)
    }

    @Test func aRecoveryKeyOpensWhatIsSealedToItAndSigns() throws {
        let key = try #require(RecoveryKey(MachineKey.make()))
        let jwe = try JWE.encrypt(
            Data("machine key".utf8), to: [(kid: "recovery", key: key.agreementKey.publicKey)], header: JOSEHeader())
        #expect(try jwe.plaintext(kid: "recovery", key: key.agreementKey) == Data("machine key".utf8))
        let jws = try JWS.sign(Data("roster 1".utf8), header: JOSEHeader(kid: "recovery"), with: key.signingKey)
        #expect(try jws.payload(verifiedWith: key.signingKey.publicKey) == Data("roster 1".utf8))
    }
}
