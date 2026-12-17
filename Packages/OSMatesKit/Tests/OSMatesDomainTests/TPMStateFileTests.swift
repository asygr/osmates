import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

// The TPM's state at rest, version 2, and the version 1 file it seals (ADR-0051 point 4, ADR-0260 point 16).
@Suite struct TPMStateFileTests {
    let blob = Data((0..<6261).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let seal = TPMSeal(
        key: SymmetricKey(data: Data(repeating: 5, count: 32)),
        machine: VirtualMachineID(UUID(uuidString: "6F1C0A52-8D7B-4E35-9F0E-2C4B7A1D3E58")!))

    @Test func aSealedFileIsItsHeaderThenAESGCMOverTheHeaderAndTheMachine() throws {
        let file = try TPMStateFile.sealed(blob, named: "permall", with: seal)
        let header = Data("OSMTPM".utf8) + [0, 2, 7] + Data("permall".utf8)
        #expect(file.prefix(header.count) == header)
        #expect(file.count == header.count + 12 + blob.count + 16)
        #expect(TPMStateFile.version(of: file) == 2)
        let uuid: [UInt8] = [
            0x6F, 0x1C, 0x0A, 0x52, 0x8D, 0x7B, 0x4E, 0x35, 0x9F, 0x0E, 0x2C, 0x4B, 0x7A, 0x1D, 0x3E, 0x58,
        ]
        let associated = Data([0, 0, 0, UInt8(header.count)]) + header + [0, 0, 0, 16] + uuid
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: file[header.count..<(header.count + 12)]),
            ciphertext: file[(header.count + 12)..<(file.count - 16)], tag: file.suffix(16))
        #expect(try AES.GCM.open(box, using: seal.key, authenticating: associated) == blob)
        #expect(try TPMStateFile.opened(file, named: "permall", with: seal) == blob)
        #expect(try TPMStateFile.opened(file.subdata(in: 0..<file.count), named: "permall", with: seal) == blob)
    }

    @Test func aSealedFileOpensWithItsMachinesKeyAndNameAlone() throws {
        let file = try TPMStateFile.sealed(blob, named: "permall", with: seal)
        let otherMachine = TPMSeal(key: seal.key, machine: VirtualMachineID())
        #expect(throws: TPMStateFile.Problem.unopened) {
            try TPMStateFile.opened(file, named: "permall", with: otherMachine)
        }
        let otherKey = TPMSeal(key: SymmetricKey(size: .bits256), machine: seal.machine)
        #expect(throws: TPMStateFile.Problem.unopened) {
            try TPMStateFile.opened(file, named: "permall", with: otherKey)
        }
        #expect(throws: TPMStateFile.Problem.otherName("permall")) {
            try TPMStateFile.opened(file, named: "volatile", with: seal)
        }
        var renamed = file
        renamed.replaceSubrange(9..<16, with: Data("permalx".utf8))
        #expect(throws: TPMStateFile.Problem.unopened) {
            try TPMStateFile.opened(renamed, named: "permalx", with: seal)
        }
        var flipped = file
        flipped[flipped.count / 2] ^= 1
        #expect(throws: TPMStateFile.Problem.unopened) {
            try TPMStateFile.opened(flipped, named: "permall", with: seal)
        }
        #expect(throws: TPMStateFile.Problem.short(20)) {
            try TPMStateFile.opened(file.prefix(20), named: "permall", with: seal)
        }
        #expect(throws: TPMStateFile.Problem.version(1)) {
            try TPMStateFile.opened(TPMStateFile.plainFile(blob), named: "permall", with: seal)
        }
        #expect(throws: TPMStateFile.Problem.foreign) { try TPMStateFile.opened(blob, named: "permall", with: seal) }
        #expect(throws: TPMStateFile.Problem.tooLarge(2 << 20)) {
            try TPMStateFile.opened(Data(count: 2 << 20), named: "permall", with: seal)
        }
        #expect(
            try TPMStateFile.opened(
                TPMStateFile.sealed(Data(), named: "volatile", with: seal), named: "volatile", with: seal
            ).isEmpty)
    }

    @Test func aPlainFileIsTheLengthAndSHA256BeforeTheState() throws {
        let file = TPMStateFile.plainFile(blob)
        #expect(file.count == 48 + blob.count)
        #expect(Array(file.prefix(8)) == Array("OSMTPM".utf8) + [0, 1])
        #expect(Array(file[8..<16]) == [0x75, 0x18, 0, 0, 0, 0, 0, 0], "6261 bytes")
        #expect(file.subdata(in: 16..<48) == Data(SHA256.hash(data: blob)))
        #expect(TPMStateFile.version(of: file) == 1)
        #expect(try TPMStateFile.plain(file) == blob)
        #expect(throws: TPMStateFile.Problem.short(10)) { try TPMStateFile.plain(Data(count: 10)) }
        var length = TPMStateFile.plainFile(Data(count: 90))
        length.replaceSubrange(8..<16, with: [100, 0, 0, 0, 0, 0, 0, 0])
        #expect(throws: TPMStateFile.Problem.length(named: 100, found: 90)) { try TPMStateFile.plain(length) }
        var flipped = file
        flipped[48 + 3000] ^= 0x01
        #expect(throws: TPMStateFile.Problem.digest) { try TPMStateFile.plain(flipped) }
        #expect(throws: TPMStateFile.Problem.version(2)) {
            try TPMStateFile.plain(TPMStateFile.sealed(blob, named: "permall", with: seal) + Data(count: 48))
        }
        let reasons = [
            TPMStateFile.Problem.short(10), .foreign, .version(3), .length(named: 100, found: 90), .digest,
            .tooLarge(2 << 20), .otherName("x"), .unopened,
        ].map(\.reason)
        #expect(Set(reasons).count == reasons.count)
    }

    @Test func libtpmsFilesAreNamedAsSwtpmNamesThem() {
        #expect(TPMStateFile.logicalName(ofFile: "tpm2-00.permall") == "permall")
        #expect(TPMStateFile.logicalName(ofFile: "tpm2-00.permall.new") == nil)
        #expect(TPMStateFile.logicalName(ofFile: "tpm2-00.") == nil)
        #expect(TPMStateFile.logicalName(ofFile: "clock") == nil)
        #expect(TPMStateFile.fileName("volatilestate") == "tpm2-00.volatilestate")
    }
}
