import Foundation
import OSMatesDomain
import OSMatesStorage
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// What a Mac's disks are to its index after its osmatesd stopped, or its power went, before any one write of the index
// and its mark, over the real files: the next move back has each byte of the checkpoint, also one that took its index's
// chunks and read no disk (ADR-0260 point 18).
// The disks' stamps alone keep that true as well, so a wrong order of the writes doesn't show here.
extension RoamingLibraryTests {
    // The bundle's files, which stop their Mac before one write: that one never returns, so nothing after it happens.
    final class StoppingFiles: RoamingBundleFiles {
        private struct State {
            var stop: Int?
            var writes: [String] = []
        }

        private let files: FileRoamingBundleFiles
        private let bundle: @Sendable (VirtualMachineID) -> MachineBundle
        // Each disk as it was last synced.
        private let synced: URL
        private let state = Mutex(State())
        let stops = CountWatch()
        private let never = AsyncStream<Void>.makeStream()

        init(_ store: FileMachineStore, synced: URL) {
            files = FileRoamingBundleFiles(store: store, flush: RoamingLibraryTests.noFlush)
            bundle = { store.bundle(for: $0) }
            self.synced = synced
        }

        var writes: [String] { state.withLock { $0.writes } }

        // From now on, before so many more writes.
        func stop(after writes: Int) {
            state.withLock { $0 = State(stop: writes) }
        }

        private func write(_ name: String) async {
            let stops = state.withLock { state in
                state.writes.append(name)
                return state.stop.map { state.writes.count > $0 } ?? false
            }
            guard stops else { return }
            self.stops.add()
            for await _ in never.stream {}
        }

        static let disks = ["disk.img", "disk-2.img"]

        func keepSynced(_ machine: VirtualMachineID) throws {
            try FileManager.default.createDirectory(at: synced, withIntermediateDirectories: true)
            for name in Self.disks {
                try Self.replace(synced.appending(path: name), with: bundle(machine).url.appending(path: name))
            }
        }

        func putBackSynced(_ names: [String], _ machine: VirtualMachineID) throws {
            for name in names {
                try Self.replace(bundle(machine).url.appending(path: name), with: synced.appending(path: name))
            }
        }

        private static func replace(_ file: URL, with other: URL) throws {
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.copyItem(at: other, to: file)
        }

        func open(_ snapshot: UUID, of machine: VirtualMachineID) async throws -> any OpenedRoamingSnapshot {
            try await files.open(snapshot, of: machine)
        }

        func stage(_ snapshot: UUID, of machine: VirtualMachineID, disks: [RoamingDiskSize]) async throws
            -> any StagedRoamingSnapshot
        {
            try await files.stage(snapshot, of: machine, disks: disks)
        }

        func createBundle(_ configuration: MachineConfiguration, disks: [RoamingDiskSize], volume: String?) async throws
        {
            try await files.createBundle(configuration, disks: disks, volume: volume)
        }

        func index(of machine: VirtualMachineID) async throws -> RoamingIndex? {
            try await files.index(of: machine)
        }

        func setIndex(_ index: RoamingIndex?, of machine: VirtualMachineID) async throws {
            await write("index")
            try await files.setIndex(index, of: machine)
        }

        func hasRun(_ machine: VirtualMachineID) async -> Bool {
            await files.hasRun(machine)
        }

        func setRun(_ ran: Bool, of machine: VirtualMachineID) async throws {
            await write(ran ? "mark" : "clear")
            try await files.setRun(ran, of: machine)
        }

        func synchronizeDisks(of machine: VirtualMachineID) async throws {
            await write("sync")
            try await files.synchronizeDisks(of: machine)
            try keepSynced(machine)
        }

        func stamps(of machine: VirtualMachineID) async -> [RoamingDiskStamp]? {
            await files.stamps(of: machine)
        }

        func changes(of machine: VirtualMachineID) async -> DiskChanges? {
            await files.changes(of: machine)
        }

        func removeChanges(of machine: VirtualMachineID) async throws {
            await write("unmark")
            try await files.removeChanges(of: machine)
        }
    }

    // What the stop takes from the disks: nothing, what no sync wrote, or the second disk of two that replace the old
    // ones one after the other.
    enum Loss: CaseIterable {
        case nothing, power, secondDisk

        var disks: [String] {
            switch self {
            case .nothing: []
            case .power: StoppingFiles.disks
            case .secondDisk: ["disk-2.img"]
            }
        }
    }

    // What writes the index: an enable of a running machine, a move here over this Mac's old disks, or a checkpoint
    // after a run that was turned off by force.
    enum Writer: CaseIterable {
        case runningEnable, move, checkpoint
    }

    private static func filled(_ byte: UInt8) -> Data {
        Data(repeating: byte, count: chunk)
    }

    func guest(_ place: Place, writes byte: UInt8, at chunk: Int, _ machine: VirtualMachineID) throws {
        let bundle = place.store.bundle(for: machine)
        for disk in StoppingFiles.disks {
            try write(Self.filled(byte), to: bundle.url.appending(path: disk), at: UInt64(chunk * Self.chunk))
        }
    }

    static func force(_ fake: FakeS3, _ roamingID: String, to place: Place) async throws {
        let pointer = try RoamingMachineTests.pointer(fake, roamingID)
        _ = try await place.mac.moveHere(
            roamingID, force: RoamingPointer.Force(mac: try #require(pointer.mac), sequence: pointer.sequence))
        await place.roaming.historiesEnded()
    }

    func run(_ place: Place, _ machine: VirtualMachineID, _ control: FakeMachineControl) async throws {
        let bundle = place.store.bundle(for: machine)
        control.copiesDisks = { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for disk in StoppingFiles.disks
            where FileManager.default.fileExists(atPath: bundle.url.appending(path: disk).path) {
                try FileManager.default.copyItem(
                    at: bundle.url.appending(path: disk), to: folder.appending(path: disk))
            }
        }
        _ = try await place.supervisor.startMachine(named: "win")
        _ = try await place.supervisor.checkIn(machine, worker: FakeWorkerLauncher.firstWorker, control: control)
        try await place.supervisor.report(.running, detail: nil, for: machine)
        // The start took the disk's real size, less than a machine may have.
        var configuration = try await place.machine("win")
        configuration.diskSize = 64 << 30
        try await place.store.update(configuration)
    }

    // A stop's loss is the disks put back as they last synced, so a real flush shows nothing here.
    static let noFlush: @Sendable (Int32) -> Int32 = { _ in 0 }

    @Test(arguments: Writer.allCases, Loss.allCases)
    func aMoveBackHasTheCheckpointWhereverTheIndexStopped(_ writer: Writer, _ loss: Loss) async throws {
        var stop = 0
        while try await movesBack(writer, loss, stop: stop) {
            stop += 1
        }
        #expect(stop > 1, "\(writer) wrote its index in \(stop) writes")
    }

    // False once the whole write ended before its stop.
    private func movesBack(_ writer: Writer, _ loss: Loss, stop: Int) async throws -> Bool {
        let name = "\(writer)-\(loss)-\(stop)"
        var kept: StoppingFiles?
        let a = await place("Studio-\(name)") { store in
            let files = StoppingFiles(store, synced: self.root.appending(path: "Synced-\(name)"))
            kept = files
            return files
        }
        let files = try #require(kept)
        let (b, bFiles) = try await readingPlace("Air-\(name)", flush: Self.noFlush)
        let fake = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        try files.keepSynced(machine)
        let control = FakeMachineControl()

        let request: Task<Void, any Error>
        if writer == .runningEnable {
            try await run(a, machine, control)
            files.stop(after: stop)
            request = Task { _ = try await a.mac.enable("win") }
        } else {
            let roamingID = try await a.mac.enable("win").roamingID
            await a.roaming.historiesEnded()
            if writer == .move {
                // Chunk 7 is a hole in this Mac's index, and data on the disks that the move puts in place.
                try await Self.force(fake, roamingID, to: b)
                try guest(b, writes: 9, at: 7, machine)
                _ = try await b.mac.checkpoint("win")
                await b.roaming.historiesEnded()
                files.stop(after: stop)
                request = Task { try await Self.force(fake, roamingID, to: a) }
            } else {
                try await run(a, machine, control)
                try guest(a, writes: 7, at: 5, machine)
                try await a.supervisor.report(.stopped, detail: "Turned off by force.", for: machine)
                a.launcher.exit(FakeWorkerLauncher.firstWorker)
                files.stop(after: stop)
                request = Task { _ = try await a.mac.checkpoint("win") }
            }
        }
        defer { request.cancel() }
        let ended = Task {
            _ = await request.result
            files.stops.add()
        }
        #expect(await files.stops.until { $0 > 0 })
        let stopped = files.writes.count > stop
        if !stopped {
            await ended.value
            try await request.value
            await a.roaming.historiesEnded()
        }
        let roamingID = try #require(try await a.machine("win").roaming?.roamingID)

        // The guest of an enable that stopped runs on without osmatesd, and is turned off by force.
        if writer == .runningEnable { try guest(a, writes: 7, at: 5, machine) }
        try files.putBackSynced(loss.disks, machine)
        let back = await place("Studio-\(name)", after: a) {
            FileRoamingBundleFiles(store: $0, flush: Self.noFlush)
        }
        try await Self.force(fake, roamingID, to: b)
        try guest(b, writes: 0, at: 7, machine)
        try guest(b, writes: 4, at: 2, machine)
        _ = try await b.mac.checkpoint("win")
        await b.roaming.historiesEnded()
        let read = bFiles.diskReads
        _ = try await b.mac.checkpoint("win")
        await b.roaming.historiesEnded()
        #expect(bFiles.diskReads == read)
        try await Self.force(fake, roamingID, to: back)

        for disk in StoppingFiles.disks {
            let (here, there) = (a.store.bundle(for: machine).url, b.store.bundle(for: machine).url)
            let same = try Data(contentsOf: here.appending(path: disk)) == Data(contentsOf: there.appending(path: disk))
            #expect(same, "\(disk), stopped before write \(stop) of \(files.writes)")
        }
        return stopped
    }

    // A Virtualization.framework machine that couldn't be stopped as it started runs until its worker ends (ADR-0078).
    @Test func aCheckpointWhileTheWorkerStillEndsKeepsTheMark() async throws {
        let a = await place("Studio")
        _ = try await RoamingMachineTests.store(a.mac)
        let machine = try await windows("win", on: a).id
        _ = try await a.mac.enable("win")
        await a.roaming.historiesEnded()
        let mark = a.store.bundle(for: machine).roamingRun
        try await run(a, machine, FakeMachineControl())
        try await a.supervisor.report(.failed, detail: "No network", endsWorker: true, for: machine)

        _ = try await a.mac.checkpoint("win")
        await a.roaming.historiesEnded()
        #expect(FileManager.default.fileExists(atPath: mark.path))

        a.launcher.exit(FakeWorkerLauncher.firstWorker)
        _ = try await a.mac.checkpoint("win")
        #expect(!FileManager.default.fileExists(atPath: mark.path))
    }

    // An undo of an agent's session reads the machine, then waits on a lease before it reverts: `roam enable` may land
    // in between, and the revert's disks then differ from the enable's index.
    @Test func aRevertOverAnEnableThatLandedSinceItsReadMarksTheDisks() async throws {
        let (a, b) = (await place("Studio"), await place("Air"))
        let fake = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        try guest(a, writes: 3, at: 4, machine)
        _ = try await a.supervisor.createSnapshot(of: "win", named: "before", includingMemory: false, force: false)
        let snapshot = try #require(try await a.supervisor.snapshotRecords(of: "win").first { $0.name == "before" })
        try guest(a, writes: 6, at: 4, machine)
        let read = try await a.machine("win")
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()

        _ = try await a.supervisor.revert(read, to: snapshot)

        try await Self.force(fake, roamingID, to: b)
        try guest(b, writes: 4, at: 2, machine)
        _ = try await b.mac.checkpoint("win")
        await b.roaming.historiesEnded()
        try await Self.force(fake, roamingID, to: a)
        for disk in StoppingFiles.disks {
            let (here, there) = (a.store.bundle(for: machine).url, b.store.bundle(for: machine).url)
            #expect(try Data(contentsOf: here.appending(path: disk)) == Data(contentsOf: there.appending(path: disk)))
        }
    }

    func addSecondDisk(to machine: VirtualMachineID, on place: Place) async throws {
        let bundle = place.store.bundle(for: machine)
        try FileManager.default.copyItem(at: bundle.rootDisk, to: bundle.dataDisk(2))
        var configuration = try await place.machine("win")
        configuration.dataDisks = [
            DataDisk(file: "disk-2.img", size: UInt64(16 * Self.chunk), from: "import")
        ]
        try await place.store.update(configuration)
    }
}
