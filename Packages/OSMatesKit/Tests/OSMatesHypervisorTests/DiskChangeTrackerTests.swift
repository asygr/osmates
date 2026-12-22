import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization
import Testing

@testable import OSMatesHypervisor

// The worker's marks of the chunks a roaming machine's run changes, and what it leaves at its stop (ADR-0260 point
// 18).
@Suite(.timeLimit(.minutes(1))) struct DiskChangeTrackerTests {
    static let chunk = 1 << 16

    // Stamps a disk by its file ID and size, and keeps what is saved.
    final class Files: DiskChangeFiles {
        let saved = Mutex<[URL: DiskChanges]>([:])

        func stamp(of disk: URL) -> RoamingDiskStamp? {
            var status = stat()
            guard lstat(disk.path, &status) == 0 else { return nil }
            return RoamingDiskStamp(
                name: disk.lastPathComponent, size: UInt64(status.st_size), file: status.st_ino, modified: 0,
                changed: 0, generation: 1)
        }

        func save(_ changes: DiskChanges, to file: URL) throws {
            saved.withLock { $0[file] = changes }
        }
    }

    // A storage that finds, at each write and deallocation, whether the range was marked before the call came.
    final class MarkedFirst: BlockStorage {
        let marked = Mutex<[Range<UInt64>]>([])
        let calls = Mutex<[Bool]>([])
        let size: UInt64 = 1 << 30
        let path = "/Volumes/Probe/disk.img"
        let isReadOnly = false
        let deallocationBlock: UInt64? = 4096

        private func call(_ range: Range<UInt64>) {
            let first = marked.withLock { $0.contains { $0 == range } }
            calls.withLock { $0.append(first) }
        }

        func read(into buffer: UnsafeMutableRawBufferPointer, at offset: UInt64) -> OSMatesHypervisor.TransferResult {
            .done
        }

        func write(from buffer: UnsafeRawBufferPointer, at offset: UInt64) -> OSMatesHypervisor.TransferResult {
            let end = offset.addingReportingOverflow(UInt64(buffer.count))
            call(offset..<(end.overflow ? .max : end.partialValue))
            return .failed(EIO)
        }

        func deallocate(_ range: Range<UInt64>) -> DeallocationResult {
            call(range)
            return .done
        }

        func synchronize() -> SyncResult { .done }
        func close() {}
    }

    let folder = FileManager.default.temporaryDirectory.appending(path: "osmates-marks-\(UUID().uuidString)")

    // A bundle with a disk of 8 chunks and one of 3, and marks of both under a new ID.
    func bundle() throws -> DiskChangeTracking {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 8 * Self.chunk).write(to: folder.appending(path: "disk.img"))
        try Data(count: 3 * Self.chunk).write(to: folder.appending(path: "disk-2.img"))
        return DiskChangeTracking(
            bundle: folder,
            changes: DiskChanges(
                id: UUID(), chunkSize: Self.chunk,
                sizes: [("disk.img", UInt64(8 * Self.chunk)), ("disk-2.img", UInt64(3 * Self.chunk))]))
    }

    func opened(_ tracking: DiskChangeTracking) throws -> [FileBlockStorage] {
        try ["disk.img", "disk-2.img"].map { try FileBlockStorage(url: tracking.image(of: $0), readOnly: false) }
    }

    func disks(_ storages: [FileBlockStorage]) -> [DiskChangeTracker.Disk] {
        storages.map { DiskChangeTracker.Disk(image: URL(filePath: $0.path), file: $0.fileID, size: $0.size) }
    }

    func write(_ count: Int, at offset: UInt64, to storage: any BlockStorage) -> OSMatesHypervisor.TransferResult {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 4096)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 7)
        return storage.write(from: UnsafeRawBufferPointer(buffer), at: offset)
    }

    @Test func aWriteOrDeallocationIsMarkedBeforeItReachesTheDiskAlsoOneThatFails() {
        let probe = MarkedFirst()
        let tracked = TrackedBlockStorage(probe) { range in probe.marked.withLock { $0.append(range) } }

        #expect(write(4096, at: 8192, to: tracked) == .failed(EIO))
        #expect(tracked.deallocate(65536..<131072) == .done)
        #expect(write(4096, at: .max - 100, to: tracked) == .failed(EIO))

        #expect(probe.calls.withLock { $0 } == [true, true, true])
        #expect(probe.marked.withLock { $0.last } == (UInt64.max - 100)..<UInt64.max, "an end past UInt64")
    }

    @Test func aRunMarksTheChunksItChangesAndLeavesThemStampedAtItsStop() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tracking = try bundle()
        let files = Files()
        let storages = try opened(tracking)
        let tracker = try #require(DiskChangeTracker(tracking, files: files, disks: disks(storages)))
        let marking = try storages.map { try #require(tracker.marking(URL(filePath: $0.path))) }
        let disk = TrackedBlockStorage(storages[0], mark: marking[0])
        let second = TrackedBlockStorage(storages[1], mark: marking[1])

        #expect(write(4096, at: UInt64(Self.chunk) - 512, to: disk) == .done)
        #expect(write(512, at: UInt64(7 * Self.chunk), to: disk) == .done)
        _ = second.deallocate(UInt64(2 * Self.chunk)..<UInt64(8 * Self.chunk))
        for storage in storages { storage.close() }
        try tracker.save()

        let saved = try #require(files.saved.withLock { $0[tracking.file] })
        #expect(saved.id == tracking.changes.id)
        #expect(saved.disk("disk.img").map { (0..<8).filter($0.marks.contains) } == [0, 1, 7])
        #expect(saved.disk("disk-2.img").map { (0..<3).filter($0.marks.contains) } == [2])
        let stamps = ["disk.img", "disk-2.img"].compactMap { files.stamp(of: tracking.image(of: $0)) }
        #expect(saved.isStamped(stamps))
    }

    // A revert, or a program that renames a file over the disk, puts another file in its place while the run goes on:
    // what the run marked is of the old one, so neither a running snapshot's clone nor the stop takes the marks.
    @Test func aDiskThatIsAnotherFileLeavesNoMarksToASnapshotOrAtTheStop() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tracking = try bundle()
        let files = Files()
        let storages = try opened(tracking)
        let tracker = try #require(DiskChangeTracker(tracking, files: files, disks: disks(storages)))
        #expect(tracker.changes == tracking.changes)
        let other = folder.appending(path: "other.img")
        try Data(count: 8 * Self.chunk).write(to: other)
        #expect(rename(other.path, tracking.image(of: "disk.img").path) == 0)
        #expect(tracker.changes == nil)
        for storage in storages { storage.close() }

        #expect(throws: HypervisorError.self) { try tracker.save() }
        #expect(files.saved.withLock { $0.isEmpty })
    }

    enum Mismatch: CaseIterable {
        case diskLeftOut, diskNotTracked, otherSize, twice
    }

    // The marks hold for the run only where it writes exactly the disks they were handed for.
    @Test(arguments: Mismatch.allCases) func aRunOfOtherDisksMarksNothing(_ mismatch: Mismatch) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var tracking = try bundle()
        let storages = try opened(tracking)
        var disks = disks(storages)
        switch mismatch {
        case .diskLeftOut: disks.removeLast()
        case .diskNotTracked: tracking.changes.disks.removeLast()
        case .otherSize: tracking.changes.disks[1].size += 1
        case .twice: disks[1] = disks[0]
        }
        #expect(DiskChangeTracker(tracking, files: Files(), disks: disks) == nil)
        for storage in storages { storage.close() }
    }
}
