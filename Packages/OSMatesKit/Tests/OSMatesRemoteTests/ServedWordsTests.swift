import Foundation
import OSMatesDomain
import OSMatesRemoteAPI
import Testing

// osmatesd's words are the document's, so that a client can say each in the person's language.
struct ServedWordsTests {
    private typealias Schemas = Components.Schemas

    @Test func eachIsInTheDocument() {
        #expect(
            words(ServedStep.Event.self) == words(Schemas.ActivityStep.EventPayload.Value1Payload.self))
        #expect(
            words(ServedStep.Action.self).isSubset(of: words(Schemas.ActivityStep.ActionPayload.Value1Payload.self)))
        #expect(
            words(ServedSnapshot.Occasion.Kind.self) == words(Schemas.SnapshotOccasion.KindPayload.Value1Payload.self))
        #expect(words(ServedSummary.StateDetail.Kind.self) == words(Schemas.StateDetail.KindPayload.Value1Payload.self))
        #expect(words(ServedSummary.Place.Kind.self) == words(Schemas.Place.KindPayload.Value1Payload.self))
        #expect(
            words(ServedSettings.Choice.Option.Kind.self) == words(Schemas.SettingChoice.KindPayload.Value1Payload.self)
        )
    }

    private func words<Word: CaseIterable & RawRepresentable<String>>(_ word: Word.Type) -> Set<String> {
        Set(word.allCases.map(\.rawValue))
    }

    @Test func onlyASnapshotNobodyNamedHasAnOccasion() {
        func served(_ name: String, _ origin: SnapshotOrigin) -> ServedSnapshot {
            ServedSnapshot(
                SnapshotDetails(
                    record: SnapshotRecord(
                        name: name, includesMemory: false, origin: origin,
                        hardware: MachineHardware(cpuCount: 2, memorySize: 4 << 30, diskSize: 32 << 30, display: nil)),
                    reclaimableBytes: nil,
                    hasScreen: false))
        }
        let drivers = SnapshotOrigin.beforeDrivers(set: "virtio-win 0.1.302", at: Date(timeIntervalSince1970: 0))
        let taken = served(drivers.automaticName ?? "", drivers)
        #expect(taken.name == nil && taken.occasion == .init(.beforeWindowsDrivers, "virtio-win 0.1.302"))
        let renamed = served("Works", drivers)
        #expect(renamed.name == "Works" && renamed.occasion == nil)
        let asked = served(SnapshotRecord.guestName(account: "root", at: .now), .guest(account: "root"))
        #expect(asked.name == nil && asked.occasion == .init(.askedByAccount, "root"))
        #expect(served("mine", .manual).occasion == nil)
    }
}
