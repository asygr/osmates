import Foundation
import Testing

@testable import OSMatesDomain

// The engine's marks of the chunks a run changed, and the file a clean stop leaves them in (ADR-0260 point 18).
@Suite struct DiskChangesTests {
    static let chunk = 1 << 16

    static func stamp(_ name: String, size: UInt64, file: UInt64 = 7) -> RoamingDiskStamp {
        RoamingDiskStamp(name: name, size: size, file: file, modified: 1, changed: 2, generation: 3)
    }

    static func changes(stamped: Bool = true) -> DiskChanges {
        var changes = DiskChanges(
            id: UUID(), chunkSize: chunk,
            sizes: [("disk.img", UInt64(130 * chunk + 1)), ("disk-2.img", UInt64(3 * chunk))])
        changes.disks[0].marks.mark(UInt64(64 * chunk)..<UInt64(64 * chunk + 1), chunkSize: chunk)
        changes.disks[0].marks.mark(UInt64(130 * chunk)..<UInt64(130 * chunk + 1), chunkSize: chunk)
        changes.disks[1].marks.mark(0..<UInt64(2 * chunk), chunkSize: chunk)
        if stamped {
            for index in changes.disks.indices {
                changes.disks[index].stamp = stamp(changes.disks[index].name, size: changes.disks[index].size)
            }
        }
        return changes
    }

    @Test func aRangeMarksEachChunkItTouchesUpToTheLast() {
        var marks = ChunkMarks(size: UInt64(10 * Self.chunk + 5), chunkSize: Self.chunk)
        #expect(marks.count == 11)
        marks.mark(UInt64(Self.chunk - 1)..<UInt64(Self.chunk + 1), chunkSize: Self.chunk)
        marks.mark(UInt64(3 * Self.chunk)..<UInt64(3 * Self.chunk), chunkSize: Self.chunk)
        marks.mark(UInt64(9 * Self.chunk)..<UInt64.max, chunkSize: Self.chunk)
        marks.mark(UInt64(20 * Self.chunk)..<UInt64(21 * Self.chunk), chunkSize: Self.chunk)
        #expect((0..<11).filter(marks.contains) == [0, 1, 9, 10])
        #expect(marks.marked == 4 && !marks.contains(-1) && !marks.contains(11))
    }

    @Test func theChunksOfADiskCountTheLastCutShortAndNeverOverflow() {
        #expect(ChunkMarks.count(size: 0, chunkSize: Self.chunk) == 0)
        #expect(ChunkMarks.count(size: UInt64(Self.chunk), chunkSize: Self.chunk) == 1)
        #expect(ChunkMarks.count(size: UInt64(Self.chunk) + 1, chunkSize: Self.chunk) == 2)
        #expect(ChunkMarks.count(size: .max, chunkSize: 1) == .max)
        #expect(ChunkMarks.count(size: 5, chunkSize: 0) == 0)
    }

    @Test func marksReadBackFromTheirBytesOnlyWithTheirCountAndNoBitPastTheLastChunk() throws {
        var marks = ChunkMarks(count: 70)
        for chunk in [0, 7, 8, 63, 64, 69] {
            marks.mark(UInt64(chunk)..<UInt64(chunk + 1), chunkSize: 1)
        }
        #expect(marks.bytes.count == 9 && marks.bytes.first == 0x81)
        #expect(ChunkMarks(count: 70, bytes: marks.bytes) == marks)
        #expect(ChunkMarks(count: 70, bytes: marks.bytes + [0]) == nil)
        #expect(ChunkMarks(count: 80, bytes: marks.bytes) == nil)
        var past = marks.bytes
        past[8] |= 0x40
        #expect(ChunkMarks(count: 70, bytes: past) == nil)
        #expect(ChunkMarks(count: 72, bytes: past) != nil)
        #expect(ChunkMarks(count: 0, bytes: Data()) == ChunkMarks(count: 0))
    }

    @Test func theFileReadsBackAsItWasWritten() throws {
        let changes = Self.changes()
        let read = try JSONDecoder().decode(DiskChanges.self, from: JSONEncoder().encode(changes))
        #expect(read == changes)
        #expect(read.disk("disk.img").map { (0..<131).filter($0.marks.contains) } == [64, 130])
        #expect(read.disk("disk-2.img")?.marks.marked == 2)
    }

    enum Flaw: CaseIterable {
        case format, chunkSize, name, twice, count, pastTheEnd, stampOfAnotherDisk, stampOfAnotherSize
    }

    // Any of these makes the file void, so the next checkpoint reads every chunk.
    @Test(arguments: Flaw.allCases) func aFileOfAnotherShapeDoesntRead(_ flaw: Flaw) throws {
        let data = try JSONEncoder().encode(Self.changes())
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var disks = try #require(json["disks"] as? [[String: Any]])
        switch flaw {
        case .format: json["format"] = DiskChanges.format + 1
        case .chunkSize: json["chunkSize"] = Self.chunk + 1
        case .name: disks[1]["name"] = "../disk-2.img"
        case .twice: disks[1]["name"] = "disk.img"
        case .count:
            disks[1]["size"] = 9 * Self.chunk
            disks[1]["stamp"] = nil
        case .pastTheEnd: disks[0]["marks"] = Base64URL.encode(Data(repeating: 0xFF, count: 17))
        case .stampOfAnotherDisk: disks[1]["stamp"] = disks[0]["stamp"]
        case .stampOfAnotherSize:
            var stamp = try #require(disks[1]["stamp"] as? [String: Any])
            stamp["size"] = 2 * Self.chunk
            disks[1]["stamp"] = stamp
        }
        json["disks"] = disks
        let changed = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(DiskChanges.self, from: changed) }
    }

    @Test func theMarksAreTheDisksOnlyWhileEachHasTheStampItsStopLeft() {
        let changes = Self.changes()
        let stamps = changes.disks.compactMap(\.stamp)
        #expect(changes.isStamped(stamps) && changes.isStamped(stamps.reversed()))
        #expect(!changes.isStamped(nil) && !changes.isStamped(Array(stamps.prefix(1))))
        #expect(!changes.isStamped([stamps[0], Self.stamp("disk-2.img", size: UInt64(3 * Self.chunk), file: 8)]))
        #expect(!changes.isStamped(stamps + [Self.stamp("disk-3.img", size: 1)]))
        #expect(!Self.changes(stamped: false).isStamped(stamps))
        let unstamped = changes.unstamped
        #expect(unstamped.id == changes.id && unstamped.disks.map(\.marks) == changes.disks.map(\.marks))
        #expect(unstamped.disks.allSatisfy { $0.stamp == nil })
    }

    @Test func marksCoverAnIndexOnlyOfTheirIDChunkSizeAndDisks() {
        let changes = Self.changes()
        let index = RoamingIndex(
            device: "", epoch: 1, sequence: 1, manifest: "", chunkSize: Self.chunk,
            disks: changes.disks.map { RoamingManifest.Disk(name: $0.name, size: $0.size, chunks: []) },
            changes: changes.id)
        #expect(changes.cover(index))
        var other = index
        other.changes = UUID()
        #expect(!changes.cover(other))
        other = index
        other.changes = nil
        #expect(!changes.cover(other))
        other = RoamingIndex(
            device: "", epoch: 1, sequence: 1, manifest: "", chunkSize: Self.chunk << 1, disks: index.disks,
            changes: changes.id)
        #expect(!changes.cover(other), "another chunk size")
        other = RoamingIndex(
            device: "", epoch: 1, sequence: 1, manifest: "", chunkSize: Self.chunk, disks: index.disks.reversed(),
            changes: changes.id)
        #expect(!changes.cover(other), "another order")
        var grown = index.disks
        grown[1] = RoamingManifest.Disk(name: "disk-2.img", size: UInt64(4 * Self.chunk), chunks: [])
        other = RoamingIndex(
            device: "", epoch: 1, sequence: 1, manifest: "", chunkSize: Self.chunk, disks: grown, changes: changes.id)
        #expect(!changes.cover(other), "a disk grown")
    }

    @Test func aReleaseComparesEverySeventhCheckpointAndABetaOrABuildWithoutAReleaseEachOne() {
        let released = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(DiskChanges.comparedEvery(EditionBuild(version: "1.0.0", channel: nil, released: released)) == 7)
        #expect(DiskChanges.comparedEvery(EditionBuild(version: "1.0.0", channel: nil, released: nil)) == 1)
        #expect(DiskChanges.comparedEvery(EditionBuild(version: "1.1.0", channel: "beta", released: released)) == 1)
        #expect(DiskChanges.comparedEvery(EditionBuild(version: "0.9.0", channel: nil, released: released)) == 1)
    }

    @Test func aMissNamesAtMost32ChunksOfADiskAndTheCheckpointsThatKeptThem() {
        var miss = RoamingMarksMiss(
            store: "s", roamingID: "r", machine: "win", sequence: 4, changes: UUID(), build: "0.9.0 (1)",
            chunks: ["disk.img": Array(0..<40), "disk-2.img": [3]], stale: 2...3)
        #expect(
            miss.spoken
                == "disk-2.img chunk 3; disk.img chunks "
                + (0..<32).map(String.init).joined(separator: ", ") + " and 8 more")
        #expect(miss.spokenStale == "checkpoints 2 to 3")
        miss.stale = 3...3
        #expect(miss.spokenStale == "checkpoint 3")
        miss.stale = nil
        #expect(miss.spokenStale == nil)
    }
}
