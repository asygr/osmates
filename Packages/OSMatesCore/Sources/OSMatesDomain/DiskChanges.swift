import Foundation

// A disk's chunks that a run on the engine saw written or deallocated, a bit each (ADR-0260 point 18). No bit is ever
// cleared: the marks only gain chunks, until a checkpoint begins new ones.
public struct ChunkMarks: Hashable, Sendable {
    public let count: Int
    private var words: [UInt64]

    public init(count: Int) {
        self.count = max(count, 0)
        words = Array(repeating: 0, count: (self.count + 63) / 64)
    }

    // A bit for each chunk of `chunkSize` bytes a disk of `size` bytes has, the last one cut short included.
    public init(size: UInt64, chunkSize: Int) {
        self.init(count: Self.count(size: size, chunkSize: chunkSize))
    }

    public static func count(size: UInt64, chunkSize: Int) -> Int {
        guard chunkSize > 0 else { return 0 }
        let (whole, rest) = size.quotientAndRemainder(dividingBy: UInt64(chunkSize))
        return Int(clamping: whole + (rest == 0 ? 0 : 1))
    }

    // The chunks the bytes of `range` fall in; one past the last chunk marks up to it.
    public mutating func mark(_ range: Range<UInt64>, chunkSize: Int) {
        guard chunkSize > 0, !range.isEmpty, count > 0 else { return }
        let first = range.lowerBound / UInt64(chunkSize)
        guard first < UInt64(count) else { return }
        let last = min((range.upperBound - 1) / UInt64(chunkSize), UInt64(count - 1))
        for chunk in Int(first)...Int(last) {
            words[chunk / 64] |= 1 << UInt64(chunk % 64)
        }
    }

    public func contains(_ chunk: Int) -> Bool {
        guard chunk >= 0, chunk < count else { return false }
        return words[chunk / 64] & (1 << UInt64(chunk % 64)) != 0
    }

    public var marked: Int {
        words.reduce(0) { $0 + $1.nonzeroBitCount }
    }

    // A byte for each 8 chunks, the first chunk in the lowest bit of the first byte.
    public var bytes: Data {
        Data((0..<(count + 7) / 8).map { UInt8(truncatingIfNeeded: words[$0 / 8] >> UInt64($0 % 8 * 8)) })
    }

    // Exactly the bytes `count` needs, with no bit set past the last chunk.
    public init?(count: Int, bytes: Data) {
        guard count >= 0, bytes.count == (count + 7) / 8 else { return nil }
        self.init(count: count)
        for (index, byte) in bytes.enumerated() {
            words[index / 8] |= UInt64(byte) << UInt64(index % 8 * 8)
        }
        if count % 8 != 0, let last = bytes.last, last >> UInt8(count % 8) != 0 { return nil }
    }
}

// Each disk's marks of a run on the engine, under the ID an index names where they hold every chunk changed since its
// checkpoint (ADR-0260 point 18). The worker leaves them in `roaming/changes.json` at a clean stop, each disk with its
// stamp as its last write left it; the file is the clean flag, which osmatesd takes away before the next run begins.
public struct DiskChanges: Codable, Hashable, Sendable {
    // A file of another format is void.
    public static let format = 1

    // How often a checkpoint the marks narrow reads every chunk anyway and compares: each one in a beta and in a build
    // without a release date, as from source, CI and the soak, so that a miss never leaves a wrong chunk in a tester's
    // store and every tester's checkpoint is evidence; every 7th in a release, about a week of a machine shut down
    // daily. Each comparison covers every chunk not rewritten since the last, so N bounds how long a missed chunk
    // stays wrong in the store, not how much is checked.
    public static func comparedEvery(_ build: EditionBuild) -> Int {
        build.released == nil || ReleaseStage(version: build.version, channel: build.channel) == .beta ? 1 : 7
    }

    public struct Disk: Hashable, Sendable {
        public var name: String
        public var size: UInt64
        public var marks: ChunkMarks
        public var stamp: RoamingDiskStamp?

        public init(name: String, size: UInt64, marks: ChunkMarks, stamp: RoamingDiskStamp? = nil) {
            self.name = name
            self.size = size
            self.marks = marks
            self.stamp = stamp
        }
    }

    public var id: UUID
    public var chunkSize: Int
    public var disks: [Disk]

    // No chunk marked yet.
    public init(id: UUID, chunkSize: Int, sizes: [(name: String, size: UInt64)]) {
        self.init(
            id: id, chunkSize: chunkSize,
            disks: sizes.map {
                Disk(name: $0.name, size: $0.size, marks: ChunkMarks(size: $0.size, chunkSize: chunkSize))
            })
    }

    public init(id: UUID, chunkSize: Int, disks: [Disk]) {
        self.id = id
        self.chunkSize = chunkSize
        self.disks = disks
    }

    private struct CodedDisk: Codable {
        var name: String
        var size: UInt64
        // ChunkMarks.bytes in base64url.
        var marks: String
        var stamp: RoamingDiskStamp?
    }

    enum CodingKeys: String, CodingKey {
        case format, id, chunkSize, disks
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.format, forKey: .format)
        try container.encode(id, forKey: .id)
        try container.encode(chunkSize, forKey: .chunkSize)
        try container.encode(
            disks.map {
                CodedDisk(name: $0.name, size: $0.size, marks: Base64URL.encode($0.marks.bytes), stamp: $0.stamp)
            }, forKey: .disks)
    }

    // Another format, a chunk size no manifest has, a disk no machine has or one named twice, a stamp of another disk,
    // and marks of another count or with a bit past the last chunk don't read.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func corrupt(_ key: CodingKeys, _ what: String) -> DecodingError {
            .dataCorruptedError(forKey: key, in: container, debugDescription: what)
        }
        guard try container.decode(Int.self, forKey: .format) == Self.format else {
            throw corrupt(.format, "another format of a machine's marks")
        }
        let chunkSize = try container.decode(Int.self, forKey: .chunkSize)
        guard RoamingManifest.chunkSizes.contains(chunkSize) else { throw corrupt(.chunkSize, "\(chunkSize)") }
        let coded = try container.decode([CodedDisk].self, forKey: .disks)
        let names = coded.map(\.name)
        guard names.allSatisfy(RoamingManifest.Disk.isName), Set(names).count == names.count else {
            throw corrupt(.disks, "the disks' names")
        }
        let disks = try coded.map { disk in
            guard let bytes = Base64URL.decode(disk.marks),
                let marks = ChunkMarks(count: ChunkMarks.count(size: disk.size, chunkSize: chunkSize), bytes: bytes),
                disk.stamp.map({ $0.name == disk.name && $0.size == disk.size }) ?? true
            else { throw corrupt(.disks, "the marks of \(disk.name)") }
            return Disk(name: disk.name, size: disk.size, marks: marks, stamp: disk.stamp)
        }
        self.init(id: try container.decode(UUID.self, forKey: .id), chunkSize: chunkSize, disks: disks)
    }

    public func disk(_ name: String) -> Disk? {
        disks.first { $0.name == name }
    }

    // Each disk has a stamp, the one of `stamps` of its name, and they name the same disks.
    public func isStamped(_ stamps: [RoamingDiskStamp]?) -> Bool {
        guard let stamps, stamps.count == disks.count else { return false }
        return disks.allSatisfy { disk in disk.stamp != nil && stamps.contains { $0 == disk.stamp } }
    }

    // The marks alone, which a run goes on from.
    public var unstamped: DiskChanges {
        DiskChanges(
            id: id, chunkSize: chunkSize,
            disks: disks.map { Disk(name: $0.name, size: $0.size, marks: $0.marks) })
    }

    // They hold every chunk changed since `index`'s checkpoint: the index names them, and has their chunk size and
    // their disks, in order and of the same sizes.
    public func cover(_ index: RoamingIndex) -> Bool {
        index.changes == id && index.chunkSize == chunkSize && index.disks.map(\.name) == disks.map(\.name)
            && index.disks.map(\.size) == disks.map(\.size)
    }
}

// What osmatesd hands the worker of a run on the engine: the bundle whose disks it marks, and the marks it goes on from
// (ADR-0260 point 18).
public struct DiskChangeTracking: Codable, Hashable, Sendable {
    public var bundle: URL
    public var changes: DiskChanges

    public init(bundle: URL, changes: DiskChanges) {
        self.bundle = bundle
        self.changes = changes
    }

    public var file: URL { MachineBundle(url: bundle).roamingChanges }

    public func image(of disk: String) -> URL {
        bundle.appending(path: disk)
    }
}

// Chunks a comparison found changed that the engine's marks left out, as the trail and the log record them, without
// their content (ADR-0260 point 18).
public struct RoamingMarksMiss: Hashable, Sendable {
    public var store: String
    public var roamingID: String
    public var machine: String
    public var sequence: UInt64
    public var changes: UUID
    public var build: String
    // Each disk's chunks by number, in order.
    public var chunks: [String: [Int]]
    // The checkpoints the marks narrowed since the last that read every chunk, which kept those chunks unread; none
    // where that one came just before.
    public var stale: ClosedRange<UInt64>?

    public init(
        store: String, roamingID: String, machine: String, sequence: UInt64, changes: UUID, build: String,
        chunks: [String: [Int]], stale: ClosedRange<UInt64>?
    ) {
        self.store = store
        self.roamingID = roamingID
        self.machine = machine
        self.sequence = sequence
        self.changes = changes
        self.build = build
        self.chunks = chunks
        self.stale = stale
    }

    // At most 32 chunks of a disk by number, then how many more.
    public var spoken: String {
        chunks.keys.sorted().map { disk in
            let numbers = chunks[disk] ?? []
            let named = numbers.prefix(32).map(String.init).joined(separator: ", ")
            return "\(disk) chunk\(numbers.count == 1 ? "" : "s") \(named)"
                + (numbers.count > 32 ? " and \(numbers.count - 32) more" : "")
        }.joined(separator: "; ")
    }

    public var spokenStale: String? {
        stale.map {
            $0.lowerBound == $0.upperBound
                ? "checkpoint \($0.lowerBound)" : "checkpoints \($0.lowerBound) to \($0.upperBound)"
        }
    }
}

// A comparison that found every changed chunk among the engine's marks, as the log records it and the release soak
// looks for it (ADR-0260 point 18).
public struct RoamingMarksComparison: Hashable, Sendable {
    public var machine: String
    public var sequence: UInt64
    public var changes: UUID

    public init(machine: String, sequence: UInt64, changes: UUID) {
        self.machine = machine
        self.sequence = sequence
        self.changes = changes
    }

    public var spoken: String {
        Self.opening(machine: machine, sequence: sequence) + "\(changes.uuidString): they held every change."
    }

    // What the log says of the checkpoint before the marks' ID.
    public static func opening(machine: String, sequence: UInt64) -> String {
        "\(machine)'s checkpoint \(sequence) compared every chunk with the engine's marks "
    }
}
