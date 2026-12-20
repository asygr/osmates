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
        case pointer, manifest, pointerPastTheLimit
    }

    @Test(arguments: Signed.allCases, [false, true])
    func aMachineGoesOnPastWhatARemovedMacSigned(_ signed: Signed, _ isParked: Bool) async throws {
        let (a, b, mini) = (Mac("Studio"), Mac("Air"), Mac("Mini"))
        let fake = try await Machines.store(a, b, mini)
        let id = Machines.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        if isParked { _ = try await a.park("box") }
        let last = UInt64(1_790_000_000) + 1 << 32
        var pointer = try Machines.pointer(fake, roamingID)
        pointer.mac = isParked ? nil : try mini.me
        pointer.sequence += 1
        switch signed {
        case .pointer: pointer.sequence = last
        case .pointerPastTheLimit: pointer.sequence = 1 << 62
        case .manifest:
            let place = RoamingTests.key(RoamingObjectKey.manifest(roamingID, pointer.manifest))
            let sealed = try SealedManifest(#require(fake.object(at: place)), digest: pointer.manifest)
            let key = try #require(
                MachineKey(try Machines.storeKey(fake, roamingID, epoch: sealed.epoch, openedBy: mini)))
            var manifest = try sealed.opened(
                manifestKey: key.manifestKey, signerKey: a.device.signingKey.publicKey, last: .max)
            manifest.sequence = last
            let (digest, object) = try manifest.sealed(
                by: RoamingSigner(mini.device), manifestKey: key.manifestKey)
            fake.put(object, at: RoamingTests.key(RoamingObjectKey.manifest(roamingID, digest)))
            pointer.manifest = digest
        }
        fake.put(
            try pointer.signed(by: RoamingSigner(mini.device)).bytes, at: Machines.pointerKey(roamingID))
        _ = try await a.remove(mini)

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
}
