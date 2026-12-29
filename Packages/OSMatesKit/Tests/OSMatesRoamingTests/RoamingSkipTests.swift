import Darwin
import Foundation
import OSMatesDomain
import OSMatesStorage
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// A checkpoint of disks that nothing changed since the last checkpoint sent or received takes that index's chunks and
// reads no disk; any change since has it read them all. Over the real files, each checkpoint then moved to another Mac
// and its disks compared byte by byte (ADR-0260 point 18).
extension RoamingLibraryTests {
    // The bundle's files, counting the reads of a checkpoint's disks and of a move's seed, with a write that lands
    // just before a given read of the disks' stamps or as a move's seed is staged.
    final class ReadingFiles: RoamingBundleFiles {
        private let files: FileRoamingBundleFiles
        private let counts = Mutex((disks: 0, seeds: 0))
        private let landing = Mutex<(reads: Int, write: (@Sendable () -> Void)?)>((0, nil))
        private let staging = Mutex<(@Sendable () -> Void)?>(nil)

        init(_ store: FileMachineStore, flush: (@Sendable (Int32) -> Int32)? = nil) {
            files = FileRoamingBundleFiles(store: store, flush: flush)
        }

        var diskReads: Int { counts.withLock { $0.disks } }
        var seedReads: Int { counts.withLock { $0.seeds } }

        func write(atStampRead reads: Int, _ write: @escaping @Sendable () -> Void) {
            landing.withLock { $0 = (reads, write) }
        }

        func write(atStage write: @escaping @Sendable () -> Void) {
            staging.withLock { $0 = write }
        }

        fileprivate func count(seed: Bool) {
            counts.withLock { counts in
                if seed {
                    counts.seeds += 1
                } else {
                    counts.disks += 1
                }
            }
        }

        private struct Opened: OpenedRoamingSnapshot {
            let opened: any OpenedRoamingSnapshot
            let owner: ReadingFiles

            var disks: [RoamingDiskSize] { opened.disks }
            var files: [String: Data] { opened.files }

            func read(disk: String, at offset: UInt64, length: Int) async throws -> Data? {
                owner.count(seed: false)
                return try await opened.read(disk: disk, at: offset, length: length)
            }

            func close() async {
                await opened.close()
            }
        }

        private struct Staged: StagedRoamingSnapshot {
            let staged: any StagedRoamingSnapshot
            let owner: ReadingFiles

            func read(disk: String, at offset: UInt64, length: Int) async throws -> Data? {
                owner.count(seed: true)
                return try await staged.read(disk: disk, at: offset, length: length)
            }

            func write(_ data: Data, disk: String, at offset: UInt64) async throws {
                try await staged.write(data, disk: disk, at: offset)
            }

            func zero(disk: String, at offset: UInt64, length: Int) async throws {
                try await staged.zero(disk: disk, at: offset, length: length)
            }

            func setFile(_ name: String, _ data: Data) async throws {
                try await staged.setFile(name, data)
            }

            func synchronize() async throws {
                try await staged.synchronize()
            }
        }

        func open(_ snapshot: UUID, of machine: VirtualMachineID) async throws -> any OpenedRoamingSnapshot {
            Opened(opened: try await files.open(snapshot, of: machine), owner: self)
        }

        func stage(_ snapshot: UUID, of machine: VirtualMachineID, disks: [RoamingDiskSize]) async throws
            -> any StagedRoamingSnapshot
        {
            staging.withLock { $0.take() }?()
            return Staged(staged: try await files.stage(snapshot, of: machine, disks: disks), owner: self)
        }

        func createBundle(_ configuration: MachineConfiguration, disks: [RoamingDiskSize], volume: String?) async throws
        {
            try await files.createBundle(configuration, disks: disks, volume: volume)
        }

        func index(of machine: VirtualMachineID) async throws -> RoamingIndex? {
            try await files.index(of: machine)
        }

        func setIndex(_ index: RoamingIndex?, of machine: VirtualMachineID) async throws {
            try await files.setIndex(index, of: machine)
        }

        func hasRun(_ machine: VirtualMachineID) async -> Bool {
            await files.hasRun(machine)
        }

        func setRun(_ ran: Bool, of machine: VirtualMachineID) async throws {
            try await files.setRun(ran, of: machine)
        }

        func synchronizeDisks(of machine: VirtualMachineID) async throws {
            try await files.synchronizeDisks(of: machine)
        }

        func stamps(of machine: VirtualMachineID) async -> [RoamingDiskStamp]? {
            let write = landing.withLock { landing in
                landing.reads -= 1
                return landing.reads == 0 ? landing.write : nil
            }
            write?()
            return await files.stamps(of: machine)
        }

        func changes(of machine: VirtualMachineID) async -> DiskChanges? {
            await files.changes(of: machine)
        }

        func removeChanges(of machine: VirtualMachineID) async throws {
            try await files.removeChanges(of: machine)
        }
    }

    // Another program's write of a chunk of 8s, from a descriptor of its own.
    static func overwrite(_ path: String, at chunk: Int) {
        let descriptor = open(path, O_WRONLY)
        defer { close(descriptor) }
        _ = Data(repeating: 8, count: Self.chunk).withUnsafeBytes { bytes in
            pwrite(descriptor, bytes.baseAddress, bytes.count, off_t(chunk * Self.chunk))
        }
    }

    func readingPlace(
        _ name: String, comparesMarksEvery: Int = 1, after stopped: Place? = nil,
        flush: (@Sendable (Int32) -> Int32)? = nil
    ) async throws -> (Place, ReadingFiles) {
        var kept: ReadingFiles?
        let place = await place(name, comparesMarksEvery: comparesMarksEvery, after: stopped) { store in
            let files = ReadingFiles(store, flush: flush)
            kept = files
            return files
        }
        return (place, try #require(kept))
    }

    func sameDisks(_ here: Place, _ there: Place, _ machine: VirtualMachineID) throws {
        for disk in StoppingFiles.disks {
            let (one, other) = (here.store.bundle(for: machine).url, there.store.bundle(for: machine).url)
            let same = try Data(contentsOf: one.appending(path: disk)) == Data(contentsOf: other.appending(path: disk))
            #expect(same, "\(disk)")
        }
    }

    // A file put back to the time it had, to the nanosecond.
    private static func modified(_ file: URL) throws -> timespec {
        var status = stat()
        guard lstat(file.path, &status) == 0 else { throw POSIXError(.ENOENT) }
        return status.st_mtimespec
    }

    private static func setModified(_ file: URL, to time: timespec) throws {
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), time]
        guard utimensat(AT_FDCWD, file.path, &times, 0) == 0 else { throw POSIXError(.EPERM) }
    }

    // `roam checkpoint` again, or a park, of a machine shut down since its last checkpoint.
    @Test(arguments: [false, true]) func aCheckpointOfAMachineThatDidntRunSinceReadsNoDisk(parks: Bool) async throws {
        let (a, files) = try await readingPlace("Studio")
        let b = await place("Air")
        let fake = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        try guest(a, writes: 3, at: 9, machine)
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()
        let read = files.diskReads
        #expect(read > 0)

        if parks {
            _ = try await a.mac.park("win")
            _ = try await b.mac.moveHere(roamingID)
        } else {
            let status = try await a.mac.checkpoint("win")
            await a.roaming.historiesEnded()
            #expect(status.sequence == 2)
            try await Self.force(fake, roamingID, to: b)
        }

        #expect(files.diskReads == read)
        try sameDisks(a, b, machine)
    }

    enum Change: CaseIterable {
        case start, revert, growth, crashLeavingTheMark, diskReplaced, writtenOutside, writtenThroughAMapping
    }

    // Each way the disks change after a checkpoint, OSMates' own and another program's, has the next one read them.
    @Test(arguments: Change.allCases) func aChangeSinceTheCheckpointHasTheNextOneReadTheDisks(_ change: Change)
        async throws
    {
        var (a, files) = try await readingPlace("Studio")
        let b = await place("Air")
        let fake = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        var configuration = try await a.machine("win")
        configuration.diskSize = MachineConfiguration.minimumDiskSize
        try await a.store.update(configuration)
        try guest(a, writes: 3, at: 4, machine)
        _ = try await a.supervisor.createSnapshot(of: "win", named: "before", includingMemory: false, force: false)
        try guest(a, writes: 6, at: 4, machine)
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()
        let disk = a.store.bundle(for: machine).rootDisk
        let control = FakeMachineControl()
        var mapping: (pointer: UnsafeMutableRawPointer, descriptor: Int32)?

        switch change {
        case .start:
            try await run(a, machine, control)
            try guest(a, writes: 8, at: 9, machine)
            try await a.supervisor.report(.stopped, detail: "Turned off by force.", for: machine)
            a.launcher.exit(FakeWorkerLauncher.firstWorker)
        case .revert:
            _ = try await a.supervisor.revert("win", to: "before")
        case .growth:
            _ = try await a.supervisor.growDisk(
                named: "win", to: MachineConfiguration.minimumDiskSize + (1 << 20), job: JobID()
            ) { _ in }
        case .crashLeavingTheMark:
            // The disks keep their stamps, so only the mark tells.
            try await run(a, machine, control)
            (a, files) = try await readingPlace("Studio", after: a)
        case .diskReplaced:
            let time = try Self.modified(disk)
            let other = disk.deletingLastPathComponent().appending(path: "other.img")
            try FileManager.default.copyItem(at: disk, to: other)
            try write(Data(repeating: 8, count: Self.chunk), to: other, at: UInt64(9 * Self.chunk))
            try Self.setModified(other, to: time)
            #expect(rename(other.path, disk.path) == 0)
        case .writtenOutside:
            let time = try Self.modified(disk)
            try write(Data(repeating: 8, count: Self.chunk), to: disk, at: UInt64(9 * Self.chunk))
            try Self.setModified(disk, to: time)
        case .writtenThroughAMapping:
            // Neither time changes while it is mapped, and the snapshot's clone takes the page written.
            let descriptor = open(disk.path, O_RDWR)
            let pointer = try #require(
                mmap(nil, Self.chunk, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, off_t(9 * Self.chunk)))
            #expect(pointer != MAP_FAILED)
            pointer.initializeMemory(as: UInt8.self, repeating: 8, count: 4096)
            mapping = (pointer, descriptor)
        }
        let read = files.diskReads
        _ = try await a.mac.checkpoint("win")
        await a.roaming.historiesEnded()
        if let mapping {
            munmap(mapping.pointer, Self.chunk)
            close(mapping.descriptor)
        }

        #expect(files.diskReads > read)
        // A grown disk is gigabytes of holes, too many to compare byte by byte.
        guard change != .growth else { return }
        try await Self.force(fake, roamingID, to: b)
        try sameDisks(a, b, machine)
    }

    // A checkpoint that reads no disk sends as one that reads them: stopped before its pointer, it deletes its
    // snapshot, and the record names none (ADR-0260 points 9 and 18).
    @Test func aCheckpointThatReadsNoDiskAndStopsLeavesNoSnapshot() async throws {
        let (a, files) = try await readingPlace("Studio")
        _ = try await RoamingMachineTests.store(a.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()
        let read = files.diskReads
        let sending = Task {
            try await a.roaming.roaming(.checkpoint(machine: "win")) { progress in
                if (progress.fraction ?? 0) > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        _ = await sending.result

        let origins = try await a.library.snapshots(of: try await a.machine("win")).map(\.origin)
        #expect(origins == [.checkpoint(sequence: 1)])
        #expect(files.diskReads == read)
        #expect(a.mac.record(roamingID)?.sending == nil)
        let discarded = a.trail.notes.compactMap { note -> SnapshotOrigin? in
            if case .checkpointDiscarded(_, let snapshot, false) = note { snapshot.origin } else { nil }
        }
        #expect(discarded == [.checkpoint(sequence: 2)])
    }

    // A checkpoint that reads no disk names its snapshot in the record while it sends: one osmatesd stopped during
    // leaves it to the next checkpoint, which deletes it and reads no disk either (ADR-0260 points 9 and 18).
    @Test func theSnapshotOfACheckpointThatReadsNoDiskGoesNextAfterAStop() async throws {
        let (a, aFiles) = try await readingPlace("Studio")
        _ = try await RoamingMachineTests.store(a.mac)
        _ = try await windows("win", on: a)
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()
        let read = aFiles.diskReads
        let hung = CountWatch()
        let never = AsyncStream<Void>.makeStream()
        let stopped = Task {
            try await a.roaming.roaming(.checkpoint(machine: "win")) { progress in
                guard (progress.fraction ?? 0) > 0 else { return }
                hung.add()
                for await _ in never.stream {}
            }
        }
        _ = await hung.until { $0 > 0 }
        let left = try #require(try await a.library.snapshots(of: try await a.machine("win")).last)
        #expect(left.origin == .checkpoint(sequence: 2) && a.mac.record(roamingID)?.sending == left.id)
        #expect(aFiles.diskReads == read)

        let (b, bFiles) = try await readingPlace("Studio", after: a)
        _ = try await b.mac.checkpoint("win")

        let after = try await b.library.snapshots(of: try await b.machine("win"))
        #expect(!after.map(\.id).contains(left.id))
        #expect(after.map(\.origin) == [.checkpoint(sequence: 1), .checkpoint(sequence: 2)])
        #expect(bFiles.diskReads == 0)
        #expect(b.mac.record(roamingID)?.sending == nil)
        withExtendedLifetime(stopped) {}
    }

    // A write that lands after the checkpoint's snapshot, before its second read of the stamps, leaves the index with
    // none: the next checkpoint reads the disks, and the other Mac gets the write.
    @Test func aWriteAsTheCheckpointEndsHasTheNextOneReadTheDisks() async throws {
        let (a, files) = try await readingPlace("Studio")
        let b = await place("Air")
        let fake = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        let roamingID = try await a.mac.enable("win").roamingID
        await a.roaming.historiesEnded()
        let path = a.store.bundle(for: machine).rootDisk.path
        files.write(atStampRead: 2) { RoamingLibraryTests.overwrite(path, at: 9) }
        _ = try await a.mac.checkpoint("win")
        await a.roaming.historiesEnded()
        let read = files.diskReads

        _ = try await a.mac.checkpoint("win")
        await a.roaming.historiesEnded()

        #expect(files.diskReads > read)
        try await Self.force(fake, roamingID, to: b)
        try sameDisks(a, b, machine)
    }

    // A move here leaves an index of the disks it brought, which a checkpoint before any run takes as it is. The Mac
    // they came from takes its own seed as its index has it, and saves nothing before it, unless something wrote to it
    // while it was parked there.
    @Test(arguments: [false, true]) func aMoveHereLeavesAnIndexThatStandsForTheDisksItBrought(writtenOutside: Bool)
        async throws
    {
        let (a, aFiles) = try await readingPlace("Studio")
        let (b, bFiles) = try await readingPlace("Air")
        _ = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        let roamingID = try await a.mac.enable("win").roamingID
        _ = try await a.mac.park("win")
        _ = try await b.mac.moveHere(roamingID)
        let received = bFiles.diskReads
        _ = try await b.mac.checkpoint("win")
        #expect(bFiles.diskReads == received, "the received index")
        try guest(b, writes: 5, at: 9, machine)
        _ = try await b.mac.checkpoint("win")
        let read = bFiles.diskReads
        if writtenOutside {
            let disk = a.store.bundle(for: machine).rootDisk
            let time = try Self.modified(disk)
            try write(Data(repeating: 8, count: Self.chunk), to: disk, at: UInt64(2 * Self.chunk))
            try Self.setModified(disk, to: time)
        }

        _ = try await b.mac.park("win")
        _ = try await a.mac.moveHere(roamingID)

        #expect(bFiles.diskReads == read)
        #expect((aFiles.seedReads > 0) == writtenOutside)
        let origins = try await a.library.snapshots(of: a.machine("win")).map(\.origin)
        #expect(origins.contains { if case .beforeRevert = $0 { true } else { false } } == writtenOutside, "\(origins)")
        try sameDisks(a, b, machine)
        await b.roaming.historiesEnded()
        await a.roaming.historiesEnded()
    }

    // A write that lands as a move here clones the seed has the seed hashed: its stamps are read once it is cloned.
    @Test func aWriteAsAMoveHereClonesTheSeedHasItHashed() async throws {
        let (a, aFiles) = try await readingPlace("Studio")
        let b = await place("Air")
        _ = try await RoamingMachineTests.store(a.mac, b.mac)
        let machine = try await windows("win", on: a).id
        try await addSecondDisk(to: machine, on: a)
        let roamingID = try await a.mac.enable("win").roamingID
        _ = try await a.mac.park("win")
        _ = try await b.mac.moveHere(roamingID)
        try guest(b, writes: 5, at: 9, machine)
        _ = try await b.mac.park("win")
        let path = a.store.bundle(for: machine).rootDisk.path
        aFiles.write(atStage: { RoamingLibraryTests.overwrite(path, at: 2) })

        _ = try await a.mac.moveHere(roamingID)

        #expect(aFiles.seedReads > 0)
        try sameDisks(a, b, machine)
        await b.roaming.historiesEnded()
        await a.roaming.historiesEnded()
    }
}
