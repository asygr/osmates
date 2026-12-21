import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesImages

// A Mac about to be removed signs what it wants at the highest sequence the others take. The machine goes on past it:
// every write after fits, and every Mac takes it (ADR-0260 point 6).
@Suite(.timeLimit(.minutes(1))) struct RoamingSequenceTests {
    typealias Mac = RoamingTests.Mac
    typealias Machines = RoamingMachineTests

    enum Signed: CaseIterable {
        case pointer, manifest, manifestOfAMacInTheStore, pointerPastTheLimit
    }

    @Test(arguments: Signed.allCases, [false, true])
    func aMachineGoesOnPastWhatARemovedMacSigned(_ signed: Signed, _ isParked: Bool) async throws {
        let (a, b, mini) = (Mac("Studio"), Mac("Air"), Mac("Mini"))
        let fake = try await Machines.store(a, b, mini)
        let id = Machines.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        if isParked { _ = try await a.park("box") }
        var pointer = try Machines.pointer(fake, roamingID)
        pointer.mac = isParked ? nil : try mini.me
        pointer.sequence += 1
        switch signed {
        case .pointer: pointer.sequence = Self.last
        case .pointerPastTheLimit: pointer.sequence = 1 << 62
        case .manifest, .manifestOfAMacInTheStore:
            pointer.manifest = try Self.manifestAtTheLimit(fake, pointer, of: a, signedBy: mini)
        }
        fake.put(
            try pointer.signed(by: RoamingSigner(mini.device)).bytes, at: Machines.pointerKey(roamingID))
        if signed != .manifestOfAMacInTheStore { _ = try await a.remove(mini) }

        _ = try await a.moveHere(roamingID, force: try await a.status().first?.forced)
        a.library.change(id) { $0.disks["disk.img"] = Machines.disk([2]) }
        _ = try await a.checkpoint("box")
        _ = try await a.park("box")
        for mac in [a, b] { mac.clock.advance(by: .seconds(10)) }
        #expect(try await b.moveHere(roamingID).place == .thisMac)

        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == Machines.disk([2]).bytes)
        _ = try await b.checkpoint("box")
        a.clock.advance(by: .seconds(10))
        #expect(try await a.status().map(\.place) == [.anotherMac])
    }

    // Over an older pointer, which Studio answers or makes again once it is gone. The removal records both as it finds
    // them, the manifest unread: it may be gone until then.
    @Test(arguments: [false, true], [false, true])
    func aManifestThatARemovedMacSignedAboveItsPointerCountsForNothing(_ isHidden: Bool, _ isDeleted: Bool)
        async throws
    {
        let (a, b, mini) = (Mac("Studio"), Mac("Air"), Mac("Mini"))
        let fake = try await Machines.store(a, b, mini)
        let id = Machines.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()
        var pointer = try Machines.pointer(fake, roamingID)
        pointer.mac = nil
        pointer.sequence -= 1
        pointer.manifest = try Self.manifestAtTheLimit(fake, pointer, of: a, signedBy: mini)
        fake.put(
            try pointer.signed(by: RoamingSigner(mini.device)).bytes, at: Machines.pointerKey(roamingID))
        let key = RoamingTests.key(RoamingObjectKey.manifest(roamingID, pointer.manifest))
        let manifest = try #require(fake.object(at: key))
        if isHidden { fake.delete(at: key) }
        _ = try await a.remove(mini)
        fake.put(manifest, at: key)
        if isDeleted {
            fake.delete(at: Machines.pointerKey(roamingID))
            _ = try await a.enable("box")
        }

        a.library.change(id) { $0.disks["disk.img"] = Machines.disk([2]) }
        _ = try await a.park("box")

        #expect(try await b.moveHere(roamingID).place == .thisMac)
        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == Machines.disk([2]).bytes)
    }

    // The highest sequence the Macs take at the tests' date.
    private static let last = UInt64(1_790_000_000) + 1 << 32

    private static func manifestAtTheLimit(
        _ fake: FakeS3, _ pointer: RoamingPointer, of mac: Mac, signedBy signer: Mac
    ) throws -> String {
        let place = RoamingTests.key(RoamingObjectKey.manifest(pointer.roamingID, pointer.manifest))
        let sealed = try SealedManifest(#require(fake.object(at: place)), digest: pointer.manifest)
        let key = try #require(
            MachineKey(try Machines.storeKey(fake, pointer.roamingID, epoch: sealed.epoch, openedBy: signer)))
        var manifest = try sealed.opened(
            manifestKey: key.manifestKey, signerKey: mac.device.signingKey.publicKey, last: .max)
        manifest.sequence = last
        let (digest, object) = try manifest.sealed(by: RoamingSigner(signer.device), manifestKey: key.manifestKey)
        fake.put(object, at: RoamingTests.key(RoamingObjectKey.manifest(pointer.roamingID, digest)))
        return digest
    }
}
