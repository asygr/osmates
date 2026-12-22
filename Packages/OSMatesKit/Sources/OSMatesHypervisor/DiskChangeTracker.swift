import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// A roaming machine's marks of the chunks its run writes or deallocates, set before each call reaches the image and
// never cleared, which the machine leaves in its bundle once its disks closed at a clean stop (ADR-0260 point 18).
// Nothing is written while the guest runs: a run that ends any other way leaves no marks, since osmatesd took them away
// before it began, and its next checkpoint reads every chunk.
final class DiskChangeTracker: Sendable {
    struct Disk {
        let image: URL
        // The image's file ID and size as its storage opened it.
        let file: UInt64
        let size: UInt64
    }

    private let tracking: DiskChangeTracking
    private let files: any DiskChangeFiles
    private let opened: [String: UInt64]
    private let marks: Mutex<DiskChanges>

    // The writable disks of a run, which must be the tracking's, every one of them, of their sizes.
    init?(_ tracking: DiskChangeTracking, files: any DiskChangeFiles, disks: [Disk]) {
        var opened: [String: UInt64] = [:]
        for disk in disks {
            guard
                let tracked = tracking.changes.disks.first(where: {
                    tracking.image(of: $0.name).standardizedFileURL.path == disk.image.standardizedFileURL.path
                }), tracked.size == disk.size, opened[tracked.name] == nil
            else { return nil }
            opened[tracked.name] = disk.file
        }
        guard opened.count == tracking.changes.disks.count else { return nil }
        self.tracking = tracking
        self.files = files
        self.opened = opened
        marks = Mutex(tracking.changes)
    }

    // What a disk's storage calls before each write and deallocation; nil for a disk the marks don't cover.
    func marking(_ image: URL) -> (@Sendable (Range<UInt64>) -> Void)? {
        let path = image.standardizedFileURL.path
        guard
            let position = tracking.changes.disks.firstIndex(where: {
                tracking.image(of: $0.name).standardizedFileURL.path == path
            })
        else { return nil }
        let chunkSize = tracking.changes.chunkSize
        return { range in self.marks.withLock { $0.disks[position].marks.mark(range, chunkSize: chunkSize) } }
    }

    // The marks so far, for a running machine's snapshot once its disks were cloned by path: nil where a disk is
    // another file than its storage opened, as one renamed over it, whose clone holds chunks they never saw.
    var changes: DiskChanges? {
        let changes = marks.withLock { $0 }
        return (try? stamps(of: changes)) == nil ? nil : changes
    }

    // Once the disks closed, with each disk's stamp.
    func save() throws {
        var changes = marks.withLock { $0 }
        for (index, stamp) in try stamps(of: changes).enumerated() {
            changes.disks[index].stamp = stamp
        }
        try files.save(changes, to: tracking.file)
    }

    // Each disk's, unless one is another file than its storage opened, as after a revert put another in its place, or
    // has none.
    private func stamps(of changes: DiskChanges) throws -> [RoamingDiskStamp] {
        try changes.disks.map { disk in
            guard let stamp = files.stamp(of: tracking.image(of: disk.name)), stamp.file == opened[disk.name],
                stamp.size == disk.size
            else { throw HypervisorError.diskUnavailable(disk.name, "it is no longer the file the run wrote") }
            return stamp
        }
    }
}

// A disk whose writes and deallocations are marked before they reach the storage below: a chunk may be marked and not
// change, never the reverse, also for a call that fails or a write a controller's reset leaves running.
final class TrackedBlockStorage: BlockStorage {
    private let storage: any BlockStorage
    private let mark: @Sendable (Range<UInt64>) -> Void

    init(_ storage: any BlockStorage, mark: @escaping @Sendable (Range<UInt64>) -> Void) {
        self.storage = storage
        self.mark = mark
    }

    var size: UInt64 { storage.size }
    var path: String { storage.path }
    var isReadOnly: Bool { storage.isReadOnly }
    var deallocationBlock: UInt64? { storage.deallocationBlock }

    func read(into buffer: UnsafeMutableRawBufferPointer, at offset: UInt64) -> TransferResult {
        storage.read(into: buffer, at: offset)
    }

    func write(from buffer: UnsafeRawBufferPointer, at offset: UInt64) -> TransferResult {
        let end = offset.addingReportingOverflow(UInt64(buffer.count))
        mark(offset..<(end.overflow ? .max : end.partialValue))
        return storage.write(from: buffer, at: offset)
    }

    func deallocate(_ range: Range<UInt64>) -> DeallocationResult {
        mark(range)
        return storage.deallocate(range)
    }

    func synchronize() -> SyncResult {
        storage.synchronize()
    }

    func close() {
        storage.close()
    }
}
