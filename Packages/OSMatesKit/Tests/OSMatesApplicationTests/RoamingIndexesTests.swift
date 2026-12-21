import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// The order in which an index, its mark and the disks' sync are written (ADR-0260 point 18).
@Suite(.timeLimit(.minutes(1))) struct RoamingIndexesTests {
    final class Files: RoamingIndexFiles {
        private let state = Mutex((ran: false, writes: [String](), fails: String?.none))
        // The mark's removal waits here.
        let clears = TurnQueue()

        var ran: Bool { state.withLock { $0.ran } }
        var writes: [String] { state.withLock { $0.writes } }

        func fail(_ write: String?) {
            state.withLock { $0.fails = write }
        }

        private func write(_ name: String) throws {
            let fails = state.withLock { state in
                state.writes.append(name)
                return state.fails == name
            }
            if fails { throw ServiceError.storageFailed(name) }
        }

        func index(of machine: VirtualMachineID) async throws -> RoamingIndex? { nil }

        func setIndex(_ index: RoamingIndex?, of machine: VirtualMachineID) async throws {
            try write("index")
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
        #expect(files.writes.suffix(3) == ["mark", "mark", "index"] && files.ran)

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
        #expect(files.writes == ["mark", "sync", "index", "clear", "mark"] && files.ran)
    }

    @Test(arguments: ["sync", "index"]) func aWriteThatFailsLeavesTheMark(_ write: String) async throws {
        let indexes = RoamingIndexes(files: files)
        try await indexes.noteChange(of: machine)
        indexes.noteCheckpoint(of: machine, isExact: true)
        files.fail(write)
        await #expect(throws: ServiceError.storageFailed(write)) { try await indexes.setIndex(index, of: machine) }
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

        #expect(files.writes == ["mark", "mark", "sync", "index", "clear"] && !files.ran)

        try await indexes.replaceDisks(of: machine) { try await indexes.noteChange(of: machine) }
        try await indexes.setIndex(index, of: machine)
        #expect(files.writes.suffix(4) == ["mark", "mark", "mark", "index"] && files.ran, "it ran meanwhile")
    }
}
