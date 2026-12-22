import Foundation
import OSMatesDomain
import OSMatesStorage
import OSMatesTesting
import Testing

@testable import OSMatesApplication

// A checkpoint after a run on the engine reads only the chunks the worker's marks name, and every so often reads all
// and compares; a chunk the marks missed is then sent as read. Over the real files, with the marks osmatesd hands the
// worker and the file it leaves at its stop, each checkpoint moved to another Mac and its disks compared byte by byte
// (ADR-0260 point 18).
extension RoamingLibraryTests {
    static let chunksOfBothDisks = 2 * 16

    // What the engine's worker marks of the marks osmatesd handed it once the guest wrote `byte` at `chunks`, and at
    // `missing` unmarked, beside the chunks of `earlier` the run wrote before.
    func workerMarks(
        _ place: Place, _ machine: VirtualMachineID, writing byte: UInt8, at chunks: [Int], missing: [Int] = [],
        earlier: [Int] = []
    ) async throws -> DiskChangeTracking {
        let worker = FakeWorkerLauncher.firstWorker
        var tracking = try #require(try await place.supervisor.diskChanges(worker: worker, for: machine))
        for chunk in chunks + missing {
            try guest(place, writes: byte, at: chunk, machine)
        }
        for index in tracking.changes.disks.indices {
            for chunk in earlier + chunks {
                let offset = UInt64(chunk * Self.chunk)
                tracking.changes.disks[index].marks.mark(offset..<offset + 1, chunkSize: tracking.changes.chunkSize)
            }
        }
        return tracking
    }

    // The worker's marks then, which it leaves stamped once its disks closed at a clean stop.
    func workerStops(
        _ place: Place, _ machine: VirtualMachineID, writing byte: UInt8, at chunks: [Int], missing: [Int] = [],
        earlier: [Int] = []
    ) async throws {
        var tracking = try await workerMarks(
            place, machine, writing: byte, at: chunks, missing: missing, earlier: earlier)
        let files = FileDiskChangeFiles()
        for index in tracking.changes.disks.indices {
            let image = tracking.image(of: tracking.changes.disks[index].name)
            tracking.changes.disks[index].stamp = files.stamp(of: image)
        }
        try files.save(tracking.changes, to: tracking.file)
        try await place.supervisor.report(.stopped, detail: nil, for: machine)
        place.launcher.exit(FakeWorkerLauncher.firstWorker)
    }

    func logs(_ place: Place, _ comparison: (machine: String, sequence: UInt64)) -> Bool {
        let opening = RoamingMarksComparison.opening(machine: comparison.machine, sequence: comparison.sequence)
        return place.mac.logged.withLock { $0.contains { $0.hasPrefix(opening) } }
    }

    func checkpoint(_ place: Place, reading files: ReadingFiles) async throws -> Int {
        let read = files.diskReads
        _ = try await place.mac.checkpoint("win")
        await place.roaming.historiesEnded()
        return files.diskReads - read
    }

    func misses(_ place: Place) -> [RoamingMarksMiss] {
        place.mac.audit.notes.compactMap { if case .roamingMarksMissed(let miss) = $0 { miss } else { nil } }
    }

    // Each of two runs leaves marks that the next checkpoint reads alone, the second on the first's unread chunks, and
    // the third's checkpoint reads every chunk to compare, which the log says found every change.
    @Test func aCheckpointAfterARunReadsOnlyTheChunksItsMarksNameAndEveryThirdCompares() async throws {
        let (a, files) = try await readingPlace("Studio", comparesMarksEvery: 3)
        let b = await place("Air")
        let fake = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()
        let control = FakeMachineControl()

        try await run(a, machine, control)
        try await workerStops(a, machine, writing: 7, at: [3, 9])
        #expect(try await checkpoint(a, reading: files) == 4, "chunks 3 and 9 of each disk")
        try await run(a, machine, control)
        try await workerStops(a, machine, writing: 8, at: [12])
        #expect(try await checkpoint(a, reading: files) == 2)
        #expect(!logs(a, ("win", 3)))
        try await run(a, machine, control)
        try await workerStops(a, machine, writing: 9, at: [1])
        #expect(try await checkpoint(a, reading: files) == Self.chunksOfBothDisks)
        #expect(logs(a, ("win", 4)))
        #expect(misses(a).isEmpty)

        try await Self.force(fake, roamingID, to: b)
        try sameDisks(a, b, machine)
    }

    // A running checkpoint reads the chunks the worker had marked as the disks were cloned, and its index names the
    // marks that go on growing, which the checkpoint after the stop reads, those of before it among them.
    @Test func aRunningCheckpointReadsWhatTheWorkersMarksNamedAtItsClones() async throws {
        let (a, files) = try await readingPlace("Studio", comparesMarksEvery: 3)
        let b = await place("Air")
        let fake = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()
        let control = FakeMachineControl()

        try await run(a, machine, control)
        control.changesAtSnapshot = try await workerMarks(a, machine, writing: 7, at: [3]).changes
        #expect(try await checkpoint(a, reading: files) == 2, "chunk 3 of each disk")
        try await workerStops(a, machine, writing: 8, at: [9], earlier: [3])
        #expect(try await checkpoint(a, reading: files) == 4, "chunks 3 and 9 of each disk")
        #expect(misses(a).isEmpty)

        try await Self.force(fake, roamingID, to: b)
        try sameDisks(a, b, machine)
    }

    // A received checkpoint's index names new marks, which the first run after the move begins.
    @Test func aRunAfterAMoveHereMarksFromTheReceivedIndex() async throws {
        let a = await place("Studio")
        let (b, files) = try await readingPlace("Air", comparesMarksEvery: 2)
        _ = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        let roamingID = try await a.mac.enable("win").roamingID
        _ = try await a.mac.park("win")
        _ = try await b.mac.moveHere(roamingID)
        await b.roaming.historiesEnded()

        try await run(b, machine, FakeMachineControl())
        try await workerStops(b, machine, writing: 7, at: [5])
        #expect(try await checkpoint(b, reading: files) == 2)
        _ = try await b.mac.park("win")
        _ = try await a.mac.moveHere(roamingID)
        await a.roaming.historiesEnded()
        try sameDisks(a, b, machine)
    }

    // A chunk the marks left out stays as the last checkpoint had it until the next comparison, which sends it as read
    // and leaves this build's marks unused for the machine.
    @Test func aChunkTheMarksMissedIsFoundByTheNextComparisonAndSentAsRead() async throws {
        let (a, files) = try await readingPlace("Studio", comparesMarksEvery: 2)
        let b = await place("Air")
        let fake = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()
        let control = FakeMachineControl()
        try await run(a, machine, control)
        try await workerStops(a, machine, writing: 7, at: [9], missing: [3])
        #expect(try await checkpoint(a, reading: files) == 2)
        #expect(misses(a).isEmpty)

        try await run(a, machine, control)
        try await workerStops(a, machine, writing: 8, at: [9])
        #expect(try await checkpoint(a, reading: files) == Self.chunksOfBothDisks)

        let miss = try #require(misses(a).first)
        #expect(misses(a).count == 1)
        #expect(miss.chunks == ["disk.img": [3], "disk-2.img": [3]] && miss.sequence == 3 && miss.build == "1.0.0")
        #expect(miss.stale == 2...2, "the checkpoint that kept chunk 3 unread")
        #expect(
            a.mac.logged.withLock {
                $0.contains {
                    $0.contains("found chunks changed that the engine's marks")
                        && $0.contains("Its checkpoint 2 kept them unread")
                }
            })
        #expect(!logs(a, ("win", 3)))
        #expect(a.mac.records.all.first?.machine(roamingID)?.marksMissed == "1.0.0")
        try await Self.force(fake, roamingID, to: b)
        try sameDisks(a, b, machine)
    }

    // After a miss this build hands no marks for the machine, and its checkpoints read every chunk.
    @Test func aBuildWhoseMarksMissedHandsNoneAgain() async throws {
        let (a, files) = try await readingPlace("Studio")
        _ = try await RoamingMachineTests.store(a.mac, place("Air").mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        _ = try await a.mac.enable("win")
        await a.roaming.historiesEnded()
        let control = FakeMachineControl()
        try await run(a, machine, control)
        try await workerStops(a, machine, writing: 7, at: [9], missing: [3])
        _ = try await checkpoint(a, reading: files)
        #expect(misses(a).count == 1)
        #expect(misses(a).first?.stale == nil, "the checkpoint before compared too")

        try await run(a, machine, control)
        #expect(try await a.supervisor.diskChanges(worker: FakeWorkerLauncher.firstWorker, for: machine) == nil)
        try guest(a, writes: 8, at: 9, machine)
        try await a.supervisor.report(.stopped, detail: nil, for: machine)
        a.launcher.exit(FakeWorkerLauncher.firstWorker)
        #expect(try await checkpoint(a, reading: files) == Self.chunksOfBothDisks)
        #expect(misses(a).count == 1)
    }

    enum Unclean: CaseIterable {
        case crash, revert, growth
    }

    // A run that leaves no marks, or a change after the stop, has the next checkpoint read every chunk, and the next
    // run begin new marks.
    @Test(arguments: Unclean.allCases) func marksThatDontCoverEveryChangeAreVoid(_ unclean: Unclean) async throws {
        let (a, files) = try await readingPlace("Studio", comparesMarksEvery: 7)
        let b = await place("Air")
        let fake = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        var configuration = try await a.machine("win")
        configuration.diskSize = MachineConfiguration.minimumDiskSize
        try await a.store.update(configuration)
        _ = try await a.supervisor.createSnapshot(of: "win", named: "before", includingMemory: false, force: false)
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()
        let control = FakeMachineControl()
        try await run(a, machine, control)
        let handed = try #require(
            try await a.supervisor.diskChanges(worker: FakeWorkerLauncher.firstWorker, for: machine))
        let bundle = a.store.bundle(for: machine)

        switch unclean {
        case .crash:
            // A clean run leaves its marks, which the next start takes away before that run is turned off.
            try await workerStops(a, machine, writing: 6, at: [5])
            #expect(FileManager.default.fileExists(atPath: bundle.roamingChanges.path))
            try await run(a, machine, control)
            try guest(a, writes: 7, at: 9, machine)
            try await a.supervisor.report(.stopped, detail: "Turned off by force.", for: machine)
            a.launcher.exit(FakeWorkerLauncher.firstWorker)
        case .revert:
            try await workerStops(a, machine, writing: 7, at: [9])
            _ = try await a.supervisor.revert("win", to: "before")
        case .growth:
            try await workerStops(a, machine, writing: 7, at: [9])
            configuration = try await a.machine("win")
            configuration.diskSize = MachineConfiguration.minimumDiskSize
            try await a.store.update(configuration)
            _ = try await a.supervisor.growDisk(
                named: "win", to: MachineConfiguration.minimumDiskSize + (1 << 20), job: JobID()
            ) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: bundle.roamingChanges.path))
        let read = try await checkpoint(a, reading: files)
        #expect(read >= Self.chunksOfBothDisks)

        try await run(a, machine, control)
        let next = try #require(
            try await a.supervisor.diskChanges(worker: FakeWorkerLauncher.firstWorker, for: machine))
        #expect(next.changes.id != handed.changes.id && next.changes.disks.allSatisfy { $0.marks.marked == 0 })
        try await a.supervisor.report(.stopped, detail: "Turned off by force.", for: machine)
        a.launcher.exit(FakeWorkerLauncher.firstWorker)
        guard unclean != .growth else { return }
        try await Self.force(fake, roamingID, to: b)
        try sameDisks(a, b, machine)
    }

    // Linux on the Virtualization framework has no marks, and the start takes away any a run left.
    @Test func aRunOnTheFrameworkHandsNoMarks() async throws {
        let (a, _) = try await readingPlace("Studio")
        _ = try await RoamingMachineTests.store(a.mac, place("Air").mac)
        let machine = MachineConfiguration(
            name: "deb", operatingSystem: .linux, cpuCount: 2, memorySize: 4 << 30, diskSize: 64 << 30,
            network: .nat(macAddress: MACAddress.randomLocallyAdministered()), account: GuestAccount(user: "me"))
        #expect(machine.engine == .virtualization)
        let staging = try await a.store.stage(machine)
        let loader = SyntheticDisk.fat(sectors: 8 << 11, kind: .fat12, files: [SyntheticDisk.arm64Loader]).bytes
        try SyntheticDisk.gpt(
            size: 16 << 20,
            partitions: [SyntheticDisk.Partition(type: PartitionType.efiSystem, start: 2048, volume: loader)]
        ).write(to: staging.rootDisk)
        try await a.store.commitStaged(machine.id)
        _ = try await a.mac.enable("deb")
        await a.roaming.historiesEnded()
        let bundle = a.store.bundle(for: machine.id)
        try FileDiskChangeFiles().save(
            DiskChanges(id: UUID(), chunkSize: Self.chunk, sizes: [("disk.img", 16 << 20)]),
            to: bundle.roamingChanges)

        _ = try await a.supervisor.startMachine(named: "deb")
        _ = try await a.supervisor.checkIn(
            machine.id, worker: FakeWorkerLauncher.firstWorker, control: FakeMachineControl())

        #expect(try await a.supervisor.diskChanges(worker: FakeWorkerLauncher.firstWorker, for: machine.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: bundle.roamingChanges.path))
    }
}
