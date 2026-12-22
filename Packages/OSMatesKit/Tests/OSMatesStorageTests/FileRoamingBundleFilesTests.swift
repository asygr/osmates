import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesStorage
import Testing

// A roaming machine's files on real disks (ADR-0260 points 8, 13 and 18): a checkpoint's snapshot read with its holes,
// a received one staged from the bundle's clone, a new bundle made whole, and what a crash at each step leaves.
extension FileMachineStoreTests {
    var roaming: FileRoamingBundleFiles { FileRoamingBundleFiles(store: store) }

    static let chunk = 64 << 10

    func write(_ text: String, to disk: URL, at offset: UInt64) throws {
        let handle = try FileHandle(forWritingTo: disk)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: Data(text.utf8))
    }

    func allocated(_ file: URL) throws -> Int64 {
        var status = stat()
        guard stat(file.path, &status) == 0 else { throw POSIXError(.ENOENT) }
        return Int64(status.st_blocks) * 512
    }

    @Test func opensACheckpointWithItsHolesAndSmallFiles() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        try write("DATA", to: bundle.rootDisk, at: 3 << 20)
        try Data("nvram".utf8).write(to: bundle.variableStore)
        try Data("id".utf8).write(to: bundle.machineIdentifier)
        let record = try await snapshot("Checkpoint 1", of: configuration)

        let opened = try await roaming.open(record.id, of: configuration.id)
        defer { Task { await opened.close() } }

        let size = try FileManager.default.attributesOfItem(atPath: bundle.rootDisk.path)[.size] as? UInt64
        #expect(opened.disks == [RoamingDiskSize(name: "disk.img", size: try #require(size))])
        let first = try #require(try await opened.read(disk: "disk.img", at: 0, length: Self.chunk))
        #expect(first.prefix(4) == Data("BOOT".utf8))
        let written = try #require(try await opened.read(disk: "disk.img", at: 3 << 20, length: Self.chunk))
        #expect(written.prefix(4) == Data("DATA".utf8))
        #expect(try await opened.read(disk: "disk.img", at: 2 << 20, length: Self.chunk) == nil, "a hole")
        #expect(try await opened.read(disk: "disk.img", at: 64 << 10, length: Self.chunk) == nil, "zeros")
        #expect(opened.files[RoamingFileName.nvram] == Data("nvram".utf8))
        #expect(opened.files[RoamingFileName.machineIdentifier] == Data("id".utf8))
        #expect(opened.files[RoamingFileName.tpmState] == nil)
    }

    @Test func aCheckpointNeedsItsCommittedSnapshot() async throws {
        let configuration = configuration()
        _ = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        await #expect(throws: StorageError.self) {
            _ = try await roaming.open(UUID(), of: configuration.id)
        }
    }

    // The bundle's disk is the seed: its clone shares its blocks until the move writes what the checkpoint changed.
    @Test func stagesAReceivedSnapshotFromTheBundlesClone() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let record = SnapshotRecord(
            name: "Checkpoint 2 received", includesMemory: false, origin: .received(sequence: 2), hardware: .test)
        let size = UInt64(4 << 20)

        let staged = try await roaming.stage(
            record.id, of: configuration.id, disks: [RoamingDiskSize(name: "disk.img", size: size)])
        let seed = try #require(try await staged.read(disk: "disk.img", at: 0, length: Self.chunk))
        #expect(seed.prefix(4) == Data("BOOT".utf8))
        #expect(try await staged.read(disk: "disk.img", at: size, length: Self.chunk) == nil, "past its end")
        try await staged.write(Data(repeating: 7, count: Self.chunk), disk: "disk.img", at: 2 << 20)
        try await staged.zero(disk: "disk.img", at: 0, length: Self.chunk)
        try await staged.setFile(RoamingFileName.nvram, Data("nvram".utf8))
        try await staged.setFile(RoamingFileName.clock, Data("clock".utf8))
        try await staged.setFile(RoamingFileName.firmware, Data("firmware".utf8))
        try await staged.setFile(RoamingFileName.tpmState, Data("tpm".utf8))
        try await staged.setFile(RoamingFileName.configuration, Data("{}".utf8))
        try await staged.synchronize()

        let files = bundle.stagedSnapshot(record.id)
        #expect(try await staged.read(disk: "disk.img", at: 0, length: Self.chunk) == nil)
        let written = try await staged.read(disk: "disk.img", at: 2 << 20, length: Self.chunk)
        #expect(written == Data(repeating: 7, count: Self.chunk))
        let disk = try FileManager.default.attributesOfItem(atPath: files.rootDisk.path)
        #expect(disk[.size] as? UInt64 == size)
        #expect(try Data(contentsOf: files.variableStore) == Data("nvram".utf8))
        #expect(try Data(contentsOf: files.realTimeClock) == Data("clock".utf8))
        #expect(try Data(contentsOf: files.firmwareCode) == Data("firmware".utf8))
        #expect(
            try Data(contentsOf: files.tpmState.appending(path: TPMStateFile.fileName(TPMStateFile.permanentName)))
                == Data("tpm".utf8))
        #expect(!FileManager.default.fileExists(atPath: files.url.appending(path: "config.json").path))
        let base = try Data(contentsOf: bundle.rootDisk)
        #expect(base.prefix(4) == Data("BOOT".utf8), "the bundle's disk stays until the revert")

        try await store.commitSnapshot(record, screen: nil, of: configuration.id)
        #expect(try await store.snapshots(of: configuration.id).map(\.id) == [record.id])
    }

    // Only the aligned blocks are punched; the range's ends are written as zeros.
    @Test func zeroesARangeAsHolesAndItsEnds() async throws {
        let configuration = configuration()
        _ = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let record = SnapshotRecord(name: "received", includesMemory: false, hardware: .test)
        let staged = try await roaming.stage(
            record.id, of: configuration.id, disks: [RoamingDiskSize(name: "disk.img", size: 8 << 20)])
        try await staged.write(Data(repeating: 1, count: 4 << 20), disk: "disk.img", at: 0)
        try await staged.synchronize()
        let file = store.bundle(for: configuration.id).stagedSnapshot(record.id).rootDisk
        let before = try allocated(file)

        try await staged.zero(disk: "disk.img", at: 100, length: 3 << 20)
        try await staged.synchronize()

        let start = try #require(try await staged.read(disk: "disk.img", at: 0, length: 4096))
        #expect(start.prefix(100) == Data(repeating: 1, count: 100))
        #expect(start.dropFirst(100).allSatisfy { $0 == 0 })
        #expect(try await staged.read(disk: "disk.img", at: 1 << 20, length: 1 << 20) == nil)
        let end = try #require(try await staged.read(disk: "disk.img", at: (3 << 20) + 100 - 4, length: 8))
        #expect(end == Data([0, 0, 0, 0, 1, 1, 1, 1]))
        #expect(try allocated(file) < before - (2 << 20), "the blocks went back to the volume")
    }

    @Test func aDiskTheBundleLacksStartsEmptyAndSparse() async throws {
        let configuration = configuration()
        _ = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let record = SnapshotRecord(name: "received", includesMemory: false, hardware: .test)
        let staged = try await roaming.stage(
            record.id, of: configuration.id,
            disks: [
                RoamingDiskSize(name: "disk.img", size: 1 << 20),
                RoamingDiskSize(name: MachineBundle.dataDiskName(2), size: 1 << 30),
            ])
        #expect(try await staged.read(disk: MachineBundle.dataDiskName(2), at: 0, length: Self.chunk) == nil)
        let file = store.bundle(for: configuration.id).stagedSnapshot(record.id).url.appending(
            path: MachineBundle.dataDiskName(2))
        #expect(try allocated(file) < 1 << 20)
        await #expect(throws: StorageError.self) {
            try await staged.write(Data([1]), disk: MachineBundle.dataDiskName(3), at: 0)
        }
    }

    @Test func refusesANameThatIsNotAMachinesDiskOrFile() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let record = SnapshotRecord(name: "received", includesMemory: false, hardware: .test)
        for name in ["../disk.img", "disk-1.img", "data.img"] {
            await #expect(throws: StorageError.self) {
                _ = try await roaming.stage(
                    record.id, of: configuration.id, disks: [RoamingDiskSize(name: name, size: 1 << 20)])
            }
        }
        #expect(!FileManager.default.fileExists(atPath: bundle.stagedSnapshot(record.id).url.path))
        let staged = try await roaming.stage(
            record.id, of: configuration.id, disks: [RoamingDiskSize(name: "disk.img", size: 1 << 20)])
        await #expect(throws: StorageError.self) {
            try await staged.setFile("ssh/id_ed25519", Data("key".utf8))
        }
    }

    // The machine identifier is the bundle's: the same on every Mac, written in place only when it differs.
    @Test func theMachineIdentifierGoesToTheBundle() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let record = SnapshotRecord(name: "received", includesMemory: false, hardware: .test)
        let staged = try await roaming.stage(
            record.id, of: configuration.id, disks: [RoamingDiskSize(name: "disk.img", size: 1 << 20)])

        try await staged.setFile(RoamingFileName.machineIdentifier, Data("travelled".utf8))

        #expect(try Data(contentsOf: bundle.machineIdentifier) == Data("travelled".utf8))
    }

    // A crash before the commit leaves `snapshots/.<uuid>.creating`, which the next osmatesd takes up; the move then
    // starts again from what the store has.
    @Test func aCrashBeforeTheCommitLeavesNothingTheLibraryKeeps() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let record = SnapshotRecord(name: "received", includesMemory: false, hardware: .test)
        let staged = try await roaming.stage(
            record.id, of: configuration.id, disks: [RoamingDiskSize(name: "disk.img", size: 1 << 20)])
        try await staged.write(Data(repeating: 9, count: Self.chunk), disk: "disk.img", at: 0)

        let next = FileMachineStore(library: library, sshConfiguration: root.appending(path: "SSH/config"))
        await next.reclaim(leftBefore: .distantFuture)
        await next.trash.settle()

        #expect(!FileManager.default.fileExists(atPath: bundle.stagedSnapshot(record.id).url.path))
        #expect(try await next.snapshots(of: configuration.id).isEmpty)
        #expect(try Data(contentsOf: bundle.rootDisk).prefix(4) == Data("BOOT".utf8))
    }

    // A move's new bundle: its settings and empty disks, renamed into the library whole.
    @Test func createsANewBundleWhole() async throws {
        var configuration = configuration(name: "roamer")
        configuration.roaming = MachineRoaming(store: "home", roamingID: "r1", mac: nil)
        let disks = [RoamingDiskSize(name: "disk.img", size: 8 << 30)]

        try await roaming.createBundle(configuration, disks: disks, volume: nil)

        let bundle = store.bundle(for: configuration.id)
        #expect(try await store.machines().map(\.id) == [configuration.id])
        #expect(try await store.machines().first?.roaming == configuration.roaming)
        let disk = try FileManager.default.attributesOfItem(atPath: bundle.rootDisk.path)
        #expect(disk[.size] as? UInt64 == 8 << 30)
        #expect(try allocated(bundle.rootDisk) < 1 << 20)
        #expect(!FileManager.default.fileExists(atPath: store.stagingBundle(for: configuration.id).url.path))
        await #expect(throws: StorageError.self) {
            try await roaming.createBundle(configuration, disks: disks, volume: nil)
        }
    }

    // A crash while it is made leaves `.<identifier>.creating` without a creation record, which the next osmatesd takes
    // up, as it does a creation's that never wrote one.
    @Test func aCrashWhileTheBundleIsMadeLeavesNoMachine() async throws {
        let configuration = configuration(name: "roamer")
        let staging = store.stagingBundle(for: configuration.id)
        try FileManager.default.createDirectory(at: staging.url, withIntermediateDirectories: true)
        try configuration.encoded().write(to: staging.configuration)

        await store.reclaim(leftBefore: .distantFuture)
        await store.trash.settle()

        #expect(!FileManager.default.fileExists(atPath: staging.url.path))
        #expect(try await store.machines().isEmpty)
        try await roaming.createBundle(
            configuration, disks: [RoamingDiskSize(name: "disk.img", size: 1 << 20)], volume: nil)
        #expect(try await store.machines().map(\.id) == [configuration.id])
    }

    @Test func keepsTheIndexAndTheMarkOfARun() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let index = RoamingIndex(
            device: "aa", epoch: 1, sequence: 3, manifest: "m", chunkSize: Self.chunk,
            disks: [RoamingManifest.Disk(name: "disk.img", size: 1 << 20, chunks: [.zero])])

        #expect(try await roaming.index(of: configuration.id) == nil)
        try await roaming.setIndex(index, of: configuration.id)
        #expect(try await roaming.index(of: configuration.id) == index)
        try Data("not json".utf8).write(to: bundle.roamingIndex)
        #expect(try await roaming.index(of: configuration.id) == nil, "it describes nothing")
        try await roaming.setIndex(nil, of: configuration.id)
        #expect(!FileManager.default.fileExists(atPath: bundle.roamingIndex.path))

        #expect(await !roaming.hasRun(configuration.id))
        try await roaming.setRun(true, of: configuration.id)
        try await roaming.setRun(true, of: configuration.id)
        #expect(await roaming.hasRun(configuration.id))
        try await roaming.setRun(false, of: configuration.id)
        #expect(await !roaming.hasRun(configuration.id))
    }

    // The marks a worker leaves at a clean stop, with each disk's stamp as osmatesd reads it, read back only from a
    // plain file of an index's size at most, and gone with the index (ADR-0260 point 18).
    @Test func keepsTheEnginesMarksWithTheDisksStamps() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let files = FileDiskChangeFiles()
        let stamps = try #require(await roaming.stamps(of: configuration.id))
        #expect(files.stamp(of: bundle.rootDisk) == stamps.first)
        #expect(files.stamp(of: bundle.dataDisk(2)) == nil)
        var changes = DiskChanges(id: UUID(), chunkSize: Self.chunk, sizes: stamps.map { ($0.name, $0.size) })
        changes.disks[0].marks.mark(0..<1, chunkSize: Self.chunk)
        changes.disks[0].stamp = stamps.first

        #expect(await roaming.changes(of: configuration.id) == nil)
        try files.save(changes, to: bundle.roamingChanges)
        #expect(await roaming.changes(of: configuration.id) == changes)
        #expect(changes.isStamped(await roaming.stamps(of: configuration.id)))

        try await roaming.removeChanges(of: configuration.id)
        try await roaming.removeChanges(of: configuration.id)
        #expect(await roaming.changes(of: configuration.id) == nil)

        let elsewhere = bundle.url.appending(path: "elsewhere.json")
        try JSONEncoder().encode(changes).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: bundle.roamingChanges, withDestinationURL: elsewhere)
        #expect(await roaming.changes(of: configuration.id) == nil, "a link")
        try FileManager.default.removeItem(at: bundle.roamingChanges)
        // One byte past the 64 MiB an index may have, as a hole.
        #expect(FileManager.default.createFile(atPath: bundle.roamingChanges.path, contents: nil))
        try FileHandle(forWritingTo: bundle.roamingChanges).truncate(atOffset: (64 << 20) + 1)
        #expect(await roaming.changes(of: configuration.id) == nil, "too large")

        try files.save(changes, to: bundle.roamingChanges)
        try await roaming.setIndex(nil, of: configuration.id)
        #expect(!FileManager.default.fileExists(atPath: bundle.roamingChanges.path))
    }

    // A run begins once its mark is on permanent storage, also where an earlier write left one that may not be.
    @Test func aMarkWhoseFolderCannotBeSyncedIsRefused() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let folder = bundle.roamingRun.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // It takes new files, and can't be opened itself.
        #expect(chmod(folder.path, 0o300) == 0)
        defer { chmod(folder.path, 0o700) }

        for _ in 0..<2 {
            await #expect(throws: StorageError.self) { try await roaming.setRun(true, of: configuration.id) }
        }

        #expect(chmod(folder.path, 0o700) == 0)
        try await roaming.setRun(true, of: configuration.id)
        #expect(await roaming.hasRun(configuration.id))
    }

    @Test func aDiskThatCannotBeSyncedIsSaid() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        try await roaming.synchronizeDisks(of: configuration.id)
        #expect(chmod(bundle.rootDisk.path, 0) == 0)
        defer { chmod(bundle.rootDisk.path, 0o600) }
        await #expect(throws: StorageError.self) { try await roaming.synchronizeDisks(of: configuration.id) }
    }

    // A disk's stamp changes with each change of its bytes, a time put back after it or a file put in its place, and
    // with nothing that only reads it, syncs it or clones it (ADR-0260 point 18).
    @Test func aDisksStampChangesWithEachChangeOfItsBytesAndOnlyThen() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        func stamp() async throws -> RoamingDiskStamp {
            let stamps = try #require(await roaming.stamps(of: configuration.id))
            return try #require(stamps.first)
        }
        let first = try await stamp()
        #expect(first.name == "disk.img" && first.size > 0 && first.generation != 0)

        _ = try Data(contentsOf: bundle.rootDisk)
        try await roaming.synchronizeDisks(of: configuration.id)
        _ = try await snapshot("Checkpoint 1", of: configuration.id)
        #expect(try await stamp() == first)

        let descriptor = open(bundle.rootDisk.path, O_RDWR)
        #expect(descriptor >= 0)
        defer { close(descriptor) }
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), timespec()]
        // Each change, and whether it changes the bytes.
        let changes: [(String, Bool, () -> Int32)] = [
            ("a write", true, { pwrite(descriptor, "x", 1, 4096) == 1 ? 0 : -1 }),
            (
                "a hole", true,
                {
                    var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: 1 << 20, fp_length: 1 << 16)
                    return fcntl(descriptor, F_PUNCHHOLE, &hole)
                }
            ),
            ("a truncation to its size", false, { ftruncate(descriptor, off_t(first.size)) }),
            ("a time set", false, { futimens(descriptor, &times) }),
            (
                "a write with its time put back", true,
                {
                    guard pwrite(descriptor, "y", 1, 8192) == 1 else { return -1 }
                    times[1] = timespec(
                        tv_sec: Int(first.modified / 1_000_000_000), tv_nsec: Int(first.modified % 1_000_000_000))
                    return futimens(descriptor, &times)
                }
            ),
        ]
        var last = first
        for (change, changesBytes, make) in changes {
            #expect(make() == 0, "\(change)")
            let now = try await stamp()
            #expect(now.changed != last.changed && now.file == first.file && now.size == first.size, "\(change)")
            #expect((now.generation != last.generation) == changesBytes, "\(change)")
            last = now
        }
        #expect(last.modified == first.modified, "the time put back")

        let other = bundle.url.appending(path: "other.img")
        #expect(clonefile(bundle.rootDisk.path, other.path, 0) == 0)
        let copied = open(other.path, O_RDWR)
        #expect(pwrite(copied, "z", 1, 4096) == 1 && futimens(copied, &times) == 0)
        close(copied)
        #expect(rename(other.path, bundle.rootDisk.path) == 0)
        let replaced = try await stamp()
        #expect(replaced.file != first.file && replaced.size == first.size && replaced.modified == first.modified)

        let away = bundle.url.appending(path: "away.img")
        try FileManager.default.moveItem(at: bundle.rootDisk, to: away)
        try FileManager.default.createSymbolicLink(at: bundle.rootDisk, withDestinationURL: away)
        #expect(await roaming.stamps(of: configuration.id) == nil, "a link")
        try FileManager.default.removeItem(at: bundle.rootDisk)
        #expect(await roaming.stamps(of: configuration.id) == nil, "no disk")
    }

    // A write through a writable shared mapping changes neither time until the mapping goes, and a clone takes it
    // meanwhile: the disk has no stamp while any such mapping lasts (ADR-0260 point 18).
    @Test func aDiskMappedWritableHasNoStampUntilTheMappingGoes() async throws {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let first = try #require(await roaming.stamps(of: configuration.id))

        let reading = open(bundle.rootDisk.path, O_RDONLY)
        let read = try #require(mmap(nil, 4096, PROT_READ, MAP_SHARED, reading, 0))
        #expect(read != MAP_FAILED)
        #expect(await roaming.stamps(of: configuration.id) == first, "mapped to read")
        munmap(read, 4096)
        close(reading)

        let writing = open(bundle.rootDisk.path, O_RDWR)
        defer { close(writing) }
        let mapped = try #require(mmap(nil, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, writing, 0))
        #expect(mapped != MAP_FAILED)
        #expect(await roaming.stamps(of: configuration.id) == nil, "mapped to write")
        mapped.storeBytes(of: 0x5A, toByteOffset: 100, as: UInt8.self)
        _ = try await snapshot("Checkpoint 1", of: configuration.id)
        #expect(await roaming.stamps(of: configuration.id) == nil, "written through the mapping")

        munmap(mapped, 4096)
        let after = try #require(await roaming.stamps(of: configuration.id)?.first)
        #expect(after.generation != first.first?.generation && after.changed != first.first?.changed)
    }
}
