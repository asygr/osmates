import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

// The machine key's tpmKey and the associated data of ADR-0260 point 14.
@Suite struct MachineKeyTests {
    // RFC 5869's HKDF, by Python's hmac and hashlib.
    @Test func theTPMKeyIsFixedByItsLabel() throws {
        let key = try #require(MachineKey(Data((0..<32).map { UInt8($0) })))
        #expect(
            key.tpmKey.withUnsafeBytes { Data($0).hexText }
                == "d49b70310143657d9868b8b68eef0f3bb46c5f8cb89798f316828cbb2c1a2066")
        #expect(MachineKey(Data(count: 31)) == nil)
        #expect(MachineKey(Data(count: 33)) == nil)
        #expect(MachineKey.make().count == 32)
        #expect(MachineKey.make() != MachineKey.make())
    }

    @Test func associatedDataPutsEachFieldAfterItsLength() {
        #expect(
            AssociatedData.joined([Data("ab".utf8), Data(), Data([1])]).hexText == "000000026162000000000000000101")
    }
}
