import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// The order in which an index, its mark and the disks' sync are written, and when an index stands for the disks
// (ADR-0260 point 18).
@Suite(.timeLimit(.minutes(1))) struct RoamingIndexesTests {
    final class Files: RoamingIndexFiles {
        private struct State {
            var ran = false
            var writes: [String] = []
            var fails: String?
            var index: RoamingIndex?
            var stamps: [RoamingDiskStamp]?
            var changes: DiskChanges?
        }

        private let state = Mutex(State())
        // The mark's removal waits here.
        let clears = TurnQueue()

        var ran: Bool { state.withLock { $0.ran } }
        var writes: [String] { state.withLock { $0.writes } }
        var index: RoamingIndex? { state.withLock { $0.index } }
        var changes: DiskChanges? { state.withLock { $0.changes } }

        // The marks a worker left at its stop.
        func leave(_ changes: DiskChanges?) {
            state.withLock { $0.changes = changes }
        }

        // What the disks' stamps are from now on.
        func stamp(_ stamps: [RoamingDiskStamp]?) {
            state.withLock { $0.stamps = stamps }
        }

        func fail(_ write: String?) {
            state.withLock { $0.fails = write }
        }

        private func write(_ name: String) throws {
            let fails = state.withLock { state in
                state.writes.append(name)
                return state.fails == name
            }
            if fails { throw ServiceError.storageFailed(FailureReason(name)) }
        }

        func index(of machine: VirtualMachineID) async throws -> RoamingIndex? { index }

        func setIndex(_ index: RoamingIndex?, of machine: VirtualMachineID) async throws {
            try write("index")
            state.withLock { $0.index = index }
        }

        func hasRun(_ machine: VirtualMachineID) async -> Bool { ran }

        func setRun(_ ran: Bool, of machine: VirtualMachineID) async throws {
            if !ran {
                await clears.take()
                clears.pass()
            }
            try write(ran ? "mark" : "clear")
            state.withLock { $0.ran = ran }
        }

        func synchronizeDisks(of machine: VirtualMachineID) async throws {
            try write("sync")
        }

        func stamps(of machine: VirtualMachineID) async -> [RoamingDiskStamp]? { state.withLock { $0.stamps } }

        func changes(of machine: VirtualMachineID) async -> DiskChanges? { changes }

        func removeChanges(of machine: VirtualMachineID) async throws {
            try write("unmark")
            state.withLock { $0.changes = nil }
        }
    }

    let files = Files()
    let machine = VirtualMachineID()
    let index = RoamingIndex(device: "", epoch: 1, sequence: 1, manifest: "", chunkSize: 1, disks: [])

    @Test func theMarkGoesLastAndOnlyForTheDisksOfTheCheckpoint() async throws {
        let indexes = RoamingIndexes(files: files)

        indexes.noteCheckpoint(of: machine, isExact: false)
        try await indexes.setIndex(index, of: machine)
        #expect(files.writes == ["mark", "index"])

        indexes.noteCheckpoint(of: machine, isExact: true)
        try await indexes.setIndex(index, of: machine)
        #expect(files.writes == ["mark", "index", "sync", "index", "clear"] && !files.ran)

        indexes.noteCheckpoint(of: machine, isExact: true)
        try await indexes.noteChange(of: machine)
        try await indexes.setIndex(index, of: machine)
        #expect(files.writes.suffix(4) == ["mark", "unmark", "mark", "index"] && files.ran)

        try await indexes.setIndex(index, of: machine)
        #expect(files.writes.suffix(2) == ["mark", "index"], "no checkpoint of this osmatesd")
    }

    // A start noted while the mark goes doesn't return until it is there again.
    @Test func aRunNotedWhileTheMarkGoesWaitsForIt() async throws {
        let indexes = RoamingIndexes(files: files)
        try await indexes.noteChange(of: machine)
        indexes.noteCheckpoint(of: machine, isExact: true)
        await files.clears.take()
        let (machine, index) = (machine, index)
        let writing = Task { try await indexes.setIndex(index, of: machine) }
        try await eventually { files.writes.last == "index" }
        let began = Mutex(false)

        let start = Task {
            try await indexes.noteChange(of: machine)
            began.withLock { $0 = true }
        }

        try await eventually { indexes.turns.waiting(machine) == 1 || began.withLock { $0 } }
        #expect(!began.withLock { $0 })
        files.clears.pass()
        try await writing.value
        try await start.value
        #expect(files.writes == ["mark", "unmark", "sync", "index", "clear", "mark", "unmark"] && files.ran)
    }

    @Test(arguments: ["sync", "index"]) func aWriteThatFailsLeavesTheMark(_ write: String) async throws {
        let indexes = RoamingIndexes(files: files)
        try await indexes.noteChange(of: machine)
        indexes.noteCheckpoint(of: machine, isExact: true)
        files.fail(write)
        await #expect(throws: ServiceError.storageFailed(FailureReason(write))) {
            try await indexes.setIndex(index, of: machine)
        }
        #expect(files.ran)
    }

    @Test func aReceivedCheckpointsDisksAreMarkedBeforeTheyGoInPlace() async throws {
        let indexes = RoamingIndexes(files: files)
        files.fail("mark")
        await #expect(throws: ServiceError.storageFailed("mark")) {
            try await indexes.replaceDisks(of: machine) { Issue.record("replaced with no mark") }
        }
        files.fail(nil)

        try await indexes.replaceDisks(of: machine) { #expect(files.ran) }
        try await indexes.setIndex(index, of: machine)

        #expect(files.writes == ["mark", "mark", "unmark", "sync", "index", "clear"] && !files.ran)

        try await indexes.replaceDisks(of: machine) { try await indexes.noteChange(of: machine) }
        try await indexes.setIndex(index, of: machine)
        #expect(
            files.writes.suffix(6) == ["mark", "unmark", "mark", "unmark", "mark", "index"] && files.ran,
            "it ran meanwhile")
    }

    static func stamps(_ changed: Int64) -> [RoamingDiskStamp] {
        [RoamingDiskStamp(name: "disk.img", size: 1, file: 7, modified: changed, changed: changed, generation: 3)]
    }

    let stamped = RoamingIndex(
        device: "", epoch: 1, sequence: 1, manifest: "", chunkSize: 1,
        disks: [RoamingManifest.Disk(name: "disk.img", size: 1, chunks: [.zero])])

    // A checkpoint of a machine that didn't run writes the stamps its disks held while the snapshot was taken, and the
    // next one finds its index standing while they are still the disks' and nothing was noted since.
    @Test func theIndexStandsForASnapshotOfDisksWithItsStampsAndNoMark() async throws {
        let indexes = RoamingIndexes(files: files)
        files.stamp(Self.stamps(1))
        indexes.noteCheckpoint(of: machine, isExact: true)
        #expect(await indexes.noteSnapshot(of: machine, stamps: Self.stamps(1)) == nil, "no index yet")
        try await indexes.setIndex(stamped, of: machine)
        #expect(files.index?.stamps == Self.stamps(1) && !files.ran)

        indexes.noteCheckpoint(of: machine, isExact: true)
        #expect(await indexes.noteSnapshot(of: machine, stamps: Self.stamps(1)) == files.index)
        #expect(await indexes.noteSnapshot(of: machine, stamps: Self.stamps(2)) == nil, "another stamp")
        #expect(await indexes.noteSnapshot(of: machine, stamps: nil) == nil, "disks that changed while it was taken")
        try await indexes.setIndex(stamped, of: machine)
        #expect(files.index?.stamps == nil && !files.ran, "no stamp stands for that snapshot")

        indexes.noteCheckpoint(of: machine, isExact: true)
        _ = await indexes.noteSnapshot(of: machine, stamps: Self.stamps(1))
        try await indexes.setIndex(stamped, of: machine)
        indexes.noteCheckpoint(of: machine, isExact: true)
        try await indexes.noteChange(of: machine)
        #expect(await indexes.noteSnapshot(of: machine, stamps: Self.stamps(1)) == nil, "a start noted since the step")
        #expect(await indexes.index(standingFor: machine, stamps: Self.stamps(1)) == nil, "its mark")

        try await indexes.setIndex(stamped, of: machine)
        #expect(files.index?.stamps == nil && files.ran)
        indexes.noteCheckpoint(of: machine, isExact: false)
        #expect(await indexes.noteSnapshot(of: machine, stamps: Self.stamps(1)) == nil, "a running machine")
    }

    // Received disks get the stamps they have once in place; until their index is written the mark keeps the old index
    // from standing for them.
    @Test func aReceivedCheckpointsIndexHasTheStampsOfItsDisks() async throws {
        let indexes = RoamingIndexes(files: files)
        files.stamp(Self.stamps(1))
        indexes.noteCheckpoint(of: machine, isExact: true)
        _ = await indexes.noteSnapshot(of: machine, stamps: Self.stamps(1))
        try await indexes.setIndex(stamped, of: machine)

        try await indexes.replaceDisks(of: machine) { files.stamp(Self.stamps(2)) }
        files.stamp(Self.stamps(1))
        #expect(await indexes.index(standingFor: machine, stamps: Self.stamps(1)) == nil)
        try await indexes.setIndex(stamped, of: machine)

        #expect(files.index?.stamps == Self.stamps(2) && !files.ran)
    }

    static func changes(_ id: UUID = UUID(), stamped changed: Int64?) -> DiskChanges {
        var changes = DiskChanges(id: id, chunkSize: 1 << 16, sizes: [("disk.img", 1)])
        changes.disks[0].marks.mark(0..<1, chunkSize: 1 << 16)
        changes.disks[0].stamp = changed.map { stamps($0)[0] }
        return changes
    }

    // A start on the engine goes on from no marks under the index's ID where the index stands for the disks, else from
    // the marks the last run left while the disks are as it left them, else from none under a new ID; and it takes the
    // file away with the mark (ADR-0260 point 18).
    @Test func aStartGoesOnFromTheMarksThatHoldEveryChangeSinceTheIndex() async throws {
        let indexes = RoamingIndexes(files: files)
        files.stamp(Self.stamps(1))
        indexes.noteCheckpoint(of: machine, isExact: true)
        _ = await indexes.noteSnapshot(of: machine, stamps: Self.stamps(1))
        try await indexes.setIndex(stamped, of: machine)
        let named = try #require(files.index?.changes)
        let left = Self.changes(stamped: 1)
        files.leave(left)

        let first = try #require(try await indexes.noteStart(of: machine, chunkSize: 1 << 16))
        #expect(first.id == named && first.disks.allSatisfy { $0.marks.marked == 0 && $0.stamp == nil })
        #expect(files.ran && files.changes == nil && files.writes.suffix(2) == ["mark", "unmark"])

        files.leave(left)
        let second = try #require(try await indexes.noteStart(of: machine, chunkSize: 1 << 16))
        #expect(second == left.unstamped, "the run's own, since the index no longer stands")

        files.leave(Self.changes(stamped: 2))
        let third = try #require(try await indexes.noteStart(of: machine, chunkSize: 1 << 16))
        #expect(third.id != named && third.id != left.id && third.disks.map(\.marks.marked) == [0])
        #expect(third.disks.map(\.name) == ["disk.img"] && third.chunkSize == 1 << 16)

        files.stamp(nil)
        #expect(try await indexes.noteStart(of: machine, chunkSize: 1 << 16) == nil, "a disk without a stamp")
    }

    // A stopped machine's checkpoint takes the marks its last run left only while each disk has the stamp they hold.
    @Test func theMarksALastRunLeftStandOnlyForTheirStamps() async throws {
        let indexes = RoamingIndexes(files: files)
        let left = Self.changes(stamped: 1)
        files.leave(left)
        #expect(await indexes.changes(standingFor: machine, stamps: Self.stamps(1)) == left)
        #expect(await indexes.changes(standingFor: machine, stamps: Self.stamps(2)) == nil)
        #expect(await indexes.changes(standingFor: machine, stamps: nil) == nil)
        try await indexes.noteChange(of: machine)
        #expect(await indexes.changes(standingFor: machine, stamps: Self.stamps(1)) == nil, "a change takes them away")
    }

    // An index of disks exactly its checkpoint's names new marks; any other keeps those of its snapshot.
    @Test func onlyAnExactIndexNamesNewMarks() async throws {
        let indexes = RoamingIndexes(files: files)
        let marks = UUID()
        var index = stamped
        index.changes = marks
        try await indexes.noteChange(of: machine)
        indexes.noteCheckpoint(of: machine, isExact: false)
        try await indexes.setIndex(index, of: machine)
        #expect(files.index?.changes == marks)

        indexes.noteCheckpoint(of: machine, isExact: true)
        try await indexes.setIndex(index, of: machine)
        #expect(files.index?.changes != marks && files.index?.changes != nil)
    }
}
